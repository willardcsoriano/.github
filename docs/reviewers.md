# What reviews what

## Overview

Every PR and every repo on this account is checked by free, deterministic reviewers: no LLM grants a review or a label, and nothing here costs money or gives a third party write access. Linters post their findings as a COMMENT review on the PR and never fail the job. The CI pipeline (`make ci`) is the one gate. The security scanners on public repos (CodeQL, Scorecard) report to code-scanning alerts, and Dependabot raises alerts and PRs; none of them is a required check until it has shown low noise. Private repos get the linters, CI and Dependabot, but not CodeQL or Scorecard, which need paid GitHub Advanced Security there. The audit (`scripts/audit-repos.sh`) shows which repos have each one turned on, and the commands below print when each last ran.

## Table of Contents

- [Overview](#overview)
- [The reviewers](#the-reviewers)
- [When each last ran](#when-each-last-ran)
- [Guardrails for adding one](#guardrails-for-adding-one)

## The reviewers

| Reviewer | Runs on | Where it runs | What it catches | Result goes to |
|---|---|---|---|---|
| shellcheck | all repos | `lint-review.yml`, changed shell files | shell bugs and portability traps | PR comment review |
| ruff | repos that pass `ruff-version` | `lint-review.yml`, changed Python | Python lint | PR comment review |
| actionlint | repos that pass `actionlint-version` | `lint-review.yml`, all workflows | workflow syntax, expressions, `run:` steps through shellcheck | PR comment review |
| zizmor | repos that pass `zizmor-version` | `lint-review.yml`, all workflows, offline | workflow security: injection, persisted credentials, unpinned actions, over-broad permissions | PR comment review |
| hygiene | all repos calling `make-ci.yml` | `make-ci.yml`, before `make` | leftover conflict markers, files over 1 MiB | fails CI |
| the repo's own tests | all repos calling `make-ci.yml` | `make ci` | whatever the repo's `lint`, `test` and `e2e` targets check | fails CI; Playwright report linked in a PR comment |
| CodeQL default setup | public repos | GitHub-managed | code and workflow vulnerabilities (`actions`, plus the languages GitHub detects) | code-scanning alerts |
| OpenSSF Scorecard | public repos | `scorecard-analysis.yml`, weekly and on push | branch protection, token permissions, pinned dependencies and other supply-chain posture | code-scanning alerts, Scorecard API |
| Dependabot | all repos | GitHub-managed, `.github/dependabot.yml` | vulnerable dependencies, outdated action pins (it updates SHA pins and their version comments) | alerts and PRs |
| secret scanning, push protection | public repos | GitHub-managed | committed credentials | alerts; blocks the push |

CodeQL does not analyse shell, which is most of these repos; shellcheck and the hygiene step cover it.

Dependabot's alerts and security updates depend on GitHub's dependency graph, which cannot read a `pnpm-lock.yaml` written as two YAML documents: the default for pnpm 12 projects that pin a pnpm version, this repo's fixture included (GitHub docs, "Supported package managers", checked 2026-11-29). Version updates still work there, but vulnerable npm dependencies raise no alert. Fixing that for the account's pnpm repos is #12.

## When each last ran

The last run of each workflow-based reviewer in one repo (`REPO` is a repo name):

```sh
gh run list -R willardcsoriano/REPO --limit 50 --json workflowName,conclusion,createdAt \
  --jq 'group_by(.workflowName)[] | max_by(.createdAt) | "\(.createdAt[:10])  \(.conclusion)  \(.workflowName)"'
```

A linter run reports `success` whenever it ran, findings or not, so read its PR comment for what it found. Which repos have CodeQL, Dependabot and secret scanning turned on is the audit's job: `bash scripts/audit-repos.sh`.

## Guardrails for adding one

- Free, deterministic, and no LLM.
- `permissions:` at the minimum, read-only by default; no GitHub App with write access.
- Every action pinned by full commit SHA with a `# vX.Y.Z` comment, which Dependabot keeps current.
- Findings go to comments or code-scanning alerts, not required checks, until the reviewer has shown low noise.
