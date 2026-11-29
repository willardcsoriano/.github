#!/usr/bin/env bash
# End-to-end tests for adopt-repo.sh against local fixtures: a fake gh and
# first on PATH (testdata/bin; it logs every call and answers from
# fixture files) and a local bare git repo per fixture as its "remote".
# Each test checks the resulting state: what landed on the remote, which
# files and fixture settings changed, and which gh calls were made. No
# network; fixture repos have invented names.
#
#   bash scripts/adopt-repo.test.sh
# Single-quoted backticks below are literals on purpose.
# shellcheck disable=SC2016
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
adopt="$here/adopt-repo.sh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export PATH="$here/testdata/bin:$PATH"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export FAKE_GH_STATE="$tmp/state" FAKE_GH_REMOTES="$tmp/remotes"
mkdir -p "$FAKE_GH_STATE" "$FAKE_GH_REMOTES"
api="$FAKE_GH_STATE/api/repos/willardcsoriano"

pass=0 fail=0
check() {
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  want: %q\n  got:  %q\n' "$1" "$2" "$3"
    fi
}

# The shared repo: newest tag v1.4.0 (v1 must not win), shipping every
# reusable workflow except stale-issues.yml.
mkdir -p "$api/.github/contents/.github/workflows"
echo '[{"name":"v1"},{"name":"v1.3.0"},{"name":"v1.4.0"},{"name":"v2-rc"}]' > "$api/.github/tags.json"
# ruff's newest release, as GitHub answers it.
ruff_release="$FAKE_GH_STATE/api/repos/astral-sh/ruff/releases/latest.json"
mkdir -p "$(dirname "$ruff_release")"
echo '{"tag_name":"0.14.2"}' > "$ruff_release"
for wf in lint-review label-issues make-ci scorecard-analysis; do
    echo '{}' > "$api/.github/contents/.github/workflows/$wf.yml.json"
done

# fixture NAME VISIBILITY DESCRIPTION FILE=CONTENT..: settings all at their
# off position, the files committed on main of a bare "remote".
fixture() {
    local name=$1 vis=$2 desc=$3 kv seed="$tmp/seed/$1"
    shift 3
    mkdir -p "$api/$name/code-scanning"
    jq -n --arg v "$vis" --arg d "$desc" '{visibility: $v, default_branch: "main",
        allow_merge_commit: false, archived: false, description: $d,
        security_and_analysis: {secret_scanning: {status: "disabled"},
                                secret_scanning_push_protection: {status: "disabled"}}}' > "$api/$name.json"
    echo '{"enabled":false,"paused":false}' > "$api/$name/automated-security-fixes.json"
    if [ "$vis" = public ]; then
        echo '{"enabled":false}' > "$api/$name/private-vulnerability-reporting.json"
        echo '{"state":"not-configured","languages":["actions"]}' > "$api/$name/code-scanning/default-setup.json"
        echo '[]' > "$api/$name/rulesets.json"
    fi
    mkdir -p "$seed"
    git -C "$seed" init --quiet -b main
    for kv in "$@"; do
        mkdir -p "$(dirname "$seed/${kv%%=*}")"
        printf '%s\n' "${kv#*=}" > "$seed/${kv%%=*}"
    done
    git -C "$seed" add -A
    git -C "$seed" commit --quiet -m "chore: seed"
    git init --quiet --bare -b main "$FAKE_GH_REMOTES/$name.git"
    git -C "$seed" push --quiet "$FAKE_GH_REMOTES/$name.git" main
}

remote() { git -C "$FAKE_GH_REMOTES/$1.git" "${@:2}"; }
# Calls in the log that change something on "GitHub".
writes() { grep -E -- '-X (PUT|PATCH|POST)|issue create|pr create' "$FAKE_GH_STATE/log" || true; }
run() { : > "$FAKE_GH_STATE/log"; out=$(bash "$adopt" "$@" 2>&1) && rc=0 || rc=$?; }
snapshot() { (cd "$tmp" && find state remotes -type f ! -name log -print0 | sort -z | xargs -0 sha256sum | sha256sum); }

