# shellcheck shell=bash
# The constants below are read by the scripts that source this file.
# shellcheck disable=SC2034
# conventions: the one copy of the rules that audit-repos.sh checks and
# adopt-repo.sh applies (and project-backfill.sh uses). Sourced, never run.
# Every function but the two conv_fetch_* at the end is pure: it takes file
# contents or JSON on stdin or as arguments and prints a verdict or a
# generated file, so the rules are table-tested without a network
# (conventions.test.sh). Other fetching is the callers' job.
#
# Verdict words, shared by both scripts: ok, n/a, MISSING(..), OLD(..),
# HAS(..), OFF(..), EMPTY, NO-E2E. Anything but ok and n/a is a problem.

CONV_OWNER=willardcsoriano
CONV_SHARED="$CONV_OWNER/.github"
CONV_PROJECT_TITLE=Work

# Make contract targets every repo exposes, in help order.
CONV_MAKE_TARGETS=(help lint test e2e ci)

# A dependency on any of these means the repo has a UI, so it needs e2e.
CONV_UI_DEPS=(react react-dom vue svelte next nuxt @angular/core astro vite solid-js)

# Paths whose presence shadows what the shared repo provides.
CONV_COPY_PATHS=(
    .github/ISSUE_TEMPLATE
    .github/pull_request_template.md
    .github/scripts/label-issue.sh
    .github/workflows/shellcheck-pr-review.yml
    .github/CONTRIBUTING.md CONTRIBUTING.md docs/CONTRIBUTING.md
    .github/SECURITY.md SECURITY.md docs/SECURITY.md
)

# Shared workflows a repo calls, by key: the reusable file in the shared
# repo, and the caller path adopt writes. Detection is by content, in any
# workflow file, so a caller under another name still counts.
declare -A CONV_WF_REUSABLE=(
    [lint]=lint-review.yml
    [labeler]=label-issues.yml
    [ci]=make-ci.yml
    [stale]=stale-issues.yml
    [scorecard]=scorecard-analysis.yml
)
declare -A CONV_WF_CALLER=(
    [lint]=.github/workflows/lint-pr-review.yml
    [labeler]=.github/workflows/issue-labeler.yml
    [ci]=.github/workflows/ci.yml
    [stale]=.github/workflows/stale.yml
    [scorecard]=.github/workflows/scorecard.yml
)
# In adopt order; scorecard is for public repos only.
CONV_WF_KEYS=(lint labeler ci stale scorecard)

# Required status checks are "<caller job> / <reusable job>". The reusable
# job's name is fixed by the shared workflow; the caller's is whatever the
# repo calls its job (conv_caller_jobs), "lint" and "ci" in what adopt writes.
CONV_JOB_LINT="review"
CONV_JOB_CI="make"
CONV_CHECK_LINT="lint / $CONV_JOB_LINT"
CONV_CHECK_CI="ci / $CONV_JOB_CI"

# Rule types the public default-branch ruleset must carry.
CONV_RULE_TYPES=(deletion non_fast_forward pull_request required_status_checks)

# ---------------------------------------------------------------- verdicts

# stdin: tag names, one per line. Prints the newest vX.Y.Z; status 1 if none.
conv_latest_tag() {
    local t
    t=$(grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1) || true
    [ -n "$t" ] || return 1
    printf '%s\n' "$t"
}

# conv_calls KEY [self]; stdin: workflow file contents. Status 0 when any of
# them calls the shared reusable workflow for KEY, at any ref. With "self"
# (the shared repo auditing itself), a same-commit call (uses: ./) counts too.
conv_calls() {
    # Comments don't count: a reusable workflow's own header shows its caller.
    grep -Eq "^[^#]*$(_conv_calls_re "$@")"
}

