#!/usr/bin/env bash
# Table tests for lib/conventions.sh: every rule the audit checks and adopt
# applies, on literal inputs, with no network. Generated files are checked
# by running them (make, git) and by feeding them back to the rules, so the
# generator and the checker cannot drift apart.
#
#   bash scripts/lib/conventions.test.sh
# Single-quoted $ and backticks below are literals on purpose.
# shellcheck disable=SC2016
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR source=conventions.sh
. "$here/conventions.sh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
# check NAME EXPECTED ACTUAL
check() {
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  want: %q\n  got:  %q\n' "$1" "$2" "$3"
    fi
}
# status CMD..: prints the exit status of CMD (stdin passes through).
status() { if "$@"; then echo 0; else echo 1; fi; }
# qstatus CMD..: the same, with CMD's own output discarded.
qstatus() { if "$@" >/dev/null 2>&1; then echo 0; else echo 1; fi; }

S=willardcsoriano/.github/.github/workflows

# --- conv_latest_tag
check "tag: newest semver, not lexical" v1.10.0 "$(printf 'v1\nv1.9.0\nv1.10.0\nv2-beta\n' | conv_latest_tag)"
check "tag: moving v1 ignored" v1.1.0 "$(printf 'v1\nv1.1.0\n' | conv_latest_tag)"
check "tag: none" 1 "$(printf 'v1\nlatest\n' | status conv_latest_tag)"
check "tag: empty input" 1 "$(status conv_latest_tag < /dev/null)"

# --- conv_calls: by content, any file, any ref, never in a comment
check "calls: plain" 0 "$(echo "    uses: $S/lint-review.yml@v1.1.0" | status conv_calls lint)"
check "calls: list item, sha ref" 0 "$(echo "  - uses: $S/lint-review.yml@0123abc" | status conv_calls lint)"
check "calls: other workflow" 1 "$(echo "    uses: $S/label-issues.yml@v1.1.0" | status conv_calls lint)"
check "calls: other owner" 1 "$(echo "    uses: someone/.github/.github/workflows/lint-review.yml@v1" | status conv_calls lint)"
check "calls: dot is literal" 1 "$(echo "    uses: willardcsoriano/x-github/.github/workflows/lint-review.yml@v1" | status conv_calls lint)"
check "calls: commented out" 1 "$(echo "#       uses: $S/lint-review.yml@v1.1.0" | status conv_calls lint)"
check "calls: no ref" 1 "$(echo "    uses: $S/lint-review.yml" | status conv_calls lint)"
check "calls: scorecard name" 0 "$(echo "    uses: $S/scorecard-analysis.yml@v1.2.0" | status conv_calls scorecard)"
check "calls: scorecard.yml is not it" 1 "$(echo "    uses: $S/scorecard.yml@v1.2.0" | status conv_calls scorecard)"
check "calls: local, not self" 1 "$(echo "    uses: ./.github/workflows/lint-review.yml" | status conv_calls lint)"
check "calls: local, self" 0 "$(echo "    uses: ./.github/workflows/lint-review.yml" | status conv_calls lint self)"
check "calls: local lookalike, self" 1 "$(echo "    uses: ./.github/workflows/lint-review.yml.bak" | status conv_calls lint self)"
check "calls: empty" 1 "$(status conv_calls ci < /dev/null)"
check "calls_verdict" MISSING "$(conv_calls_verdict labeler < /dev/null)"

# --- conv_caller_jobs: the job ids that call a shared workflow
callers=$(printf '%s\n' "name: x" "on: push" "jobs:" "  lint:" "    uses: $S/lint-review.yml@v1.2.0" \
    "  review:" "    # uses: $S/lint-review.yml@v1.2.0" "    uses: $S/label-issues.yml@v1.2.0" \
    "  other:" "    runs-on: x" "    steps:" "      - uses: actions/checkout@v4")
check "jobs: the calling job" lint "$(conv_caller_jobs lint <<< "$callers")"
check "jobs: another key" review "$(conv_caller_jobs labeler <<< "$callers")"
check "jobs: none" "" "$(conv_caller_jobs ci <<< "$callers")"
check "jobs: nothing at all" "" "$(conv_caller_jobs ci < /dev/null)"
check "jobs: a step's uses is not a job call" "" "$(printf '%s\n' jobs: "  build:" "    steps:" "      - uses: $S/lint-review.yml@v1" | conv_caller_jobs lint)"
check "jobs: commented out" "" "$(printf '%s\n' jobs: "  lint:" "#   uses: $S/lint-review.yml@v1" | conv_caller_jobs lint)"
check "jobs: outside jobs: is ignored" "" "$(printf '%s\n' "env:" "  X: uses: $S/lint-review.yml@v1" | conv_caller_jobs lint)"
check "jobs: two files, two callers" "lint a-lint" "$(printf '%s\n' jobs: "  lint:" "    uses: $S/lint-review.yml@v1" "---" jobs: "  a-lint:" "    uses: $S/lint-review.yml@v2" | conv_caller_jobs lint | paste -sd' ' -)"
check "jobs: self call" ci "$(printf '%s\n' jobs: "  ci:" "    uses: ./.github/workflows/make-ci.yml # zizmor" | conv_caller_jobs ci self)"
check "jobs: local call is not shared without self" "" "$(printf '%s\n' jobs: "  ci:" "    uses: ./.github/workflows/make-ci.yml" | conv_caller_jobs ci)"
check "jobs: generated callers" "lint labeler ci stale scorecard" "$(for k in "${CONV_WF_KEYS[@]}"; do conv_gen_workflow "$k" v1 main | conv_caller_jobs "$k" | sed "s/^label\$/labeler/;s/^ci\$/ci/" ; done | paste -sd' ' -)"