# ---------------------------------------------------------------- dry run
fixture fixture-dry public "" 'run.sh=#!/bin/sh
echo hi' 'run.test.sh=#!/bin/sh
exit 0'
before=$(snapshot)
run --dry-run fixture-dry
check "dry: exit 0" 0 "$rc"
check "dry: nothing changed (state, remotes)" "$before" "$(snapshot)"
check "dry: no writes" "" "$(writes)"
check "dry: says it is a dry run" 1 "$(grep -c '^Dry run: nothing will change' <<< "$out")"
check "dry: plans the Makefile" 1 "$(grep -cE '^  add +Makefile$' <<< "$out")"
check "dry: plans the ruleset with no checks (no callers on main yet)" 1 "$(grep -c 'set        ruleset "protect main" requiring no checks yet' <<< "$out")"
check "dry: says lint / review is not required yet" 1 "$(grep -c 'waiting    lint / review not required yet: no caller on main' <<< "$out")"
check "dry: says ci / make is not required yet" 1 "$(grep -c 'waiting    ci / make not required yet: no caller on main' <<< "$out")"
check "dry: only main on the remote" "refs/heads/main" "$(remote fixture-dry for-each-ref --format='%(refname)')"

# --------------------------------------------------- first run, shell repo
fixture fixture-shell public "" 'bin/tool.sh=#!/bin/sh
echo hi' 'tests/tool.sh=#!/bin/sh
exit 0'
run fixture-shell
check "shell: exit 0" 0 "$rc"
br=1-adopt-conventions
check "shell: branch from the issue number" "refs/heads/$br" "$(remote fixture-shell for-each-ref --format='%(refname)' refs/heads/1-*)"
check "shell: main untouched" "chore: seed" "$(remote fixture-shell log -1 --format=%s main)"
check "shell: commits, oldest first" "ci: call the shared workflows at v1.4.0|ci: keep actions and dependencies current with Dependabot|build: add the make contract targets|chore: add the shared .editorconfig|docs: add the ADR template" \
    "$(remote fixture-shell log --reverse --format=%s "main..$br" | paste -sd'|' -)"
check "shell: Refs trailers, last Closes" "Refs #1|Refs #1|Refs #1|Refs #1|Closes #1" \
    "$(remote fixture-shell log --reverse --format='%(trailers:only,unfold)%b' "main..$br" | grep -E '^(Refs|Closes) #' | paste -sd'|' -)"
check "shell: every commit has a why" 5 "$(remote fixture-shell log --format='%b' "main..$br" | grep -cE '^[A-Z][^#]+\.$')"
check "shell: files added" ".editorconfig .github/dependabot.yml .github/workflows/ci.yml .github/workflows/issue-labeler.yml .github/workflows/lint-pr-review.yml .github/workflows/scorecard.yml Makefile docs/adr/0000-template.md" \
    "$(remote fixture-shell diff --name-only main "$br" | paste -sd' ' -)"
