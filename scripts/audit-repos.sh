#!/usr/bin/env bash
# audit-repos: check every repo on the account against the conventions this
# repo holds, and print one row per repo. Read-only: it only queries GitHub
# through gh (your login), so it sees private repos too and changes nothing.
# The rules themselves live in lib/conventions.sh, shared with adopt-repo.sh,
# which fixes what this finds.
#
#   bash scripts/audit-repos.sh               # active repos (not archived, not forks)
#   bash scripts/audit-repos.sh REPO [REPO..] # just these
#
# Columns (ok, or what is wrong; n/a where a check does not apply):
#   lint     a workflow calls the shared lint-review.yml
#   labeler  a workflow calls the shared label-issues.yml
#   pin      every shared workflow it calls is pinned to the newest release tag
#   copies   no local copy of what the shared repo provides (forms, template,
#            labeler script, the old shellcheck workflow, CONTRIBUTING.md or
#            SECURITY.md in .github/, the root or docs/)
#   merge    merge commits allowed (the merge method the workflow uses)
#   rules    public only: a ruleset on the default branch with PR-only,
#            no force-push, no deletion and the "lint / review" check required
#   secrets  public only: secret scanning and push protection on
#   vulnrep  public only: private vulnerability reporting on (SECURITY.md
#            sends reporters there)
#   ci       a workflow calls the shared make-ci.yml and the Makefile has the
#            contract targets (help, lint, test, e2e, ci)
#   ui       NO-E2E when package.json depends on a UI framework but the
#            Makefile declares no e2e suite; n/a without a UI framework
#   desc     EMPTY when the GitHub description (purpose statement) is blank
#   deps     .github/dependabot.yml keeps github-actions current and
#            Dependabot alerts are on
#   scan     public only: CodeQL default setup configured and a workflow
#            calls the shared scorecard-analysis.yml
#   project  open issues missing from the "Work" project (0 is clean)
# Exits 1 when any row has a problem, 2 when it cannot run at all.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib/conventions.sh
. "$here/lib/conventions.sh"

OWNER=$CONV_OWNER
SHARED=$CONV_SHARED

# A file's raw content, or nothing (and status 1) when it doesn't exist.
raw() { gh api -H "Accept: application/vnd.github.raw" "repos/$1/contents/$2" 2>/dev/null; }
exists() { gh api "repos/$1/contents/$2" --silent 2>/dev/null; }
# The HTTP status code of a GET, e.g. 204 or 404.
status() { { gh api -i "$1" 2>/dev/null || true; } | awk 'NR == 1 { print $2 }'; }

# The newest vX.Y.Z tag of the shared repo: what callers should pin.
latest=$(gh api "repos/$SHARED/tags" --paginate --jq '.[].name' | conv_latest_tag) || {
    echo "audit-repos: no vX.Y.Z tag on $SHARED" >&2
    exit 2
}

# The Work project, by its exact title; never by number.
project=$(conv_fetch_project) || {
    echo "audit-repos: cannot resolve the \"$CONV_PROJECT_TITLE\" project" >&2
    exit 2
}
project_id=${project%% *}

if [ "$#" -gt 0 ]; then
    repos=("$@")
else
    mapfile -t repos < <(gh repo list "$OWNER" --limit 500 --no-archived --source \
        --json name --jq '.[].name' | sort)
fi

# Open issues of one repo that are not in the project: their count.
# ERR when the query fails, so a failure never reads as 0.
outside_project() {
    local urls
    urls=$(conv_fetch_outside "$1" "$project_id") || { echo ERR; return; }
    grep -c . <<< "$urls" || true
}