# The regex (ERE) for a `uses:` of KEY's reusable workflow; see conv_calls.
_conv_calls_re() {
    local file=${CONV_WF_REUSABLE[$1]//./\\.}
    local re="uses:[[:space:]]*${CONV_SHARED//./\\.}/\\.github/workflows/$file@"
    [ "${2:-}" = self ] && re="($re|uses:[[:space:]]*\\./\\.github/workflows/$file([[:space:]]|$))"
    printf '%s\n' "$re"
}

# conv_caller_jobs KEY [self]; stdin: workflow contents (any number of
# files). Prints the id of each job under `jobs:` whose `uses:` calls KEY's
# reusable workflow, one per line; nothing when none does. Assumes job keys
# are indented two spaces and their `uses:` four; comments don't count.
conv_caller_jobs() {
    CONV_RE="^[^#]*$(_conv_calls_re "$@")" awk '
        BEGIN { re = ENVIRON["CONV_RE"] }
        /^jobs:/ { injobs = 1; job = ""; next }
        /^[^ \t#]/ { injobs = 0 }
        injobs && /^  [A-Za-z0-9_-]+:/ { job = $0; sub(/^  /, "", job); sub(/:.*/, "", job); next }
        injobs && job != "" && /^    uses:/ && $0 ~ re { print job }'
}

# conv_calls_verdict KEY [self]; stdin: workflow contents. Prints ok or MISSING.
conv_calls_verdict() {
    if conv_calls "$@"; then echo ok; else echo MISSING; fi
}

# conv_pin_verdict LATEST; stdin: workflow contents. Prints n/a (calls
# nothing shared), ok (every pin is LATEST) or OLD(pin,..).
conv_pin_verdict() {
    local pins
    pins=$(grep -vE '^[[:space:]]*#' | grep -oE "uses:[[:space:]]*${CONV_SHARED//./\\.}/\\.github/workflows/[A-Za-z0-9_.-]+\\.yml@[^[:space:]\"']+" |
        sed 's/.*@//' | sort -u) || true
    if [ -z "$pins" ]; then echo n/a
    elif [ "$pins" = "$1" ]; then echo ok
    else printf 'OLD(%s)\n' "$(grep -vxF "$1" <<< "$pins" | paste -sd, -)"; fi
}

# stdin: existing paths, one per line (any subset of CONV_COPY_PATHS).
# Prints ok or HAS(path,..), paths shown without a leading .github/.
conv_copies_verdict() {
    local found
    found=$(grep -vE '^[[:space:]]*$' | sed 's#^\.github/##' | paste -sd, -) || true
    if [ -z "$found" ]; then echo ok; else printf 'HAS(%s)\n' "$found"; fi
}

# stdin: a Makefile. Prints the contract targets it lacks, one per line.
conv_make_missing() {
    local defined t
    defined=$(awk '/^[A-Za-z0-9_. -]+:([^=]|$)/ { sub(/:.*/, ""); n = split($0, w, /[ \t]+/); for (i = 1; i <= n; i++) if (w[i] != "") print w[i] }')
    for t in "${CONV_MAKE_TARGETS[@]}"; do
        grep -qxF "$t" <<< "$defined" || echo "$t"
    done
}

# stdin: a Makefile. Status 0 when a recipe still says "configure me"
# (a comment mentioning it doesn't count).
conv_make_unconfigured() { grep -q $'^\t.*configure me'; }

# stdin: a Makefile. Status 0 when `make ci` can be a required check: every
# contract target exists and no recipe still says "configure me". Requiring
# a check that can only fail would block every PR, the adopt PR included.
conv_make_ready() {
    local mk
    mk=$(cat)
    [ -z "$(conv_make_missing <<< "$mk")" ] && ! conv_make_unconfigured <<< "$mk"
}

# stdin: a Makefile. Status 0 when it declares no end-to-end suite.
conv_make_declares_no_e2e() { grep -Eq '^E2E[[:space:]]*:?=[[:space:]]*none([[:space:]]|$)'; }

# conv_ci_verdict WORKFLOWS MAKEFILE [self] (contents; MAKEFILE empty = absent).
# Prints ok, MISSING(make-ci.yml), MISSING(Makefile) or MISSING(make:t,..).
conv_ci_verdict() {
    local missing
    if ! conv_calls ci "${3:-}" <<< "$1"; then echo "MISSING(${CONV_WF_REUSABLE[ci]})"; return; fi
    if [ -z "$2" ]; then echo "MISSING(Makefile)"; return; fi
    missing=$(conv_make_missing <<< "$2" | paste -sd, -)
    if [ -z "$missing" ]; then echo ok; else printf 'MISSING(make:%s)\n' "$missing"; fi
}

# stdin: package.json. Prints every dependency name (all dependency kinds).
conv_deps() {
    jq -r '[.dependencies, .devDependencies, .peerDependencies, .optionalDependencies]
        | map(. // {} | keys) | add | unique | .[]' 2>/dev/null || true
}

# conv_ui_verdict PACKAGE_JSON MAKEFILE (contents; empty = absent).
# n/a without a UI framework dependency; with one, NO-E2E when the Makefile
# declares E2E := none or has no e2e target, else ok.
conv_ui_verdict() {
    local deps d ui='' missing
    deps=$(conv_deps <<< "$1")
    for d in "${CONV_UI_DEPS[@]}"; do
        if grep -qxF "$d" <<< "$deps"; then ui=$d; break; fi
    done
    if [ -z "$ui" ]; then echo n/a; return; fi
    missing=$(conv_make_missing <<< "$2")
    if [ -z "$2" ] || conv_make_declares_no_e2e <<< "$2" || grep -qx e2e <<< "$missing"; then
        echo NO-E2E
    else
        echo ok
    fi
}

# conv_desc_verdict DESCRIPTION. Prints ok or EMPTY.
conv_desc_verdict() {
    if [ -z "${1//[[:space:]]/}" ]; then echo EMPTY; else echo ok; fi
}

# stdin: dependabot.yml. Status 0 when it keeps github-actions current.
conv_dependabot_ok() {
    grep -Eq "^[[:space:]]*-?[[:space:]]*package-ecosystem:[[:space:]]*[\"']?github-actions[\"']?[[:space:]]*$"
}

# conv_deps_verdict DEPENDABOT_YML ALERTS (on|off). Prints ok,
# MISSING(dependabot.yml) or OFF(alerts); the file is checked first.
conv_deps_verdict() {
    if ! conv_dependabot_ok <<< "$1"; then echo "MISSING(dependabot.yml)"
    elif [ "$2" != on ]; then echo "OFF(alerts)"
    else echo ok; fi
}

# stdin: workflow contents. Status 0 when one runs CodeQL itself
# (github/codeql-action/analyze), i.e. advanced setup is in place.
conv_has_codeql_workflow() {
    grep -Eq '^[^#]*uses:[[:space:]]*github/codeql-action/analyze([/@[:space:]]|$)'
}

# conv_scan_verdict VISIBILITY CODEQL_STATE WORKFLOWS [self]. Private: n/a. Public:
# OFF(codeql) unless default setup is configured, then MISSING(scorecard)
# unless a workflow calls the shared Scorecard workflow, else ok.
conv_scan_verdict() {
    if [ "$1" != public ]; then echo n/a
    # An advanced-setup CodeQL workflow counts: adopt leaves those alone.
    elif [ "$2" != configured ] && ! conv_has_codeql_workflow <<< "$3"; then echo "OFF(codeql)"
    elif ! conv_calls scorecard "${4:-}" <<< "$3"; then echo "MISSING(scorecard)"
    else echo ok; fi
}

# conv_vulnrep_verdict VISIBILITY ENABLED (true|false, from GET
# repos/O/R/private-vulnerability-reporting). The shared SECURITY.md sends
# reporters there, so a public repo needs it on. Private: n/a.
conv_vulnrep_verdict() {
    if [ "$1" != public ]; then echo n/a
    elif [ "$2" = true ]; then echo ok
    else echo OFF; fi
}

# conv_rules_verdict [CONTEXT..]; stdin: the JSON array from
# GET repos/O/R/rules/branches/BRANCH (the rules in effect). Prints ok or
# MISSING(type,..,check:context,..): rule types first, then each wanted
# required status check it doesn't name.
conv_rules_verdict() {
    local json types ctxs missing=() t c
    json=$(cat)
    types=$(jq -r '.[].type' <<< "$json" 2>/dev/null) || types=
    ctxs=$(jq -r '.[] | select(.type == "required_status_checks")
        | .parameters.required_status_checks[]?.context' <<< "$json" 2>/dev/null) || ctxs=
    for t in "${CONV_RULE_TYPES[@]}"; do grep -qxF "$t" <<< "$types" || missing+=("$t"); done
    for c in "$@"; do grep -qxF "$c" <<< "$ctxs" || missing+=("check:$c"); done
    if [ "${#missing[@]}" -eq 0 ]; then echo ok
    else printf 'MISSING(%s)\n' "$(IFS=,; echo "${missing[*]}")"; fi
}

# GraphQL for the two inputs above, shared by audit-repos.sh and
# project-backfill.sh (run with gh api graphql --paginate).
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
CONV_GQL_PROJECTS='query($endCursor: String) {
  viewer { projectsV2(first: 100, after: $endCursor) {
    nodes { id number title closed } pageInfo { hasNextPage endCursor } } } }'
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
CONV_GQL_OPEN_ISSUES='query($owner: String!, $name: String!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    issues(states: OPEN, first: 100, after: $endCursor) {
      nodes { url projectItems(first: 50) { nodes { project { id } } } }
      pageInfo { hasNextPage endCursor } } } }'