check "shell: stale skipped (not in the release)" 1 "$(grep -c 'unavailable .github/workflows/stale.yml: stale-issues.yml is not in willardcsoriano/.github v1.4.0 yet' <<< "$out")"
check "shell: pinned to the newest tag" 4 "$(remote fixture-shell grep -h '@v1.4.0' "$br" -- .github/workflows | wc -l)"
check "shell: no ruff without python" "" "$(remote fixture-shell show "$br:.github/workflows/lint-pr-review.yml" | grep ruff || true)"
check "shell: no ruff lookup without python" 0 "$(grep -c 'astral-sh/ruff' "$FAKE_GH_STATE/log" || true)"
mf=$(remote fixture-shell show "$br:Makefile")
check "shell: Makefile lints shell" 1 "$(grep -c 'xargs -0 -r shellcheck' <<< "$mf")"
check "shell: Makefile runs tests/*.sh" 1 "$(grep -c "'tests/\*.sh' | xargs -0 -r -n1 bash" <<< "$mf")"
check "shell: Makefile declares no e2e" 1 "$(grep -c '^E2E := none$' <<< "$mf")"
check "shell: issue title" "chore(conventions): adopt the shared workflows and defaults" "$(jq -r .title "$FAKE_GH_STATE/issues/fixture-shell/1.json")"
check "shell: issue lists files" 1 "$(jq -r .body "$FAKE_GH_STATE/issues/fixture-shell/1.json" | grep -c '^- `Makefile`$')"
check "shell: issue keeps security settings out" 0 "$(jq -r .body "$FAKE_GH_STATE/issues/fixture-shell/1.json" | grep -ciE 'secret scanning|codeql|vulnerab' || true)"
check "shell: PR head and base" "$br main" "$(jq -r '"\(.headRefName) \(.baseRefName)"' "$FAKE_GH_STATE/prs/fixture-shell/2.json")"
check "shell: PR closes the issue" 1 "$(jq -r .body "$FAKE_GH_STATE/prs/fixture-shell/2.json" | grep -c '^Closes #1$')"
check "shell: no attribution anywhere" 0 "$( { remote fixture-shell log --format=%B "main..$br"; jq -r .body "$FAKE_GH_STATE"/issues/*/*.json "$FAKE_GH_STATE"/prs/*/*.json; } |
    grep -ciE 'co-authored|generated with|claude|anthropic|\bai\b' || true)"
check "shell: never merges" 0 "$(grep -cE 'pr merge|git push.* main' "$FAKE_GH_STATE/log" || true)"
r="$api/fixture-shell"
check "shell: merge commits on" true "$(jq .allow_merge_commit "$r.json")"
check "shell: secret scanning on" "enabled enabled" "$(jq -r '.security_and_analysis | "\(.secret_scanning.status) \(.secret_scanning_push_protection.status)"' "$r.json")"
check "shell: rebase/squash untouched" "null null" "$(jq -r '"\(.allow_rebase_merge) \(.allow_squash_merge)"' "$r.json")"
check "shell: Dependabot alerts on" 0 "$( [ -f "$r/vulnerability-alerts.json" ] && echo 0 || echo 1)"
check "shell: security updates on" true "$(jq .enabled "$r/automated-security-fixes.json")"
check "shell: private vuln reporting on" true "$(jq .enabled "$r/private-vulnerability-reporting.json")"
check "shell: CodeQL configured" "configured default" "$(jq -r '"\(.state) \(.query_suite)"' "$r/code-scanning/default-setup.json")"
check "shell: one ruleset, protect main" "1 protect main" "$(jq -r '"\(length) \(.[0].name)"' "$r/rulesets.json")"
check "shell: first ruleset has no status-check rule (nothing on main reports one)" "deletion,non_fast_forward,pull_request" \
    "$(jq -r '[.[0].rules[].type] | join(",")' "$r/rulesets.json")"
check "shell: no check-runs lookup before a ci caller is on main" 0 "$(grep -c 'check-runs' "$FAKE_GH_STATE/log" || true)"
check "shell: description left to you" 1 "$(grep -c "needs-you  description is empty" <<< "$out")"
check "shell: description not invented" "" "$(jq -r .description "$r.json")"

# ------------------------------------- second run while the PR is open
before=$(snapshot)
run fixture-shell
check "shell rerun: exit 0" 0 "$rc"
check "shell rerun: no writes" "" "$(writes)"
check "shell rerun: nothing changed" "$before" "$(snapshot)"
check "shell rerun: points at the open PR" 1 "$(grep -c 'pending    PR #2 is still open' <<< "$out")"
check "shell rerun: does not re-plan settings" 0 "$(grep -c '^  set ' <<< "$out" || true)"