# --- conv_pin_verdict
check "pin: nothing shared" n/a "$(echo "uses: actions/checkout@v4" | conv_pin_verdict v1.1.0)"
check "pin: all newest" ok "$(printf '%s\n' "uses: $S/lint-review.yml@v1.1.0" "uses: $S/label-issues.yml@v1.1.0" | conv_pin_verdict v1.1.0)"
check "pin: old ones listed" "OLD(v1,v1.0.9)" "$(printf '%s\n' "uses: $S/lint-review.yml@v1" "uses: $S/ci.yml@v1.0.9" "uses: $S/x.yml@v1.1.0" | conv_pin_verdict v1.1.0)"
check "pin: comment ignored" ok "$(printf '%s\n' "# uses: $S/lint-review.yml@v1" "uses: $S/lint-review.yml@v1.1.0" | conv_pin_verdict v1.1.0)"

# --- conv_copies_verdict
check "copies: none" ok "$(conv_copies_verdict < /dev/null)"
check "copies: listed" "HAS(SECURITY.md,docs/CONTRIBUTING.md)" "$(printf '.github/SECURITY.md\ndocs/CONTRIBUTING.md\n' | conv_copies_verdict)"
check "copies: list covers root CONTRIBUTING" 0 "$(printf '%s\n' "${CONV_COPY_PATHS[@]}" | grep -qxF CONTRIBUTING.md && echo 0)"

# --- conv_make_missing
full_make=$'help: ## h\nlint: ## l\ntest: ## t\ne2e: ## e\nci: lint test e2e ## c'
check "make: complete" "" "$(conv_make_missing <<< "$full_make")"
check "make: none" "help lint test e2e ci" "$(conv_make_missing < /dev/null | paste -sd' ' -)"
check "make: multi-target line" "help ci" "$(printf 'lint test e2e:\n\techo\n' | conv_make_missing | paste -sd' ' -)"
check "make: variables are not targets" "lint test e2e ci" "$(printf 'help:\nlint := x\ntest ?= y\ne2e=z\n' | conv_make_missing | paste -sd' ' -)"
check "make: recipe lines are not targets" "test e2e ci" "$(printf 'help:\nlint:\n\ttest: x\n' | conv_make_missing | paste -sd' ' -)"
check "make: prefix is not the target" "lint" "$(printf 'help:\nlinter:\ntest:\ne2e:\nci:\n' | conv_make_missing)"
check "make: unconfigured" 0 "$(printf 'test:\n\t@echo "configure me: x"; exit 1\n' | status conv_make_unconfigured)"
check "make: configured" 1 "$(status conv_make_unconfigured <<< "$full_make")"
check "make ready: complete and configured" 0 "$(status conv_make_ready <<< "$full_make")"
check "make ready: a target missing" 1 "$(printf 'help:\nlint:\ntest:\ne2e:\n' | status conv_make_ready)"
check "make ready: configure me left" 1 "$(printf '%s\ntest:\n\t@echo "configure me: x"; exit 1\n' "$full_make" | status conv_make_ready)"
check "make ready: empty" 1 "$(status conv_make_ready < /dev/null)"
check "make: E2E := none" 0 "$(echo 'E2E := none' | status conv_make_declares_no_e2e)"
check "make: E2E = none" 0 "$(echo 'E2E = none' | status conv_make_declares_no_e2e)"
check "make: E2E := nonesuch" 1 "$(echo 'E2E := nonesuch' | status conv_make_declares_no_e2e)"
check "make: commented E2E" 1 "$(echo '# E2E := none' | status conv_make_declares_no_e2e)"