# conv_pick_project TITLE; stdin: JSON array of {id, number, title, closed}
# (viewer.projectsV2.nodes). Prints "ID NUMBER" of the one open project with
# exactly that title; status 1, with the count on stderr, unless there is
# exactly one. Never falls back to a number or a partial match.
conv_pick_project() {
    local hits n
    hits=$(jq -r --arg t "$1" '.[] | select(.title == $t and (.closed | not)) | "\(.id) \(.number)"') || return 1
    n=$(grep -c . <<< "$hits") || true
    if [ "$n" -ne 1 ]; then
        echo "conventions: $n open projects titled \"$1\", need exactly one" >&2
        return 1
    fi
    printf '%s\n' "$hits"
}

# conv_issues_outside PROJECT_ID; stdin: a stream of issue objects
# {url, projectItems: {nodes: [{project: {id}}]}}. Prints the URL of each
# issue not in that project.
conv_issues_outside() {
    jq -r --arg p "$1" 'select(any(.projectItems.nodes[]?; .project.id == $p) | not) | .url'
}

# --------------------------------------------------------- stack detection

# conv_detect PACKAGE_JSON; stdin: the repo's tracked paths, one per line.
# Prints the facts adopt builds from, one per line: shell, shell-tests,
# python, python-tests, node, node-lint, node-test, playwright, and for node
# one package manager: pm-pnpm, pm-npm or pm-yarn. The manager is what
# package.json's packageManager field names, else the lockfile present
# (pnpm-lock.yaml, then yarn.lock, then package-lock.json), else pnpm.
conv_detect() {
    local files deps pm
    files=$(cat)
    grep -Eq '\.(sh|bash)$' <<< "$files" && echo shell
    grep -Eq '(\.test\.sh$|^tests/.*\.sh$)' <<< "$files" && echo shell-tests
    grep -Eq '^(pyproject\.toml|requirements[^/]*\.txt)$' <<< "$files" && echo python
    grep -Eq '^tests/' <<< "$files" && grep -Eq '\.py$' <<< "$files" && echo python-tests
    if grep -qxF package.json <<< "$files"; then
        echo node
        pm=$(jq -r '(.packageManager // "") | split("@")[0]' <<< "$1" 2>/dev/null) || pm=
        case $pm in pnpm | npm | yarn) ;; *)
            if grep -qxF pnpm-lock.yaml <<< "$files"; then pm=pnpm
            elif grep -qxF yarn.lock <<< "$files"; then pm=yarn
            elif grep -qxF package-lock.json <<< "$files"; then pm=npm
            else pm=pnpm; fi ;;
        esac
        echo "pm-$pm"
        jq -e '(.scripts.lint // "") | length > 0' <<< "$1" >/dev/null 2>&1 && echo node-lint
        jq -e '(.scripts.test // "") | length > 0' <<< "$1" >/dev/null 2>&1 && echo node-test
        deps=$(conv_deps <<< "$1")
        grep -qxF @playwright/test <<< "$deps" && echo playwright
    fi
    return 0
}