# --------------------------------------------- after the PR is merged
# GitHub keeps the branch after a merge, and the issue closes with the PR.
# Callers are on main now, but no ci / make run has finished yet.
remote fixture-shell update-ref refs/heads/main "refs/heads/$br"
jq '.state = "MERGED"' "$FAKE_GH_STATE/prs/fixture-shell/2.json" > "$tmp/pr" && mv "$tmp/pr" "$FAKE_GH_STATE/prs/fixture-shell/2.json"
jq '.state = "CLOSED"' "$FAKE_GH_STATE/issues/fixture-shell/1.json" > "$tmp/is" && mv "$tmp/is" "$FAKE_GH_STATE/issues/fixture-shell/1.json"
run fixture-shell
check "shell merged: exit 0" 0 "$rc"
check "shell merged: PUTs the ruleset it made, nothing else" "gh api -X PUT repos/willardcsoriano/fixture-shell/rulesets/1 --input - --silent" "$(writes | sed 's/ *$//')"
check "shell merged: lint / review now required" "lint / review" \
    "$(jq -r '.[0].rules[] | select(.type == "required_status_checks") | [.parameters.required_status_checks[].context] | join(",")' "$r/rulesets.json")"
check "shell merged: still one ruleset, same id" "1 1 protect main" "$(jq -r '"\(length) \(.[0].id) \(.[0].name)"' "$r/rulesets.json")"
check "shell merged: ci / make waits for a green run" 1 "$(grep -c 'waiting    ci / make not required yet: needs a green run on main; re-run adopt after one' <<< "$out")"
check "shell merged: asked for that check run on main" 1 "$(grep -c 'check-runs.*check_name=ci\\ /\\ make' "$FAKE_GH_STATE/log")"
check "shell merged: nothing to add" 0 "$(grep -cE '^  (add|conflict) ' <<< "$out" || true)"

# A green ci / make on main's head: the re-run adds it, keeping the rest.
mkdir -p "$api/fixture-shell/commits/main"
echo '{"check_runs":[{"name":"ci / make","conclusion":"success"}]}' > "$api/fixture-shell/commits/main/check-runs.json"
run fixture-shell
check "shell green: exit 0" 0 "$rc"
check "shell green: one PUT" 1 "$(writes | grep -c -- '-X PUT .*rulesets/1')"
check "shell green: reported as a set line" 1 "$(grep -c '^  set        ruleset "protect main": also require ci / make$' <<< "$out")"
check "shell green: lint and ci required, union" "lint / review,ci / make" \
    "$(jq -r '.[0].rules[] | select(.type == "required_status_checks") | [.parameters.required_status_checks[].context] | join(",")' "$r/rulesets.json")"
check "shell green: other rules intact" "deletion,non_fast_forward,pull_request,required_status_checks" "$(jq -r '[.[0].rules[].type] | join(",")' "$r/rulesets.json")"
before=$(snapshot)
run fixture-shell
check "shell settled: exit 0" 0 "$rc"
check "shell settled: no writes" "" "$(writes)"
check "shell settled: nothing changed" "$before" "$(snapshot)"
check "shell settled: says no-op" 1 "$(grep -c 'no-op      nothing to change' <<< "$out")"

# The release now ships stale-issues.yml: a new gap, a fresh issue and PR,
# on a fresh branch (1-adopt-conventions is still on the remote).
echo '{}' > "$api/.github/contents/.github/workflows/stale-issues.yml.json"
run fixture-shell
check "shell stale: exit 0" 0 "$rc"
check "shell stale: adds only stale.yml" ".github/workflows/stale.yml" "$(remote fixture-shell diff --name-only main 3-adopt-conventions)"
check "shell stale: fresh issue, not the closed one" 1 "$(grep -c 'issue      https://github.com/willardcsoriano/fixture-shell/issues/3$' <<< "$out")"
check "shell stale: fresh PR" 1 "$(grep -c 'pr         https://github.com/willardcsoriano/fixture-shell/pull/4$' <<< "$out")"
check "shell stale: old branch kept, new one made" "refs/heads/1-adopt-conventions refs/heads/3-adopt-conventions refs/heads/main" \
    "$(remote fixture-shell for-each-ref --format='%(refname)' | paste -sd' ' -)"
