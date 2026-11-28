## Overview

My SDLC: a GitHub Flow variant of trunk-based development, enforced by a CI/CD pipeline. Every change starts as an issue, lands as one or more Conventional Commits on a short-lived branch, and reaches the default branch only through a pull request that has been reviewed and has passed CI. PRs are merged as merge commits with a neutral message, and releases are cut from the commit titles. Every repo exposes the same `make` targets, and CI runs `make ci`, so what passes on your machine is what CI checks. This file is the default for every repo on this account that has no `CONTRIBUTING.md` of its own.

## Table of Contents

- [Overview](#overview)
- [The workflow](#the-workflow)
- [Commits](#commits)
- [Merging](#merging)
- [The make contract](#the-make-contract)
- [Shared workflows](#shared-workflows)
- [Secrets](#secrets)
- [Security issues](#security-issues)

## The workflow

1. **Issue.** Open one first, with a *problem statement*: one sentence stating the problem as the outcome wanted. Its "Done when" lists the criteria that close it; each should become an automated check. The issue forms ask for all of this.
2. **Commits.** Branch from the latest default branch and commit there. Keep the branch short-lived.
3. **Pull request.** Open it against the default branch. The template asks for a *summary line*, `Closes #N`, and an acceptance-criteria checklist that mirrors the issue's "Done when".
4. **Review.** Reviews are left as COMMENT records. Nothing approves a PR automatically, and no model grants an approval or a label; the only automatic labels come from the deterministic issue labeler, which reads the issue's title.
5. **Merge.** Once the review is answered and CI is green, the PR is merged as a merge commit.

## Commits

Titles follow [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary`. The common types are `feat`, `fix`, `docs`, `refactor`, `test`, `ci`, `build` and `chore`. Releases are computed from them:

- `fix` bumps the patch version;
- `feat` bumps the minor version;
- `!` after the type or scope (`feat!:`, `fix(api)!:`), or a `BREAKING CHANGE:` footer, bumps the major version.

Make one commit per concern. Unless the change is trivial (a typo, formatting), give it a body of one to three sentences saying why: the problem it solves or the constraint behind it. The commit travels with the code; the issue and PR stay on GitHub.

## Merging

PRs are merged as merge commits, each with a neutral message, so the release tooling counts every change once, from its own commits:

```sh
gh pr merge N --merge --subject "Merge #N from <branch>"
```

## The make contract

Every repo has a Makefile with the same targets, whatever its stack:

- `make help` lists the targets;
- `make lint` runs the linters;
- `make test` runs unit and integration tests;
- `make e2e` runs end-to-end tests, including visual regression where there is a UI;
- `make ci` runs all of the above.

CI runs `make ci` through the shared `make-ci.yml` workflow, so run `make ci` locally before you push.

## Shared workflows

Shared workflows live in this account's `.github` repo. A repo calls them by an exact, immutable release tag (`@v1.2.0`), never a branch or a moving tag, and moves to a newer one by editing the pin in a PR.

## Secrets

Never commit secrets: no keys, tokens, passwords or credentials, not even as examples. Keep them in environment variables or a secret manager. If one is committed by mistake, treat it as leaked: revoke it first, then remove it.

## Security issues

Don't report vulnerabilities in a public issue. Follow the repo's security policy instead: **Security → Policy** on the repo.