# --- conv_ci_verdict
ciwf="    uses: $S/make-ci.yml@v1.2.0"
check "ci: ok" ok "$(conv_ci_verdict "$ciwf" "$full_make")"
check "ci: no caller" "MISSING(make-ci.yml)" "$(conv_ci_verdict "" "$full_make")"
check "ci: no Makefile" "MISSING(Makefile)" "$(conv_ci_verdict "$ciwf" "")"
check "ci: targets" "MISSING(make:help,e2e)" "$(conv_ci_verdict "$ciwf" $'lint:\ntest:\nci:')"
check "ci: self" ok "$(conv_ci_verdict "    uses: ./.github/workflows/make-ci.yml" "$full_make" self)"

# --- conv_ui_verdict
react='{"dependencies":{"react":"^19"}}'
check "ui: no package.json" n/a "$(conv_ui_verdict "" "")"
check "ui: no UI dep" n/a "$(conv_ui_verdict '{"dependencies":{"express":"5"}}' "")"
check "ui: lookalike dep" n/a "$(conv_ui_verdict '{"dependencies":{"react-icons":"5","vitest":"3"}}' "")"
check "ui: malformed json" n/a "$(conv_ui_verdict '{not json' "")"
check "ui: UI, no Makefile" NO-E2E "$(conv_ui_verdict "$react" "")"
check "ui: UI, declares none" NO-E2E "$(conv_ui_verdict "$react" "$full_make"$'\nE2E := none')"
check "ui: UI, no e2e target" NO-E2E "$(conv_ui_verdict "$react" $'help:\nlint:')"
check "ui: UI, e2e" ok "$(conv_ui_verdict "$react" "$full_make")"
check "ui: devDependency vite" NO-E2E "$(conv_ui_verdict '{"devDependencies":{"vite":"7"}}' "")"
check "ui: scoped angular" NO-E2E "$(conv_ui_verdict '{"dependencies":{"@angular/core":"20"}}' "")"

# --- conv_desc_verdict, conv_deps_verdict, conv_scan_verdict, conv_vulnrep_verdict
check "desc: empty" EMPTY "$(conv_desc_verdict "")"
check "desc: blank" EMPTY "$(conv_desc_verdict $'  \t')"
check "desc: set" ok "$(conv_desc_verdict "Shared workflows")"
dep_ok=$'version: 2\nupdates:\n  - package-ecosystem: "github-actions"\n    directory: "/"'
check "deps: ok" ok "$(conv_deps_verdict "$dep_ok" on)"
check "deps: alerts off" "OFF(alerts)" "$(conv_deps_verdict "$dep_ok" off)"
check "deps: no file" "MISSING(dependabot.yml)" "$(conv_deps_verdict "" on)"
check "deps: npm only" "MISSING(dependabot.yml)" "$(conv_deps_verdict $'updates:\n  - package-ecosystem: npm' on)"
check "deps: commented" "MISSING(dependabot.yml)" "$(conv_deps_verdict '#  - package-ecosystem: github-actions' on)"
scwf="    uses: $S/scorecard-analysis.yml@v1.2.0"
check "scan: private" n/a "$(conv_scan_verdict private not-configured "")"
check "scan: codeql off" "OFF(codeql)" "$(conv_scan_verdict public not-configured "$scwf")"
check "scan: no scorecard" "MISSING(scorecard)" "$(conv_scan_verdict public configured "")"
check "scan: ok" ok "$(conv_scan_verdict public configured "$scwf")"
check "scan: advanced CodeQL workflow counts" ok "$(conv_scan_verdict public not-configured "$scwf
    steps:
      - uses: github/codeql-action/analyze@abc123")"
check "vulnrep: private" n/a "$(conv_vulnrep_verdict private false)"
check "vulnrep: off" OFF "$(conv_vulnrep_verdict public false)"
check "vulnrep: unknown is off" OFF "$(conv_vulnrep_verdict public "")"
check "vulnrep: on" ok "$(conv_vulnrep_verdict public true)"