check "shell stale: PR head" "3-adopt-conventions" "$(jq -r .headRefName "$FAKE_GH_STATE/prs/fixture-shell/4.json")"
stale_caller=$(remote fixture-shell show 3-adopt-conventions:.github/workflows/stale.yml)
check "shell stale: caller grants actions and issues at the job" "actions: write issues: write" "$(grep -oE '(actions|issues): write' <<< "$stale_caller" | paste -sd' ' -)"
rm "$api/.github/contents/.github/workflows/stale-issues.yml.json"

# ------------- a closed, unmerged PR: its open issue and branch are reused
fixture fixture-reuse public "Invented" 'a.sh=#!/bin/sh'
run fixture-reuse
check "reuse: first run opens issue 1, PR 2" "1 2" "$(grep -oE '(issues/1|pull/2)$' <<< "$out" | tr -dc '0-9\n' | paste -sd' ' -)"
jq '.state = "CLOSED"' "$FAKE_GH_STATE/prs/fixture-reuse/2.json" > "$tmp/pr" && mv "$tmp/pr" "$FAKE_GH_STATE/prs/fixture-reuse/2.json"
run fixture-reuse
check "reuse: exit 0" 0 "$rc"
check "reuse: says the open issue is reused" 1 "$(grep -c 'issue      https://github.com/willardcsoriano/fixture-reuse/issues/1 (open already, reused)' <<< "$out")"
check "reuse: no second issue" 1 "$(find "$FAKE_GH_STATE/issues/fixture-reuse" -name '*.json' | wc -l)"
check "reuse: first free branch name" "refs/heads/1-adopt-conventions refs/heads/1-adopt-conventions-2 refs/heads/main" \
    "$(remote fixture-reuse for-each-ref --format='%(refname)' | paste -sd' ' -)"
check "reuse: PR from the -2 branch" "1-adopt-conventions-2" "$(jq -r .headRefName "$FAKE_GH_STATE/prs/fixture-reuse/3.json")"
check "reuse: closes the reused issue" 1 "$(jq -r .body "$FAKE_GH_STATE/prs/fixture-reuse/3.json" | grep -c '^Closes #1$')"
before=$(snapshot)
run fixture-reuse
check "reuse: the open -2 PR counts as pending" 1 "$(grep -c 'pending    PR #3 is still open' <<< "$out")"
check "reuse: and nothing is written" "" "$(writes)"
check "reuse: nothing changed" "$before" "$(snapshot)"

# ------------------------------- private repo with conflicting files
fixture fixture-conflict private "Invented repo for tests" \
    'pyproject.toml=[project]
name = "x"' \
    'app.py=print(1)' \
    'Makefile=build:
	echo build' \
    '.editorconfig=[*]
indent_size = 2' \
    '.github/workflows/ci.yml=name: own ci
on: push
jobs: {}' \
    '.github/workflows/review.yml=jobs:
  lint:
    uses: willardcsoriano/.github/.github/workflows/lint-review.yml@v1.3.0'
seedhead=$(remote fixture-conflict rev-parse main)
run fixture-conflict
check "conflict: exit 0" 0 "$rc"
check "conflict: reports Makefile" 1 "$(grep -c 'conflict   Makefile (lacks: help,lint,test,e2e,ci): left as it is' <<< "$out")"
check "conflict: reports .editorconfig" 1 "$(grep -c 'conflict   .editorconfig: left as it is' <<< "$out")"
check "conflict: reports a ci.yml that isn't the caller" 1 "$(grep -c 'conflict   .github/workflows/ci.yml: left as it is' <<< "$out")"
br=1-adopt-conventions
for f in Makefile .editorconfig .github/workflows/ci.yml .github/workflows/review.yml; do
    check "conflict: $f unchanged" "$(remote fixture-conflict show "$seedhead:$f")" "$(remote fixture-conflict show "$br:$f")"
done
check "conflict: only the gaps added" ".github/dependabot.yml .github/workflows/issue-labeler.yml docs/adr/0000-template.md" \
    "$(remote fixture-conflict diff --name-only main "$br" | paste -sd' ' -)"