# ------------------------------------------------------------- generators

# The caller's header: what it is and where its logic lives.
_conv_wf_head() {
    printf '%s\n' "name: $1" "" \
        "# Calls the shared $2 in $CONV_SHARED; the logic lives there." \
        "# Move the pin to adopt a newer release (see that repo's README)." ""
}

# conv_gen_workflow KEY TAG BRANCH [NAME=VALUE..]. Prints the caller for KEY
# pinned to TAG; BRANCH is the default branch for push triggers. Each
# NAME=VALUE becomes a `with:` input, written verbatim (quote strings).
conv_gen_workflow() {
    local key=$1 tag=$2 branch=$3 kv
    shift 3
    if [ -z "${CONV_WF_REUSABLE[$key]+set}" ]; then
        echo "conventions: no workflow '$key'" >&2
        return 1
    fi
    local uses="$CONV_SHARED/.github/workflows/${CONV_WF_REUSABLE[$key]}@$tag"
    case $key in
        lint)
            _conv_wf_head "Lint review" "${CONV_WF_REUSABLE[$key]}"
            printf '%s\n' "on:" "  pull_request:" "    types: [opened, synchronize, reopened]" \
                "permissions:" "  contents: read" "  pull-requests: write" \
                "jobs:" "  lint:" "    uses: $uses" ;;
        labeler)
            _conv_wf_head "Label issues" "${CONV_WF_REUSABLE[$key]}"
            printf '%s\n' "on:" "  issues:" "    types: [opened, edited, reopened]" \
                "permissions:" "  contents: read" "  issues: write" \
                "jobs:" "  label:" "    uses: $uses" ;;
        ci)
            _conv_wf_head "CI" "${CONV_WF_REUSABLE[$key]}"
            printf '%s\n' "on:" "  pull_request:" "  push:" "    branches: [$branch]" \
                "permissions:" "  contents: read" "  pull-requests: write" \
                "jobs:" "  ci:" "    uses: $uses" ;;
        stale)
            _conv_wf_head "Stale issues" "${CONV_WF_REUSABLE[$key]}"
            printf '%s\n' "on:" "  schedule:" '    - cron: "17 4 * * 1"' "  workflow_dispatch:" \
                "permissions: {}" \
                "jobs:" "  stale:" "    permissions:" "      actions: write" "      issues: write" \
                "    uses: $uses" ;;
        scorecard)
            # No top-level env or defaults, and read-all at the top: the
            # Scorecard action rejects workflows that grant more.
            _conv_wf_head "Scorecard" "${CONV_WF_REUSABLE[$key]}"
            printf '%s\n' "on:" "  push:" "    branches: [$branch]" "  schedule:" '    - cron: "23 5 * * 2"' \
                "permissions: read-all" \
                "jobs:" "  scorecard:" "    permissions:" "      security-events: write" \
                "      id-token: write" "      contents: read" "      actions: read" \
                "    uses: $uses" ;;
    esac
    if [ "$#" -gt 0 ]; then
        echo "    with:"
        for kv in "$@"; do printf '      %s: %s\n' "${kv%%=*}" "${kv#*=}"; done
    fi
}