# --- conv_rules_verdict
rules_full='[{"type":"deletion"},{"type":"non_fast_forward"},{"type":"pull_request"},
  {"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"lint / review"}]}}]'
check "rules: ok" ok "$(conv_rules_verdict "lint / review" <<< "$rules_full")"
check "rules: types only" ok "$(conv_rules_verdict <<< "$rules_full")"
check "rules: missing check" "MISSING(check:ci / make)" "$(conv_rules_verdict "lint / review" "ci / make" <<< "$rules_full")"
check "rules: none" "MISSING(deletion,non_fast_forward,pull_request,required_status_checks,check:lint / review)" \
    "$(conv_rules_verdict "lint / review" <<< '[]')"
check "rules: garbage" "MISSING(deletion,non_fast_forward,pull_request,required_status_checks)" \
    "$(conv_rules_verdict <<< 'gh: Not Found')"

# --- conv_ruleset_json round-trips through conv_rules_verdict
rs=$(conv_ruleset_json "lint / review" "ci / make")
check "ruleset: name" "protect main" "$(jq -r .name <<< "$rs")"
check "ruleset: default branch" "~DEFAULT_BRANCH" "$(jq -r '.conditions.ref_name.include[0]' <<< "$rs")"
check "ruleset: admin bypass via PR" "5 RepositoryRole pull_request" "$(jq -r '.bypass_actors[0] | "\(.actor_id) \(.actor_type) \(.bypass_mode)"' <<< "$rs")"
check "ruleset: no linear history" 0 "$(jq '[.rules[] | select(.type == "required_linear_history")] | length' <<< "$rs")"
check "ruleset: merge methods" "merge,squash,rebase" "$(jq -r '.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods | join(",")' <<< "$rs")"
check "ruleset: 0 approvals" 0 "$(jq '.rules[] | select(.type == "pull_request") | .parameters.required_approving_review_count' <<< "$rs")"
check "ruleset: satisfies the rule" ok "$(jq .rules <<< "$rs" | conv_rules_verdict "lint / review" "ci / make")"

# --- a ruleset with no checks has no required_status_checks rule at all
rs0=$(conv_ruleset_json)
check "ruleset: no checks omits the rule" 0 "$(jq '[.rules[] | select(.type == "required_status_checks")] | length' <<< "$rs0")"
check "ruleset: no checks keeps the other three" "deletion,non_fast_forward,pull_request" "$(jq -r '[.rules[].type] | join(",")' <<< "$rs0")"
check "ruleset: one check" "lint / review" "$(conv_ruleset_json "lint / review" | jq -r '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context')"

# --- conv_missing_checks, conv_ruleset_with_checks: add, never remove
check "missing checks: all present" "" "$(conv_missing_checks "lint / review" <<< "$rules_full")"
check "missing checks: some" "ci / make" "$(conv_missing_checks "lint / review" "ci / make" <<< "$rules_full")"
check "missing checks: no rule at all" "lint / review" "$(conv_missing_checks "lint / review" <<< '[{"type":"deletion"}]')"
check "missing checks: garbage" "a" "$(conv_missing_checks a <<< 'not json')"
existing=$(jq '. + {id: 9, source: "x", _links: {}, created_at: "t"}' <<< "$rs0")
withchk=$(conv_ruleset_with_checks "lint / review" "ci / make" <<< "$existing")
check "with checks: adds the rule when absent" "lint / review,ci / make" "$(jq -r '.rules[] | select(.type == "required_status_checks") | [.parameters.required_status_checks[].context] | join(",")' <<< "$withchk")"
check "with checks: read-only fields are dropped" "bypass_actors conditions enforcement name rules target" "$(jq -r 'keys | join(" ")' <<< "$withchk")"
check "with checks: other rules unchanged" "$(jq -c '.rules' <<< "$rs0")" "$(jq -c '.rules[:3]' <<< "$withchk")"
two=$(conv_ruleset_json "lint / review" "ext / x" | jq '.rules |= map(if .type == "required_status_checks" then .parameters.required_status_checks[1].integration_id = 15368 | .parameters.strict_required_status_checks_policy = true else . end)')
upd=$(conv_ruleset_with_checks "lint / review" "ci / make" <<< "$two")
check "with checks: union keeps existing, adds new once" "lint / review,ext / x,ci / make" "$(jq -r '.rules[] | select(.type == "required_status_checks") | [.parameters.required_status_checks[].context] | join(",")' <<< "$upd")"
check "with checks: existing check keeps its fields" 15368 "$(jq '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[1].integration_id' <<< "$upd")"
check "with checks: strict policy kept" true "$(jq '.rules[] | select(.type == "required_status_checks") | .parameters.strict_required_status_checks_policy' <<< "$upd")"
check "with checks: bypass and conditions kept" "$(jq -c '[.bypass_actors, .conditions]' <<< "$two")" "$(jq -c '[.bypass_actors, .conditions]' <<< "$upd")"
check "with checks: idempotent" "$(jq -cS . <<< "$upd")" "$(conv_ruleset_with_checks "lint / review" "ci / make" <<< "$upd" | jq -cS .)"

# --- CodeQL advanced setup
check "codeql wf: analyze step" 0 "$(echo '      - uses: github/codeql-action/analyze@abc # v3' | status conv_has_codeql_workflow)"
check "codeql wf: init alone is not it" 1 "$(echo '      - uses: github/codeql-action/init@abc' | status conv_has_codeql_workflow)"
check "codeql wf: commented" 1 "$(echo '#      - uses: github/codeql-action/analyze@abc' | status conv_has_codeql_workflow)"
check "codeql wf: lookalike action" 1 "$(echo '      - uses: github/codeql-action/analyzer@abc' | status conv_has_codeql_workflow)"
check "codeql wf: empty" 1 "$(status conv_has_codeql_workflow < /dev/null)"

# --- conv_pick_project: exactly one open project with exactly that title
p1='[{"id":"P1","number":1,"title":"Work","closed":false}]'
check "project: one" "P1 1" "$(conv_pick_project Work <<< "$p1")"
check "project: closed and lookalikes ignored" "P3 3" "$(conv_pick_project Work <<< '[{"id":"P1","number":1,"title":"Work","closed":true},
  {"id":"P2","number":2,"title":"Work 2","closed":false},{"id":"P4","number":4,"title":"work","closed":false},
  {"id":"P3","number":3,"title":"Work","closed":false}]')"