check "conflict: lint caller found by content, not added" 0 "$(remote fixture-conflict ls-tree --name-only "$br" .github/workflows/ | grep -c lint-pr-review || true)"
check "conflict: no scorecard on private" 0 "$(remote fixture-conflict ls-tree --name-only "$br" .github/workflows/ | grep -c scorecard || true)"
check "conflict: dependabot covers pip" "github-actions pip" "$(remote fixture-conflict show "$br:.github/dependabot.yml" | sed -n 's/.*package-ecosystem: //p' | paste -sd' ' -)"
check "conflict: issue lists the conflicts" 1 "$(jq -r .body "$FAKE_GH_STATE/issues/fixture-conflict/1.json" | grep -c '^- `.editorconfig`$')"
check "conflict: resolved ruff from its releases" 1 "$(grep -c 'repos/astral-sh/ruff/releases/latest' "$FAKE_GH_STATE/log")"
check "conflict: private, no ruleset/CodeQL/secret calls" "" "$(grep -E 'rulesets|code-scanning|private-vulnerability|--input' "$FAKE_GH_STATE/log" || true)"
check "conflict: private n/a said" 1 "$(grep -c 'n/a        ruleset, secret scanning, CodeQL' <<< "$out")"
check "conflict: Dependabot still on for private" true "$(jq .enabled "$api/fixture-conflict/automated-security-fixes.json")"
check "conflict: has a description" 0 "$(grep -c 'needs-you  description' <<< "$out" || true)"

# --------------------- nothing detectable: no required check on ci / make
fixture fixture-bare public "Invented" 'README.md=# x'
run fixture-bare
check "bare: exit 0" 0 "$rc"
check "bare: Makefile says configure me" 2 "$(remote fixture-bare show 1-adopt-conventions:Makefile | grep -c 'configure me:')"
check "bare: ruleset has no status-check rule (no deadlock)" "deletion,non_fast_forward,pull_request" \
    "$(jq -r '[.[0].rules[].type] | join(",")' "$api/fixture-bare/rulesets.json")"

# ------- a public repo whose own Makefile lacks the contract: no ci / make
fixture fixture-partial public "Invented" 'Makefile=build:
	echo build' 'a.sh=#!/bin/sh'
run fixture-partial
check "partial: exit 0" 0 "$rc"
check "partial: Makefile reported, not replaced" 1 "$(grep -c 'conflict   Makefile (lacks: help,lint,test,e2e,ci): left as it is' <<< "$out")"
check "partial: ruleset has no status-check rule (no deadlock)" "deletion,non_fast_forward,pull_request" \
    "$(jq -r '[.[0].rules[].type] | join(",")' "$api/fixture-partial/rulesets.json")"

# --------------------------- an existing ruleset is reported, not replaced
fixture fixture-ruled public "Invented" 'a.sh=#!/bin/sh'
echo '[{"id":7,"name":"mine","target":"branch","rules":[{"type":"deletion"}]}]' > "$api/fixture-ruled/rulesets.json"
before=$(cat "$api/fixture-ruled/rulesets.json")
run fixture-ruled
check "ruled: ruleset untouched" "$before" "$(cat "$api/fixture-ruled/rulesets.json")"
check "ruled: no POST" 0 "$(grep -c -- '-X POST' "$FAKE_GH_STATE/log" || true)"
# Nothing on main is a caller yet, so no check is wanted; the foreign
# ruleset is still only reported on.
check "ruled: says what it lacks" 1 "$(grep -c 'needs-you  existing ruleset lacks MISSING(non_fast_forward,pull_request,required_status_checks)' <<< "$out")"
check "ruled: no PUT either" 0 "$(grep -c -- '-X PUT.*rulesets' "$FAKE_GH_STATE/log" || true)"

