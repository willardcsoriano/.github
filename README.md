# .github

## Overview

This is the shared home for how my repos run on GitHub. GitHub treats a public repo named `.github` specially: the issue forms and PR template here become the defaults for every repo on this account that has none of its own. The workflows here are reusable: another repo calls them in one line instead of keeping its own copy, so a fix made here reaches every repo. It holds the CI pipeline (`make-ci.yml`, which runs each repo's `make ci`), the release, lint-review, issue-labeling, add-to-project, stale-issue and Scorecard workflows, plus the issue forms, PR template, `CONTRIBUTING.md` and `SECURITY.md` every repo inherits. Repos pin an exact release tag (`@v1.3.0`), so a change here reaches a repo only when that repo moves its pin. The conventions themselves are written for people in [`.github/CONTRIBUTING.md`](.github/CONTRIBUTING.md); this repo holds what GitHub runs.

## Table of Contents

- [Overview](#overview)
- [Reusable workflows](#reusable-workflows)
  - [CI (`make-ci.yml`)](#ci-make-ciyml)
  - [Release (`release-please.yml`)](#release-release-pleaseyml)
  - [Lint review (`lint-review.yml`)](#lint-review-lint-reviewyml)
  - [Label issues (`label-issues.yml`)](#label-issues-label-issuesyml)
  - [Add to project (`add-to-project.yml`)](#add-to-project-add-to-projectyml)
  - [Stale issues (`stale-issues.yml`)](#stale-issues-stale-issuesyml)
  - [Scorecard (`scorecard-analysis.yml`)](#scorecard-scorecard-analysisyml)
- [Defaults for every repo](#defaults-for-every-repo)
- [This repo's own checks](#this-repos-own-checks)
- [Auditing and adopting every repo](#auditing-and-adopting-every-repo)
- [Versioning](#versioning)

## Reusable workflows

### CI (`make-ci.yml`)

It runs a repo's own `make ci` (or the `targets` named) on every PR and push, after setting up the runtimes the caller asks for (`node-version`, with pnpm when `package.json` names it; `python-version`). Before `make`, it runs the shared hygiene check, `.github/scripts/hygiene.sh`, which fails on leftover conflict markers and on files over 1 MiB. A file that must break either rule opts out in `.gitattributes`: `conflict-marker-size=32` for the first, `large-file-ok` for the second. With `playwright-report: true`, it uploads `playwright-report/` and `test-results/` as an artifact and keeps one PR comment linking them, since GitHub's API can't attach images to a comment. That is where UI evidence comes from: agents never take screenshots.

The make contract behind it is [ADR-0001](docs/adr/0001-make-contract-ci.md). In short, every repo's Makefile has these targets, each with a `## description` that `make help` lists:

- `make lint` runs the linters.
- `make test` runs unit and integration tests: the pieces of the code tested alone and together.
- `make e2e` runs end-to-end tests: the whole app driven the way a user drives it, with Playwright. Visual regression lives here: `toHaveScreenshot()` compares each page against a baseline image committed in the repo, and an intended UI change updates its baseline in the same PR, so the baseline diff is the approval record. A repo with no UI declares `E2E := none`.
- `make ci` runs all three.

Together they form the test pyramid: many fast unit tests at the bottom, fewer integration tests, and a few slow end-to-end tests at the top.

A repo calls it from `.github/workflows/ci.yml`:

```yaml
on:
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read
  pull-requests: write   # required, even without playwright-report
jobs:
  ci:
    uses: willardcsoriano/.github/.github/workflows/make-ci.yml@v1.3.0
    with:
      node-version: "24"        # optional
      python-version: "3.13"    # optional
      playwright-report: true   # optional
```

The check reports as **`ci / make`** when the caller's job is named `ci`.

### Release (`release-please.yml`)

It releases a repo from its commit titles. Each push to the default branch keeps one release PR up to date, holding the next version, the changelog and any marked version strings:

- `fix` bumps the patch version;
- `feat` bumps the minor version;
- `!` bumps the major version.

Merging the release PR tags the release and publishes it on GitHub.

To use it, a repo needs:

1. **`release-please-config.json` and `.release-please-manifest.json`.** The manifest holds the current version.
2. **A small caller workflow.** The comment at the top of `release-please.yml` shows it.
3. **Actions allowed to open PRs:** the repo's *Settings → Actions → General → "Allow GitHub Actions to create and approve pull requests"*. With `gh`: `gh api -X PUT repos/OWNER/REPO/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=true`. None of these workflows ever approves a PR.

To mark version strings in other files, such as install links in a README, wrap them in `<!-- x-release-please-start-version -->` … `<!-- x-release-please-end -->`. Then list the file under `extra-files` with `"type": "generic"`.

**Release PRs and required checks.** release-please opens its PR with GitHub's own token, and GitHub starts no workflows for that token's events. So in a repo whose ruleset requires checks, a release PR's checks never run by themselves. To ship one, close and reopen it as yourself; that runs the checks. Then merge:

```sh
gh pr close N && gh pr reopen N && gh pr merge N --auto --merge --delete-branch
```

The alternative is a personal access token stored as a secret, which is a long-lived credential this setup avoids on purpose.

### Lint review (`lint-review.yml`)

It lints what a PR changes and posts the result as a COMMENT review from github-actions[bot]. Findings are a record: the job succeeds either way, so a ruleset that requires the check requires only that it ran.

What it runs:

- **Always:** shellcheck on changed shell files. The `shell-paths` input takes one pathspec per line; the default is `*.sh` and `*.bash`. claude-config adds `.githooks/*`.
- **With `ruff-version` set:** ruff, at that version, on changed Python.
- **With `actionlint-version` set:** actionlint on all workflows, after a checksum-verified download. Its own shellcheck pass covers their `run:` steps.
- **With `zizmor-version` set:** zizmor, offline, on all workflows: a security analyser for template injection, persisted credentials, unpinned actions and over-broad permissions.

The check reports as **`lint / review`** when the caller's job is named `lint`. That is the name a ruleset must require. The caller is in the file's header comment.

**Choosing the runner.** Both this workflow and `label-issues.yml` run on `ubuntu-latest` unless the caller passes `runs-on`, a JSON string such as `'["self-hosted","claude-ci"]'`. A reusable workflow sets its own `runs-on`, so this input is the only way a caller can move the job. It takes effect only in a private repo. In a public repo, anyone can open a PR or an issue and so start a job, so the job stays on `ubuntu-latest` and the run logs a warning that the input was ignored. This repo's own callers pass a self-hosted label to test that fallback. A runner without the hosted image's extras needs git, curl and tar, plus python3 for ruff or zizmor. [`.github/scripts/install-tools.sh`](.github/scripts/install-tools.sh), which both workflows fetch at `scripts-ref`, installs gh, shellcheck and uv (in place of pipx) when they are missing. Each is a pinned Linux X64 build, checked against a pinned digest, and any other platform fails rather than downloading. On `ubuntu-latest` the tools are already there, so nothing is installed.

### Label issues (`label-issues.yml`)

It labels each issue from its Conventional Commits title:

- `fix` → `bug`;
- `feat` → `enhancement`;
- the scope → `area:<scope>`;
- a title that doesn't parse → `needs-triage`.

The script and its table tests live only here, in `.github/scripts/`. The workflow fetches them at `scripts-ref`, which defaults to the release tag the workflow itself ships in, so callers keep no copy. The caller is in the file's header comment.

### Add to project (`add-to-project.yml`)

It adds each new issue in the calling repo to a GitHub Project, so a board that spans several repos fills itself. GitHub's built-in auto-add rule watches one repo per rule, and the Free plan allows one rule per project; a caller in each repo has neither limit. Actions' own token can't write to a project owned by a user account, so the caller passes a classic personal access token with the `project` scope (plus `repo` for a private caller), stored as the repo secret `ADD_TO_PROJECT_TOKEN`. That scope reaches every project the account owns, so the token should expire. It skips `transferred` events, which fire in the repo an issue leaves. A missing secret fails the run with a message naming it rather than skipping, since a board that quietly stops filling is the failure this prevents. It handles issues only: a pull request from a fork gets no secrets, and running with secrets on untrusted PRs isn't worth it for a board. The caller is in the file's header comment.

### Stale issues (`stale-issues.yml`)

Weekly, it labels issues with no activity for 90 days (`days-before-stale`) as `stale` and comments once, saying how to keep them open. It never closes an issue, since closing is a person's call, and never touches pull requests. Issues labeled `pinned`, `security`, `epic` or `incident` are exempt. The caller is in the file's header comment.

### Scorecard (`scorecard-analysis.yml`)

OpenSSF Scorecard, weekly and on each push to the default branch: a standing audit of branch protection, token permissions, pinned dependencies and the rest of a repo's supply-chain posture. Results go to code-scanning alerts and nothing gates a merge. It is for public repos only, since private ones need paid GitHub Advanced Security. Scorecard rejects results from a workflow that breaks its rules (no top-level `env`, no workflow-level write permissions, no `run:` steps), so the caller must stay exactly as shown in the file's header comment.

What reviews what, across all of these, is in [docs/reviewers.md](docs/reviewers.md).

## Defaults for every repo

These apply to every repo on this account, public or private, that has no file of the same kind of its own:

- `.github/ISSUE_TEMPLATE/`: the bug, feature, incident and epic forms. Each opens with a one-sentence problem statement. A repo with its own `ISSUE_TEMPLATE` folder gets none of these.
- `.github/pull_request_template.md`: summary line, `Closes #N`, acceptance criteria, verification and screenshots from CI.
- `.github/CONTRIBUTING.md`: the conventions, written for people.
- `.github/SECURITY.md`: report vulnerabilities through GitHub's private vulnerability reporting.

Labels the forms apply (`bug`, `enhancement`, `incident`, `epic`) must exist in each repo that uses them.

## This repo's own checks

This repo uses its own shared workflows, run from the same commit (`uses: ./…`), so a change is exercised on its own PR before any tag moves:

- **`ci.yml`:** `make-ci.yml`, with the hygiene script from the same commit. This repo's `make ci` runs `make lint` (hygiene, shellcheck, actionlint, the last downloaded checksum-verified into `.tools/`), `make test` (the scripts' table and fixture tests) and `make e2e` (a Playwright fixture page under `tests/e2e/`, which exercises the e2e stage and the report comment). Run any of them locally the same way; `make help` lists them.
- **`lint-pr-review.yml`:** `lint-review.yml` with actionlint and zizmor on.
- **`issue-labeler.yml`:** `label-issues.yml`, with the script taken from the triggering commit.
- **`stale.yml`** and **`scorecard.yml`:** the stale-issue and Scorecard workflows.

Its ruleset requires `lint / review` and `ci / make`.

## Auditing and adopting every repo

Three scripts keep every repo on the conventions. They share one copy of the rules, `scripts/lib/conventions.sh`, so what the audit checks is exactly what adopt fixes. All of them act through your own `gh` login.

- **`bash scripts/audit-repos.sh [REPO..]`** checks every active repo, private ones included, and prints one row per repo. It only reads, and exits non-zero when something needs fixing. The column meanings are in the script's header comment.
- **`bash scripts/adopt-repo.sh [--dry-run] REPO [REPO..]`** fixes what the audit finds:
  - Files arrive as one pull request in the target repo, after an issue, with one commit per group. The groups are workflow callers pinned to the newest tag, `dependabot.yml`, a Makefile with the contract targets for the stack it detects, `.editorconfig` and `docs/adr/0000-template.md`.
  - It never overwrites a file: one that differs from the convention is reported as a conflict and left alone. It never merges.
  - Settings go through the API: merge commits, Dependabot alerts and security updates, and on public repos secret scanning, push protection, private vulnerability reporting, CodeQL default setup and the ruleset. A setting GitHub refuses (rulesets and CodeQL on a private repo on the Free plan) is reported, never worked around.
  - A Makefile target it cannot fill fails with `configure me: …` rather than passing, and a check becomes required only when the default branch already has its caller (named by the repo's own job id, e.g. `lint / review`) and, for `ci / make`, a Makefile that can pass and a green run of that check; re-run adopt after the adopt PR merges and CI has run. A "protect main" ruleset gains missing checks; any other ruleset is only reported on. The Makefile follows the repo's package manager (pnpm, npm, or stubs for yarn). With a CodeQL workflow in the repo, default setup is left off.
  - A description (the repo's purpose statement) is reported for you to write.
  - Running it again changes nothing, and `--dry-run` prints the plan without changing anything.
- **`bash scripts/project-backfill.sh [--dry-run] [REPO..]`** adds open issues that are missing from the "Work" project, which it finds by its exact title.

Their tests (`scripts/lib/conventions.test.sh` for the rules, `scripts/adopt-repo.test.sh` for adopt end to end) run against local fixture repos and a fake `gh` in `scripts/testdata/bin/`, with no network; `make test` runs them.

## Versioning

Releases are immutable tags: `v1.1.0`, `v1.2.0` and so on. Callers pin one exactly (`uses: …/lint-review.yml@v1.2.0`) and move by editing the pin, which is a one-line, reviewable change in each repo. A tag never moves. `v1` is the first release and stays where it is; `v1.1.0` is the first under this rule.

To release:

1. Merge the change.
2. Through a PR, set the new tag as the `scripts-ref` default in `label-issues.yml`, `lint-review.yml` and `make-ci.yml`, and in every workflow's header caller comment. `grep -rn '@v[0-9]\|default: v[0-9]' .github` finds them all.
3. Tag the merge commit, for example: `git tag -a v1.2.0 -m v1.2.0 && git push origin v1.2.0`.
4. Bump the pins in the repos that should get it.

Use a minor bump for a compatible change and a major bump when callers must change too.
