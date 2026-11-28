# ADR-0001: CI logic lives in `make`, behind thin per-host YAML

## Overview

Every repo on this account exposes the same five make targets (`help`, `lint`, `test`, `e2e`, `ci`), and CI on GitHub is one shared reusable workflow, `make-ci.yml`, that sets up runtimes and runs `make ci`. The logic of how a repo lints and tests itself lives in its Makefile, where it runs the same on a workstation as in CI and moves to another forge with a one-file shim. Repo-wide checks that no language linter makes (leftover conflict markers, oversized files) run as a shared step in `make-ci.yml`, so every repo gets them without a copy. Status: Accepted. This replaces the archived forge-agnostic-template's ADR-0001, whose other choices (squash merges, git-cliff, pre-commit as the framework) are superseded.

## Table of Contents

- [Overview](#overview)
- [Context](#context)
- [Options](#options)
- [Decision](#decision)
- [Reason](#reason)
- [What would change it](#what-would-change-it)

## Context

Each repo needs lint, tests and, where there is a UI, end-to-end and visual-regression tests, run on every PR. Agents working in these repos are not allowed to take screenshots, so UI evidence has to come from CI. GitHub is the primary host today, but leaving it must stay possible (issue #8), so CI must not be a body of GitHub-only YAML spread over every repo.

## Options

1. **Per-repo workflow YAML** holding the steps. Rejected: each repo drifts, a fix reaches nothing else, and moving hosts means rewriting every pipeline.
2. **One shared reusable workflow holding the steps per stack.** Rejected: the steps still live in GitHub's format, the shared file has to know every stack, and a developer cannot run the same thing locally.
3. **A make contract with a thin shared workflow** (chosen). Each repo's Makefile knows its stack; `make-ci.yml` only provides runtimes, the hygiene step, artifact upload and the PR comment.
4. **pre-commit (the framework) as the runner.** Rejected for CI orchestration: it covers lint well but not tests, end-to-end runs or artifacts, and adds a second configuration language next to make.

## Decision

- Every repo's Makefile has `help`, `lint`, `test`, `e2e` and `ci`, each with a `## description` so `make help` lists them. `ci` runs the other three.
- A target the repo cannot fill yet fails with `configure me: …`. It never passes trivially, since a `make test` that always succeeds is a test tuned to pass.
- A repo with no UI declares `E2E := none` in its Makefile, and its `e2e` target says so; the audit flags a repo that declares none while depending on a UI framework.
- `make-ci.yml` runs the shared `hygiene.sh` before `make`, fetched at the release tag. The check is not copied into each Makefile; this repo's own `make lint` runs it from source.
- Visual regression is Playwright's `toHaveScreenshot()` against baselines committed in the calling repo, run inside `make e2e`. There is no separate visual workflow: `make-ci.yml`'s `playwright-report` input uploads the report and test results and keeps one PR comment linking them.
- Tools a target needs are pinned by version and, where downloaded, checksum-verified.

## Reason

`make` is installed on every CI runner and workstation, is host-neutral, and is already where each stack's commands are written down. Keeping the YAML thin means a fix to the shared workflow reaches every repo through its pin, and leaving GitHub means writing one small shim per host that calls `make ci`. Running the hygiene step from the shared workflow keeps one copy of it while still covering every repo.

## What would change it

- A host that cannot run `make`, or a stack whose build tool cannot be driven from it.
- Visual regression needing a hosted service (Argos, Chromatic, Percy); that would be evaluated against issue #5's guardrails (no third-party write access, no cost).
- The hygiene step needing per-repo tuning beyond what `.gitattributes` expresses (`conflict-marker-size`, `large-file-ok`, LFS), which would move it into each Makefile.