# Same, with callers on main and a green run: a ruleset not named "protect
# main" is reported on and left alone, never edited.
mk_ready=$'help: ## h\nlint: ## l\n\t@true\ntest: ## t\n\t@true\ne2e: ## e\n\t@true\nci: lint test e2e ## c'
fixture fixture-ruled2 public "Invented" "Makefile=$mk_ready" \
    '.github/workflows/lint.yml=jobs:
  lint:
    uses: willardcsoriano/.github/.github/workflows/lint-review.yml@v1.3.0'
mkdir -p "$api/fixture-ruled2/commits/main"
echo '{"check_runs":[{"conclusion":"success"}]}' > "$api/fixture-ruled2/commits/main/check-runs.json"
echo '[{"id":7,"name":"mine","target":"branch","rules":[{"type":"deletion"}]}]' > "$api/fixture-ruled2/rulesets.json"
before=$(cat "$api/fixture-ruled2/rulesets.json")
run fixture-ruled2
check "ruled2: someone else's ruleset untouched" "$before" "$(cat "$api/fixture-ruled2/rulesets.json")"
check "ruled2: reports the missing check too" 1 "$(grep -c 'existing ruleset lacks MISSING(non_fast_forward,pull_request,required_status_checks,check:lint / review)' <<< "$out")"

# --------- check names come from the repo's own job ids, on main only
fixture fixture-named public "Invented" "Makefile=$mk_ready" \
    '.github/workflows/lint.yml=jobs:
  review:
    uses: willardcsoriano/.github/.github/workflows/lint-review.yml@v1.3.0' \
    '.github/workflows/build.yml=jobs:
  build:
    uses: willardcsoriano/.github/.github/workflows/make-ci.yml@v1.3.0'
mkdir -p "$api/fixture-named/commits/main"
echo '{"check_runs":[{"conclusion":"success"}]}' > "$api/fixture-named/commits/main/check-runs.json"
run fixture-named
check "named: exit 0" 0 "$rc"
check "named: checks follow the job ids" "review / review,build / make" \
    "$(jq -r '.[0].rules[] | select(.type == "required_status_checks") | [.parameters.required_status_checks[].context] | join(",")' "$api/fixture-named/rulesets.json")"
check "named: asked for build / make, not ci / make" 1 "$(grep -c 'check_name=build\\ /\\ make' "$FAKE_GH_STATE/log")"

# ----------------- a red or missing ci run on main: not required, said so
fixture fixture-red public "Invented" "Makefile=$mk_ready" \
    '.github/workflows/ci.yml=jobs:
  ci:
    uses: willardcsoriano/.github/.github/workflows/make-ci.yml@v1.3.0'
mkdir -p "$api/fixture-red/commits/main"
echo '{"check_runs":[{"conclusion":"failure"}]}' > "$api/fixture-red/commits/main/check-runs.json"
run fixture-red
check "red: exit 0" 0 "$rc"
check "red: not required" "deletion,non_fast_forward,pull_request" "$(jq -r '[.[0].rules[].type] | join(",")' "$api/fixture-red/rulesets.json")"
check "red: says why" 1 "$(grep -c 'waiting    ci / make not required yet: needs a green run on main; re-run adopt after one' <<< "$out")"
fixture fixture-unready public "Invented" 'Makefile=help:
	@true
lint:
	@echo "configure me: x"; exit 1
test:
e2e:
ci:' \
    '.github/workflows/ci.yml=jobs:
  ci:
    uses: willardcsoriano/.github/.github/workflows/make-ci.yml@v1.3.0'
mkdir -p "$api/fixture-unready/commits/main"
echo '{"check_runs":[{"conclusion":"success"}]}' > "$api/fixture-unready/commits/main/check-runs.json"
run fixture-unready
check "unready: a green run does not make an unconfigured Makefile required" "deletion,non_fast_forward,pull_request" "$(jq -r '[.[0].rules[].type] | join(",")' "$api/fixture-unready/rulesets.json")"
check "unready: says the Makefile is why" 1 "$(grep -c 'waiting    ci / make not required yet: the Makefile on main' <<< "$out")"