# conv_gen_dependabot FACT..; facts as conv_detect prints them.
conv_gen_dependabot() {
    local eco facts=" $* "
    echo "version: 2"
    echo "updates:"
    for eco in github-actions npm pip; do
        case $eco in
            npm) [[ $facts == *" node "* ]] || continue ;;
            pip) [[ $facts == *" python "* ]] || continue ;;
        esac
        printf '%s\n' "  - package-ecosystem: $eco" '    directory: "/"' "    schedule:" "      interval: weekly"
    done
}

# A target whose recipe fails until someone fills it in.
_conv_configure_me() {
    printf '%s: ## %s\n' "$1" "$2"
    printf '\t@echo "configure me: %s" >&2; exit 1\n' "$3"
}

# conv_gen_makefile RUFF_VERSION FACT..; facts as conv_detect prints them.
# RUFF_VERSION is used only when the facts include python.
conv_gen_makefile() {
    local ruff=$1
    shift
    local facts=" $* " lint=() test=() node='' run install exec
    _conv_fact() { [[ $facts == *" $1 "* ]]; }
    _conv_fact node && node=node_modules
    # How this repo's package manager runs a script, installs, and runs a
    # binary. Yarn's setup varies too much to guess (classic or berry, the
    # offline cache), so its recipes are stubs that name it.
    run="corepack pnpm run" install="corepack pnpm install" exec="corepack pnpm exec"
    if _conv_fact pm-npm; then run="npm run" install="npm ci" exec="npx"; fi
    if _conv_fact shell; then
        lint+=("git ls-files -z --cached --others --exclude-standard -- '*.sh' '*.bash' | xargs -0 -r shellcheck")
        _conv_fact shell-tests && test+=("git ls-files -z --cached --others --exclude-standard -- '*.test.sh' 'tests/*.sh' | xargs -0 -r -n1 bash")
    fi
    if _conv_fact python; then
        lint+=("pipx run ruff==\$(RUFF_VERSION) check .")
        _conv_fact python-tests && test+=("python3 -m pytest")
    fi
    if _conv_fact pm-yarn; then
        lint+=("@echo \"configure me: run this repo's yarn lint script here\" >&2; exit 1")
        test+=("@echo \"configure me: run this repo's yarn test script here\" >&2; exit 1")
    else
        _conv_fact node-lint && lint+=("$run lint")
        _conv_fact node-test && test+=("$run test")
    fi

    echo "# The make contract: every repo exposes help, lint, test, e2e and ci,"
    echo "# and CI runs \`make ci\` through the shared make-ci.yml. A target that"
    echo "# says \"configure me\" fails on purpose until it does real work."
    echo ""
    echo ".DEFAULT_GOAL := help"
    echo ".PHONY: ${CONV_MAKE_TARGETS[*]}"
    [[ $facts == *" python "* ]] && { echo ""; echo "RUFF_VERSION := $ruff"; }
    if [[ $facts != *" playwright "* ]]; then
        echo ""
        echo "# No end-to-end suite yet: an explicit, visible declaration. Replace"
        echo "# it with a real suite when the repo gets one; the audit flags a repo"
        echo "# with a UI framework that still declares none."
        echo "E2E := none"
    fi
    echo ""
    echo "help: ## List the targets"
    # shellcheck disable=SC2016 # make variables, written literally
    printf '\t@awk '\''BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  %%-6s %%s\\n", $$1, $$2}'\'' $(MAKEFILE_LIST)\n'
    echo ""
    if [ "${#lint[@]}" -gt 0 ]; then
        echo "lint:${node:+ $node} ## Static checks"
        lint=("${lint[@]/#/$'\t'}")
        printf '%s\n' "${lint[@]}"
    else
        _conv_configure_me lint "Static checks" "put this repo's linters in the lint target"
    fi
    echo ""
    if [ "${#test[@]}" -gt 0 ]; then
        echo "test:${node:+ $node} ## Unit and integration tests"
        test=("${test[@]/#/$'\t'}")
        printf '%s\n' "${test[@]}"
    else
        _conv_configure_me test "Unit and integration tests" "put this repo's unit and integration tests in the test target"
    fi
    echo ""
    if [[ $facts == *" playwright "* ]] && ! _conv_fact pm-yarn; then
        echo "e2e: node_modules ## End-to-end tests (Playwright)"
        printf '\t%s\n' "$exec playwright install chromium" "$exec playwright test"
    elif [[ $facts == *" playwright "* ]]; then
        _conv_configure_me e2e "End-to-end tests (Playwright)" "run Playwright through yarn in the e2e target"
    else
        echo "e2e: ## End-to-end tests (none declared)"
        printf '\t@echo "e2e: none declared (E2E := none in Makefile)"\n'
    fi
    echo ""
    echo "ci: lint test e2e ## Everything CI runs"
    if [ -n "$node" ]; then
        echo ""
        echo "node_modules: package.json"
        if _conv_fact pm-yarn; then
            printf '\t@echo "configure me: install dependencies with yarn here" >&2; exit 1\n'
        else
            printf '\t%s\n' "$install" "@touch node_modules"
        fi
    fi
}