check_repo() {
    local name=$1 full="$OWNER/$1" meta
    meta=$(gh api "repos/$full" --jq '[.visibility, .allow_merge_commit,
        (.security_and_analysis.secret_scanning.status // "n/a"),
        (.security_and_analysis.secret_scanning_push_protection.status // "n/a"),
        .default_branch, ((.description // "") | gsub("[\t\n]"; " "))] | @tsv' 2>/dev/null) || {
        printf '%s\tnot found\n' "$name"
        return 1
    }
    local vis mc ss pp branch desc
    IFS=$'\t' read -r vis mc ss pp branch desc <<< "$meta"

    # Every path on the default branch, in one call; empty for an empty repo.
    local paths truncated
    paths=$(gh api "repos/$full/git/trees/$branch?recursive=1" \
        --jq '.truncated, (.tree[] | select(.type == "blob" or .type == "tree") | .path)' 2>/dev/null) || paths=
    truncated=$(head -1 <<< "$paths")
    paths=$(tail -n +2 <<< "$paths")

    local workflows="" wf
    while IFS= read -r wf; do
        [ -n "$wf" ] && workflows+=$(raw "$full" "$wf" || true)$'\n'
    done < <(grep -E '^\.github/workflows/[^/]+\.ya?ml$' <<< "$paths" || true)
    local makefile pkg dependabot
    makefile=$(raw "$full" Makefile || true)
    pkg=$(raw "$full" package.json || true)
    dependabot=$(raw "$full" .github/dependabot.yml || raw "$full" .github/dependabot.yaml || true)

    local lint labeler pin copies p
    if [ "$full" = "$SHARED" ]; then
        # The shared repo runs its own workflows from the same commit (uses: ./).
        lint=$(conv_calls_verdict lint self <<< "$workflows")
        labeler=$(conv_calls_verdict labeler self <<< "$workflows")
        pin=n/a copies=n/a
    else
        lint=$(conv_calls_verdict lint <<< "$workflows")
        labeler=$(conv_calls_verdict labeler <<< "$workflows")
        pin=$(conv_pin_verdict "$latest" <<< "$workflows")
        copies=$(for p in "${CONV_COPY_PATHS[@]}"; do
            if [ "$truncated" = false ]; then
                grep -qxF "$p" <<< "$paths" && echo "$p"
            else
                exists "$full" "$p" && echo "$p"
            fi
        done | conv_copies_verdict)
    fi

    local merge
    if [ "$mc" = true ]; then merge=ok; else merge=OFF; fi

    local self=""
    [ "$full" = "$SHARED" ] && self=self
    local ci ui descv deps alerts
    ci=$(conv_ci_verdict "$workflows" "$makefile" $self)
    ui=$(conv_ui_verdict "$pkg" "$makefile")
    descv=$(conv_desc_verdict "$desc")
    case $(status "repos/$full/vulnerability-alerts") in
        204) alerts=on ;;
        *) alerts=off ;;
    esac
    deps=$(conv_deps_verdict "$dependabot" "$alerts")

    local rules secrets vulnrep scan
    if [ "$vis" = public ]; then
        # The lint check is named after the job that calls lint-review, as
        # adopt names it; with no caller, the conventional name.
        local -a lint_checks=() lj=()
        local j
        mapfile -t lj < <(conv_caller_jobs lint $self <<< "$workflows")
        for j in "${lj[@]}"; do lint_checks+=("$j / $CONV_JOB_LINT"); done
        [ "${#lint_checks[@]}" -gt 0 ] || lint_checks=("$CONV_CHECK_LINT")
        rules=$( { gh api "repos/$full/rules/branches/$branch" 2>/dev/null || echo '[]'; } |
            conv_rules_verdict "${lint_checks[@]}")
        if [ "$ss" = enabled ] && [ "$pp" = enabled ]; then secrets=ok; else secrets=OFF; fi
        vulnrep=$(conv_vulnrep_verdict "$vis" \
            "$(gh api "repos/$full/private-vulnerability-reporting" --jq .enabled 2>/dev/null || echo false)")
        scan=$(conv_scan_verdict "$vis" \
            "$(gh api "repos/$full/code-scanning/default-setup" --jq .state 2>/dev/null || echo unknown)" \
            "$workflows" $self)
    else
        rules=n/a secrets=n/a vulnrep=n/a scan=n/a
    fi

    local outside
    outside=$(outside_project "$name")

    printf '%s\t' "$name" "$vis" "$lint" "$labeler" "$pin" "$copies" "$merge" "$rules" \
        "$secrets" "$vulnrep" "$ci" "$ui" "$descv" "$deps" "$scan"
    printf '%s\n' "$outside"
    case "$lint$labeler$pin$copies$merge$rules$secrets$vulnrep$ci$ui$descv$deps$scan" in
        *MISSING* | *OLD* | *HAS* | *OFF* | *EMPTY* | *NO-E2E*) return 1 ;;
    esac
    [ "$outside" = 0 ]
}

echo "Shared workflows: $SHARED, newest release $latest"
rows=$(mktemp)
trap 'rm -f "$rows"' EXIT
printf '%s\t' repo visibility lint labeler pin copies merge rules secrets vulnrep ci ui desc deps scan > "$rows"
printf 'project\n' >> "$rows"
failed=0
for r in "${repos[@]}"; do
    check_repo "$r" >> "$rows" || failed=$((failed + 1))
done
column -t -s $'\t' "$rows"
echo
if [ "$failed" -eq 0 ]; then
    echo "All ${#repos[@]} repos conform."
    exit 0
fi
echo "$failed of ${#repos[@]} repos have something to fix."
exit 1