# ---------- advanced CodeQL setup: default setup is left as it is
fixture fixture-codeql public "Invented" 'a.sh=#!/bin/sh' \
    '.github/workflows/codeql.yml=jobs:
  analyze:
    runs-on: ubuntu-latest
    steps:
      - uses: github/codeql-action/analyze@0123456789abcdef # v3'
run fixture-codeql
check "codeql wf: exit 0" 0 "$rc"
check "codeql wf: says so" 1 "$(grep -c 'codeql     CodeQL workflow present; default setup left as it is' <<< "$out")"
check "codeql wf: default setup untouched" not-configured "$(jq -r .state "$api/fixture-codeql/code-scanning/default-setup.json")"
check "codeql wf: no write to code-scanning" 0 "$(grep -c 'code-scanning/default-setup.*-X\|-X.*code-scanning' "$FAKE_GH_STATE/log" || true)"

# ---- a step that fails stops the repo: no PR, exit 1 (set -e is inert here)
# The repo ignores one file adopt wants to add, so `git add` of it fails
# after the other files of its commit group were staged.
fixture fixture-addfail public "Invented" 'a.sh=#!/bin/sh' '.gitignore=.github/workflows/issue-labeler.yml'
run fixture-addfail
check "addfail: exit 1" 1 "$rc"
check "addfail: says which step" 1 "$(grep -c '^  failed     git add .github/workflows/issue-labeler.yml$' <<< "$out")"
check "addfail: no PR created" 0 "$(find "$FAKE_GH_STATE/prs/fixture-addfail" -name '*.json' 2>/dev/null | wc -l)"
check "addfail: no pr create call" 0 "$(grep -c 'pr create' "$FAKE_GH_STATE/log" || true)"
check "addfail: nothing pushed" "refs/heads/main" "$(remote fixture-addfail for-each-ref --format='%(refname)')"
check "addfail: settings are still applied" true "$(jq .allow_merge_commit "$api/fixture-addfail.json")"

# ------------------- a setting GitHub refuses is reported, the rest applied
fixture fixture-forbidden public "Invented" 'a.sh=#!/bin/sh'
echo "403 Forbidden" > "$api/fixture-forbidden/code-scanning/default-setup.json.fail"
run fixture-forbidden
check "forbidden: exit 1" 1 "$rc"
check "forbidden: reported" 1 "$(grep -c 'failed     CodeQL default setup: gh: Forbidden (HTTP 403)' <<< "$out")"
check "forbidden: state unchanged" not-configured "$(jq -r .state "$api/fixture-forbidden/code-scanning/default-setup.json")"
check "forbidden: others still applied" true "$(jq .enabled "$api/fixture-forbidden/private-vulnerability-reporting.json")"
check "forbidden: PR still opened" 1 "$(find "$FAKE_GH_STATE/prs/fixture-forbidden" -name "*.json" | wc -l)"

# ------------------- ruff's release unreadable: refuse to guess its pin
fixture fixture-py public "Invented" 'requirements.txt=requests'
mv "$ruff_release" "$ruff_release.off"
run fixture-py
mv "$ruff_release.off" "$ruff_release"
check "py down: exit 1" 1 "$rc"
check "py down: says it won't guess" 1 "$(grep -c "cannot resolve ruff's newest release; not guessing one" <<< "$out")"
check "py down: no writes" "" "$(writes)"
check "py down: no branch" "refs/heads/main" "$(remote fixture-py for-each-ref --format='%(refname)')"

# ------------------------------------------------------------ odd inputs
run nope-not-a-fixture
check "unknown repo: exit 1" 1 "$rc"
check "unknown repo: said" 1 "$(grep -c '== nope-not-a-fixture: not found' <<< "$out")"
run --dry-run
check "no repo: usage" 2 "$rc"
run --force fixture-dry
check "unknown flag: usage" 2 "$rc"
mv "$api/.github/tags.json" "$tmp/tags"
echo '[{"name":"v1"}]' > "$api/.github/tags.json"
run --dry-run fixture-dry
check "no semver tag: refuses" 2 "$rc"
mv "$tmp/tags" "$api/.github/tags.json"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