check "project: none" 1 "$(status conv_pick_project Work <<< '[]' 2>/dev/null)"
check "project: two" 1 "$(status conv_pick_project Work <<< '[{"id":"A","number":1,"title":"Work","closed":false},{"id":"B","number":2,"title":"Work","closed":false}]' 2>/dev/null)"
check "project: says why" "conventions: 2 open projects titled \"Work\", need exactly one" \
    "$(conv_pick_project Work 2>&1 >/dev/null <<< '[{"id":"A","number":1,"title":"Work","closed":false},{"id":"B","number":2,"title":"Work","closed":false}]' || true)"

# --- conv_issues_outside
issues='{"url":"u1","projectItems":{"nodes":[{"project":{"id":"P1"}}]}}
{"url":"u2","projectItems":{"nodes":[]}}
{"url":"u3","projectItems":{"nodes":[{"project":{"id":"OTHER"}},{"project":{"id":"P1"}}]}}
{"url":"u4","projectItems":{"nodes":[{"project":{"id":"OTHER"}}]}}'
check "outside: listed" "u2 u4" "$(conv_issues_outside P1 <<< "$issues" | paste -sd' ' -)"
check "outside: none" "" "$(conv_issues_outside P1 < /dev/null)"

# --- conv_detect
check "detect: shell with tests" "shell shell-tests" "$(printf 'a.sh\nb.test.sh\n' | conv_detect "" | paste -sd' ' -)"
check "detect: tests dir shell" "shell shell-tests" "$(printf 'tests/run.sh\n' | conv_detect "" | paste -sd' ' -)"
check "detect: bash, no tests" "shell" "$(printf 'x.bash\nREADME.md\n' | conv_detect "" | paste -sd' ' -)"
check "detect: nothing" "" "$(printf 'README.md\n' | conv_detect "" | paste -sd' ' -)"
check "detect: python" "python python-tests" "$(printf 'pyproject.toml\ntests/test_x.py\n' | conv_detect "" | paste -sd' ' -)"
check "detect: requirements-dev" "python" "$(printf 'requirements-dev.txt\nx.py\n' | conv_detect "" | paste -sd' ' -)"
check "detect: nested pyproject is not root" "" "$(printf 'sub/pyproject.toml\n' | conv_detect "" | paste -sd' ' -)"
check "detect: node scripts and playwright" "node pm-pnpm node-lint node-test playwright" \
    "$(printf 'package.json\n' | conv_detect '{"scripts":{"lint":"eslint .","test":"vitest"},"devDependencies":{"@playwright/test":"1"}}' | paste -sd' ' -)"
check "detect: node, no scripts" "node pm-pnpm" "$(printf 'package.json\n' | conv_detect '{"name":"x"}' | paste -sd' ' -)"
check "detect: node, empty script" "node pm-pnpm node-test" "$(printf 'package.json\n' | conv_detect '{"scripts":{"lint":"","test":"x"}}' | paste -sd' ' -)"

pmof() { conv_detect "$2" <<< "$1" | grep '^pm-' || true; }
check "detect pm: pnpm lockfile" pm-pnpm "$(pmof $'package.json\npnpm-lock.yaml' '{}')"
check "detect pm: npm lockfile" pm-npm "$(pmof $'package.json\npackage-lock.json' '{}')"
check "detect pm: yarn lockfile" pm-yarn "$(pmof $'package.json\nyarn.lock' '{}')"
check "detect pm: nothing means pnpm" pm-pnpm "$(pmof package.json '{}')"
check "detect pm: packageManager pnpm" pm-pnpm "$(pmof package.json '{"packageManager":"pnpm@10.1.0"}')"
check "detect pm: packageManager npm" pm-npm "$(pmof package.json '{"packageManager":"npm@11.0.0"}')"
check "detect pm: packageManager yarn" pm-yarn "$(pmof package.json '{"packageManager":"yarn@4.5.0+sha512.abc"}')"
check "detect pm: packageManager beats a stray lockfile" pm-pnpm "$(pmof $'package.json\npackage-lock.json' '{"packageManager":"pnpm@10.1.0"}')"
check "detect pm: unknown manager falls back to the lockfile" pm-npm "$(pmof $'package.json\npackage-lock.json' '{"packageManager":"bun@1.2.0"}')"
check "detect pm: malformed package.json" pm-yarn "$(pmof $'package.json\nyarn.lock' '{not json')"
check "detect pm: none without node" "" "$(pmof 'pnpm-lock.yaml' '{}')"