conv_gen_editorconfig() {
    cat <<'EOF'
root = true

[*]
charset = utf-8
end_of_line = lf
insert_final_newline = true
trim_trailing_whitespace = true

[*.md]
trim_trailing_whitespace = false

[Makefile]
indent_style = tab
EOF
}

# stdin: an .editorconfig. Status 0 when it is a root config with LF endings.
conv_editorconfig_ok() {
    local c
    c=$(cat)
    grep -Eq '^root[[:space:]]*=[[:space:]]*true' <<< "$c" &&
        grep -Eq '^end_of_line[[:space:]]*=[[:space:]]*lf' <<< "$c"
}

CONV_ADR_SECTIONS=("## Overview" "## Context" "## Options" "## Decision" "## Reason" "## What would change it")

conv_gen_adr_template() {
    cat <<'EOF'
# NNNN: Title of the decision

## Overview

This is the template for an architecture decision record (ADR): one decision that spans several parts of the repo and binds its future. Copy it to `docs/adr/NNNN-short-slug.md` with the next free number, replace this overview with a few sentences that state the decision and its reason for a reader with thirty seconds, and fill each section below. Keep one decision per file. When a later decision replaces this one, mark this record superseded and link its replacement rather than deleting it, because why a choice was abandoned still binds the future.

Status: Proposed | Accepted | Superseded by NNNN

## Context

The problem, and the forces and constraints that make it a decision.

## Options

Each option considered, with its main trade-off.

## Decision

The option chosen, stated plainly.

## Reason

Why this option beat the others.

## What would change it

The evidence or change in circumstances that would reopen this decision.
EOF
}