# --- workflow callers: the rule recognises what the generator writes
for key in "${CONV_WF_KEYS[@]}"; do
    out=$(conv_gen_workflow "$key" v9.9.9 trunk)
    check "gen $key: detected" 0 "$(status conv_calls "$key" <<< "$out")"
    check "gen $key: pinned" ok "$(conv_pin_verdict v9.9.9 <<< "$out")"
    others=0
    for k2 in "${CONV_WF_KEYS[@]}"; do
        [ "$k2" = "$key" ] || { conv_calls "$k2" <<< "$out" && others=$((others + 1)); } || true
    done
    check "gen $key: calls only itself" 0 "$others"
done
check "gen lint: job and triggers" 1 "$(conv_gen_workflow lint v1 main | grep -cE '^  lint:$|types: \[opened, synchronize, reopened\]' | awk '{print ($1 == 2)}')"
check "gen ci: push to default branch" 1 "$(conv_gen_workflow ci v1 trunk | grep -c 'branches: \[trunk\]')"
check "gen ci: inputs" $'    with:\n      node-version: "24"\n      playwright-report: true' \
    "$(conv_gen_workflow ci v1 main 'node-version="24"' playwright-report=true | tail -3)"
check "gen ci: no inputs, no with" 0 "$(conv_gen_workflow ci v1 main | grep -c 'with:' || true)"
sc=$(conv_gen_workflow scorecard v1 main)
check "gen scorecard: read-all at top" 1 "$(grep -c '^permissions: read-all$' <<< "$sc")"
check "gen scorecard: no dispatch" 0 "$(grep -c workflow_dispatch <<< "$sc" || true)"
check "gen scorecard: no top-level env/defaults" 0 "$(grep -cE '^(env|defaults):' <<< "$sc" || true)"
check "gen scorecard: job grants" 4 "$(grep -cE '^      (security-events: write|id-token: write|contents: read|actions: read)$' <<< "$sc")"
check "gen stale: dispatch and schedule" 2 "$(conv_gen_workflow stale v1 main | grep -cE '^  (schedule|workflow_dispatch):$')"
check "gen stale: no top-level grant" 1 "$(conv_gen_workflow stale v1 main | grep -c '^permissions: {}$')"
check "gen unknown key fails" 1 "$(status conv_gen_workflow nope v1 main 2>/dev/null)"

# --- permissions: a caller grants what the called workflow needs
perm="$here/check_permissions.py"
wfdir="$here/../../.github/workflows"
check "perms: PyYAML is importable" 0 "$(qstatus python3 -c 'import yaml')"
for key in "${CONV_WF_KEYS[@]}"; do
    conv_gen_workflow "$key" v9.9.9 main > "$tmp/gen-$key.yml"
    check "perms: generated $key covers ${CONV_WF_REUSABLE[$key]}" 0 "$(qstatus python3 "$perm" "$tmp/gen-$key.yml" "$wfdir/${CONV_WF_REUSABLE[$key]}")"