# stdin: an ADR template. Status 0 when it has every required section.
conv_adr_template_ok() {
    local c s
    c=$(cat)
    for s in "${CONV_ADR_SECTIONS[@]}"; do grep -qxF "$s" <<< "$c" || return 1; done
    grep -q '^Status:' <<< "$c"
}

# conv_ruleset_json CONTEXT..: the body for POST repos/O/R/rulesets. With no
# CONTEXT it has no required_status_checks rule at all: an empty one is
# refused, and a check nothing reports would block every merge.
conv_ruleset_json() {
    jq -n --args '{
        name: "protect main", target: "branch", enforcement: "active",
        conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
        bypass_actors: [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "pull_request"}],
        rules: ([
            {type: "deletion"},
            {type: "non_fast_forward"},
            {type: "pull_request", parameters: {
                required_approving_review_count: 0, dismiss_stale_reviews_on_push: false,
                require_code_owner_review: false, require_last_push_approval: false,
                required_review_thread_resolution: false,
                allowed_merge_methods: ["merge", "squash", "rebase"]}}
        ] + (if ($ARGS.positional | length) == 0 then [] else
            [{type: "required_status_checks", parameters: {
                strict_required_status_checks_policy: false,
                required_status_checks: [$ARGS.positional[] | {context: .}]}}]
            end))}' "$@"
}

# conv_missing_checks CONTEXT..; stdin: a rules array (GET .../rules/branches/B).
# Prints each CONTEXT no required_status_checks rule names, one per line.
conv_missing_checks() {
    local have c
    have=$(jq -r '.[] | select(.type == "required_status_checks")
        | .parameters.required_status_checks[]?.context' 2>/dev/null) || have=
    for c in "$@"; do grep -qxF "$c" <<< "$have" || printf '%s\n' "$c"; done
}

# conv_ruleset_with_checks CONTEXT..; stdin: one ruleset as GET
# repos/O/R/rulesets/ID returns it. Prints the body for the PUT that adds
# each CONTEXT it doesn't require yet. Everything else is carried over as it
# is: no rule is removed or loosened, and existing checks keep their fields.
conv_ruleset_with_checks() {
    jq --args '
        ($ARGS.positional) as $want
        | {name, target, enforcement, conditions, bypass_actors, rules}
        | with_entries(select(.value != null))
        | .rules |= (
            if any(.[]; .type == "required_status_checks")
            then map(if .type == "required_status_checks" then
                    (.parameters.required_status_checks // []) as $have
                    | .parameters.required_status_checks = $have + [
                        $want[] | select(. as $c | $have | map(.context) | index($c) | not) | {context: .}]
                else . end)
            else . + [{type: "required_status_checks", parameters: {
                strict_required_status_checks_policy: false,
                required_status_checks: [$want[] | {context: .}]}}]
            end)' "$@"
}

# ---------------------------------------------- fetchers (the only impure part)

# conv_fetch_project: "ID NUMBER" of the one open project titled
# CONV_PROJECT_TITLE, resolved by title through gh; status 1 otherwise.
conv_fetch_project() {
    gh api graphql --paginate -f query="$CONV_GQL_PROJECTS" --jq '.data.viewer.projectsV2.nodes[]' |
        jq -s . | conv_pick_project "$CONV_PROJECT_TITLE"
}

# conv_fetch_outside REPO PROJECT_ID: URLs of REPO's open issues not in it.
conv_fetch_outside() {
    gh api graphql --paginate -f owner="$CONV_OWNER" -f name="$1" -f query="$CONV_GQL_OPEN_ISSUES" \
        --jq '.data.repository.issues.nodes[]' | conv_issues_outside "$2"
}