done
for pair in ci:make-ci issue-labeler:label-issues lint-pr-review:lint-review stale:stale-issues scorecard:scorecard-analysis; do
    check "perms: own ${pair%%:*}.yml covers ${pair##*:}.yml" 0 "$(qstatus python3 "$perm" "$wfdir/${pair%%:*}.yml" "$wfdir/${pair##*:}.yml")"
done
# Inline fixtures: the old stale caller (issues only), and the old scorecard
# shape (read-all in the called workflow, a caller granting four scopes).
cat > "$tmp/stale-old.yml" <<'EOF'
on: workflow_dispatch
permissions:
  issues: write
jobs:
  stale:
    uses: willardcsoriano/.github/.github/workflows/stale-issues.yml@v1
EOF
check "perms: old stale caller is flagged" 1 "$(qstatus python3 "$perm" "$tmp/stale-old.yml" "$wfdir/stale-issues.yml")"
check "perms: names the missing scope" "grants actions: none" "$(python3 "$perm" "$tmp/stale-old.yml" "$wfdir/stale-issues.yml" | grep -o 'grants actions: none' || true)"
mkdir -p "$tmp/called-old" "$tmp/called-new"
cat > "$tmp/called-old/scorecard-analysis.yml" <<'EOF'
on: workflow_call
permissions: read-all
jobs:
  analysis:
    runs-on: ubuntu-latest
    permissions:
      security-events: write
      id-token: write
      contents: read
      actions: read
    steps:
      - run: echo
EOF
sed '/^permissions: read-all$/d' "$tmp/called-old/scorecard-analysis.yml" > "$tmp/called-new/scorecard-analysis.yml"
check "perms: old scorecard shape (workflow-level read-all) is flagged" 1 "$(qstatus python3 "$perm" "$tmp/gen-scorecard.yml" "$tmp/called-old/scorecard-analysis.yml")"
check "perms: same file without it passes" 0 "$(qstatus python3 "$perm" "$tmp/gen-scorecard.yml" "$tmp/called-new/scorecard-analysis.yml")"
printf 'permissions: write-all\njobs:\n  j:\n    runs-on: x\n' > "$tmp/wa.yml"
printf 'jobs:\n  c:\n    permissions:\n      contents: read\n    uses: o/r/.github/workflows/wa.yml@v1\n' > "$tmp/wa-caller.yml"
check "perms: write-all request vs a read grant" 1 "$(qstatus python3 "$perm" "$tmp/wa-caller.yml" "$tmp/wa.yml")"
printf 'permissions: {}\njobs:\n  j:\n    runs-on: x\n' > "$tmp/none.yml"
printf 'jobs:\n  c:\n    permissions: {}\n    uses: o/r/.github/workflows/none.yml@v1\n' > "$tmp/none-caller.yml"
check "perms: empty request is always covered" 0 "$(qstatus python3 "$perm" "$tmp/none-caller.yml" "$tmp/none.yml")"
check "perms: a caller that never calls it is an error" 1 "$(qstatus python3 "$perm" "$tmp/gen-lint.yml" "$wfdir/stale-issues.yml")"
printf 'permissions: write-all\njobs:\n  c:\n    permissions: {}\n    uses: o/r/.github/workflows/lint-review.yml@v1\n' > "$tmp/ov.yml"
check "perms: a job-level grant overrides the top level" 1 "$(qstatus python3 "$perm" "$tmp/ov.yml" "$wfdir/lint-review.yml")"
printf 'permissions: write-all\njobs:\n  c:\n    uses: o/r/.github/workflows/lint-review.yml@v1\n' > "$tmp/wg.yml"
check "perms: write-all covers anything" 0 "$(qstatus python3 "$perm" "$tmp/wg.yml" "$wfdir/lint-review.yml")"
printf 'jobs:\n  c:\n    uses: o/r/.github/workflows/lint-review.yml@v1\n' > "$tmp/ng.yml"
check "perms: no grant at all falls short" 1 "$(qstatus python3 "$perm" "$tmp/ng.yml" "$wfdir/lint-review.yml")"
mkdir -p "$tmp/noyaml"
printf 'raise ImportError("blocked")\n' > "$tmp/noyaml/yaml.py"
check "perms: without PyYAML it fails loudly, never skips" 1 "$(qstatus env PYTHONPATH="$tmp/noyaml" python3 "$perm" "$tmp/gen-lint.yml" "$wfdir/lint-review.yml")"

# --- dependabot, editorconfig, ADR template
check "gen dependabot: actions only" "github-actions" "$(conv_gen_dependabot shell | sed -n 's/.*package-ecosystem: //p' | paste -sd' ' -)"
check "gen dependabot: npm and pip" "github-actions npm pip" "$(conv_gen_dependabot node python | sed -n 's/.*package-ecosystem: //p' | paste -sd' ' -)"
check "gen dependabot: passes the rule" ok "$(conv_deps_verdict "$(conv_gen_dependabot)" on)"
check "gen editorconfig: passes the rule" 0 "$(conv_gen_editorconfig | status conv_editorconfig_ok)"
check "editorconfig: not root" 1 "$(printf '[*]\nend_of_line = lf\n' | status conv_editorconfig_ok)"
adr=$(conv_gen_adr_template)
check "gen adr: passes the rule" 0 "$(status conv_adr_template_ok <<< "$adr")"
check "gen adr: first section is Overview" "## Overview" "$(grep -m1 '^## ' <<< "$adr")"
check "gen adr: status values" 1 "$(grep -c '^Status: Proposed | Accepted | Superseded by NNNN$' <<< "$adr")"
check "adr: missing a section" 1 "$(grep -vx '## Reason' <<< "$adr" | status conv_adr_template_ok)"

# --- Makefiles: run them for real
# mkrepo NAME FILE=CONTENT..: a git repo holding those files, committed.
mkrepo() {
    local d="$tmp/$1" kv
    shift
    mkdir -p "$d"
    git -C "$d" init --quiet
    for kv in "$@"; do
        mkdir -p "$(dirname "$d/${kv%%=*}")"
        printf '%s\n' "${kv#*=}" > "$d/${kv%%=*}"
    done
    git -C "$d" add -A
    git -C "$d" commit --quiet -m init
    printf '%s\n' "$d"
}

d=$(mkrepo shell 'ok.sh=#!/bin/sh
echo hi' 'tests/pass.sh=#!/bin/sh
exit 0')
conv_gen_makefile "" shell shell-tests > "$d/Makefile"
check "make shell: contract complete" "" "$(conv_make_missing < "$d/Makefile")"
check "make shell: configured" 1 "$(status conv_make_unconfigured < "$d/Makefile")"
check "make shell: declares no e2e" 0 "$(status conv_make_declares_no_e2e < "$d/Makefile")"
check "make shell: help lists the five" "help lint test e2e ci" "$(make -s -C "$d" help | awk '{print $1}' | paste -sd' ' -)"
check "make shell: default goal is help" "$(make -s -C "$d" help)" "$(make -s -C "$d")"
check "make shell: e2e message" "e2e: none declared (E2E := none in Makefile)" "$(make -s -C "$d" e2e)"
if command -v shellcheck >/dev/null; then
    check "make shell: ci passes" 0 "$(qstatus make -s -C "$d" ci)"
    printf 'echo $undefined_var_with_no_quotes\n' > "$d/bad.sh"   # untracked: still linted
    check "make shell: lint fails on a finding" 1 "$(qstatus make -s -C "$d" lint)"
    rm "$d/bad.sh"
fi
printf 'exit 3\n' > "$d/tests/fail.sh"
check "make shell: test fails on a failing test" 1 "$(qstatus make -s -C "$d" test)"
check "make shell: ci fails too" 1 "$(qstatus make -s -C "$d" ci)"

d=$(mkrepo bare 'README.md=# x')
conv_gen_makefile "" > "$d/Makefile"
check "make bare: unconfigured" 0 "$(status conv_make_unconfigured < "$d/Makefile")"
check "make bare: lint fails" 1 "$(qstatus make -s -C "$d" lint)"
check "make bare: says configure me" "configure me: put this repo's linters in the lint target" "$(make -s -C "$d" lint 2>&1 >/dev/null | head -1)"
check "make bare: test fails" 1 "$(qstatus make -s -C "$d" test)"
check "make bare: ci fails" 1 "$(qstatus make -s -C "$d" ci)"

mk=$(conv_gen_makefile 0.14.2 python python-tests)
check "make python: pinned ruff" 1 "$(grep -c '^RUFF_VERSION := 0.14.2$' <<< "$mk")"
check "make python: ruff via pipx" 1 "$(grep -c 'pipx run ruff==$(RUFF_VERSION) check .' <<< "$mk")"
check "make python: pytest" 1 "$(grep -c 'python3 -m pytest' <<< "$mk")"
check "make python, no tests: test unconfigured" 1 "$(conv_gen_makefile 0.14.2 python | grep -c 'configure me: put this repo.s unit')"
mk=$(conv_gen_makefile "" node node-lint playwright)
check "make node: pnpm lint" 1 "$(grep -c 'corepack pnpm run lint' <<< "$mk")"
check "make node: no test script, unconfigured" 1 "$(grep -c 'configure me: put this repo.s unit' <<< "$mk")"
check "make node: playwright e2e" 1 "$(grep -c 'corepack pnpm exec playwright test' <<< "$mk")"
check "make node: e2e declared" 1 "$(status conv_make_declares_no_e2e <<< "$mk")"
check "make node: UI with playwright passes ui" ok "$(conv_ui_verdict '{"dependencies":{"react":"19"}}' "$mk")"
mkpm=$(conv_gen_makefile "" node pm-npm node-lint node-test playwright)
check "make npm: npm ci" 1 "$(grep -c '^	npm ci$' <<< "$mkpm")"
check "make npm: run lint and test" "npm run lint npm run test" "$(grep -oE 'npm run (lint|test)' <<< "$mkpm" | paste -sd' ' -)"
check "make npm: npx playwright" "npx playwright install chromium npx playwright test" "$(grep -oE 'npx playwright [a-z]+( chromium)?' <<< "$mkpm" | paste -sd' ' -)"
check "make npm: no pnpm anywhere" 0 "$(grep -c pnpm <<< "$mkpm" || true)"
check "make npm: ready" 0 "$(status conv_make_ready <<< "$mkpm")"
mkpm=$(conv_gen_makefile "" node pm-yarn node-lint node-test playwright)
check "make yarn: lint, test, node_modules, e2e are stubs naming yarn" 4 "$(grep -c 'configure me:.*yarn' <<< "$mkpm")"
check "make yarn: not ready" 1 "$(status conv_make_ready <<< "$mkpm")"
check "make yarn: still the full contract" "" "$(conv_make_missing <<< "$mkpm")"
mkpm=$(conv_gen_makefile "" shell node pm-yarn)
check "make yarn+shell: shellcheck kept beside the yarn stub" 1 "$(grep -c 'xargs -0 -r shellcheck' <<< "$mkpm")"
check "make node: recipes use tabs" 0 "$(grep -cE '^ +(corepack|@)' <<< "$mk" || true)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
