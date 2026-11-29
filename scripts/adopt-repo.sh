#!/usr/bin/env bash
# adopt-repo: the fixer for audit-repos.sh. The audit finds a gap; this
# fills it, with the same rules (lib/conventions.sh).
#
#   bash scripts/adopt-repo.sh [--dry-run] REPO [REPO..]
#
# For each repo it:
#   - adds the files the conventions want and the repo lacks (workflow
#     callers pinned to the newest release, dependabot.yml, Makefile with the
#     make contract, .editorconfig, ADR template) as ONE pull request, made
#     with gh as you: an issue, a branch, one commit per file group, a PR.
#     It never merges, and never overwrites: an existing file that differs
#     from the convention is left alone and reported as a conflict;
#   - turns on the settings the conventions want through gh api, reporting
#     (never working around) any it cannot apply;
#   - reports what only you can do, such as writing the repo's description.
# Re-runnable: what is already in place is left as it is, so a second run
# opens nothing. --dry-run prints the plan and changes nothing.
# Exits 1 when a repo could not be processed or a change failed.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib/conventions.sh
. "$here/lib/conventions.sh"

SHARED=$CONV_SHARED
ISSUE_TITLE="chore(conventions): adopt the shared workflows and defaults"
BRANCH_SUFFIX=adopt-conventions
NODE_VERSION=24
PYTHON_VERSION=3.13

usage() { echo "usage: adopt-repo.sh [--dry-run] REPO [REPO..]" >&2; exit 2; }

dry=false repos=()
for a in "$@"; do
    case $a in
        --dry-run) dry=true ;;
        -h | --help) usage ;;
        -*) echo "adopt-repo: unknown option $a" >&2; usage ;;
        *) repos+=("$a") ;;
    esac
done
[ "${#repos[@]}" -gt 0 ] || usage

latest=$(gh api "repos/$SHARED/tags" --paginate --jq '.[].name' | conv_latest_tag) || {
    echo "adopt-repo: no vX.Y.Z tag on $SHARED" >&2
    exit 2
}

# Which reusable workflows the newest release actually ships: a caller of
# one it lacks would fail on every run, so adopt skips it and says why.
declare -A shipped=()
for key in "${CONV_WF_KEYS[@]}"; do
    if gh api "repos/$SHARED/contents/.github/workflows/${CONV_WF_REUSABLE[$key]}?ref=$latest" --silent 2>/dev/null; then
        shipped[$key]=yes
    fi
done

# ruff's newest release, from its GitHub releases through your gh login: a
# small answer, where PyPI's JSON for ruff is several MB and timed out in use.
# Refuses to guess: no version, no pin.
ruff_latest() {
    local v
    v=$(gh api repos/astral-sh/ruff/releases/latest --jq .tag_name 2>/dev/null) || return 1
    [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    printf '%s\n' "$v"
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

say() { printf '  %-10s %s\n' "$1" "$2"; }

# adopt_repo NAME. Returns 1 when something failed.
adopt_repo() {
    local name=$1 full="$CONV_OWNER/$1" meta
    meta=$(gh api "repos/$full" --jq '[.visibility, .default_branch, .allow_merge_commit,
        (.security_and_analysis.secret_scanning.status // "n/a"),
        (.security_and_analysis.secret_scanning_push_protection.status // "n/a"),
        .archived, ((.description // "") | gsub("[\t\n]"; " "))] | @tsv' 2>/dev/null) || {
        echo "== $name: not found"
        return 1
    }
    local vis branch mc ss pp archived desc
    IFS=$'\t' read -r vis branch mc ss pp archived desc <<< "$meta"
    echo "== $name ($vis, default branch $branch)"
    if [ "$archived" = true ]; then say skip "archived"; return 0; fi

    local dir="$work/$name" gen="$work/$name.gen" failed=0
    mkdir -p "$gen" || { say failed "mkdir $gen"; return 1; }
    gh repo clone "$full" "$dir" -- --quiet 2>/dev/null || { say error "clone failed"; return 1; }
    if ! git -C "$dir" rev-parse --verify --quiet HEAD >/dev/null; then
        say skip "empty repo: nothing to build on"
        return 0
    fi

    local files workflows="" pkg="" wf
    files=$(git -C "$dir" ls-files)
    for wf in "$dir"/.github/workflows/*.yml "$dir"/.github/workflows/*.yaml; do
        [ -f "$wf" ] && workflows+=$(cat "$wf")$'\n'
    done
    [ -f "$dir/package.json" ] && pkg=$(cat "$dir/package.json")
    # The shared repo calls its own workflows from the same commit (uses: ./).
    local self=""
    [ "$full" = "$SHARED" ] && self=self
    local facts
    mapfile -t facts < <(conv_detect "$pkg" <<< "$files")
    fact() { [[ " ${facts[*]} " == *" $1 "* ]]; }

    local ruff=""
    if fact python; then
        ruff=$(ruff_latest) || { say error "cannot resolve ruff's newest release; not guessing one"; return 1; }
    fi

    # --- files: groups in commit order, each a list of paths under $gen.
    local -a add_wf=() add_dependabot=() add_make=() add_editor=() add_adr=()
    local -a conflicts=()

    # plan_file GROUP PATH OKFN: PATH's content is already in $gen/PATH.
    # Missing → add; identical or passing OKFN → nothing; else conflict.
    plan_file() {
        local group=$1 path=$2 okfn=${3:-}
        local -n into=$group
        if [ ! -e "$dir/$path" ]; then
            into+=("$path")
        elif cmp -s "$dir/$path" "$gen/$path"; then
            :
        elif [ -n "$okfn" ] && "$okfn" < "$dir/$path"; then
            :
        else
            conflicts+=("$path")
        fi
    }
    put() { mkdir -p "$(dirname "$gen/$1")" && cat > "$gen/$1"; }
    # set -e does not reach into this function (it runs under ||), so every
    # step that can fail says so itself.
    gen_failed() { say failed "generate $1"; return 1; }

    local key path with
    for key in "${CONV_WF_KEYS[@]}"; do
        [ "$key" = scorecard ] && [ "$vis" != public ] && continue
        path=${CONV_WF_CALLER[$key]}
        if conv_calls "$key" $self <<< "$workflows"; then continue; fi
        if [ -z "${shipped[$key]:-}" ]; then
            say unavailable "$path: ${CONV_WF_REUSABLE[$key]} is not in $SHARED $latest yet"
            continue
        fi
        with=()
        case $key in
            lint) fact python && with+=("ruff-version=\"$ruff\"") ;;
            ci)
                fact node && with+=("node-version=\"$NODE_VERSION\"")
                fact python && with+=("python-version=\"$PYTHON_VERSION\"")
                fact playwright && with+=("playwright-report=true")
                ;;
        esac
        conv_gen_workflow "$key" "$latest" "$branch" "${with[@]}" | put "$path" || { gen_failed "$path"; return 1; }
        plan_file add_wf "$path"
    done

    local dep=.github/dependabot.yml
    [ -e "$dir/.github/dependabot.yaml" ] && dep=.github/dependabot.yaml
    conv_gen_dependabot "${facts[@]}" | put "$dep" || { gen_failed "$dep"; return 1; }
    plan_file add_dependabot "$dep" conv_dependabot_ok

    conv_gen_makefile "$ruff" "${facts[@]}" | put Makefile || { gen_failed Makefile; return 1; }
    if [ -e "$dir/Makefile" ] && [ -n "$(conv_make_missing < "$dir/Makefile")" ]; then
        conflicts+=("Makefile (lacks: $(conv_make_missing < "$dir/Makefile" | paste -sd, -))")
    elif [ ! -e "$dir/Makefile" ]; then
        add_make+=(Makefile)
    fi

    conv_gen_editorconfig | put .editorconfig || { gen_failed .editorconfig; return 1; }
    plan_file add_editor .editorconfig conv_editorconfig_ok
    conv_gen_adr_template | put docs/adr/0000-template.md || { gen_failed docs/adr/0000-template.md; return 1; }
    plan_file add_adr docs/adr/0000-template.md conv_adr_template_ok

    local -a adding=("${add_wf[@]}" "${add_dependabot[@]}" "${add_make[@]}" "${add_editor[@]}" "${add_adr[@]}")
    for path in "${adding[@]}"; do say add "$path"; done
    for path in "${conflicts[@]}"; do say conflict "$path: left as it is"; done

    # --- settings: each a label and the gh api arguments that apply it.
    local -a set_label=() set_args=() set_body=()
    plan_set() { set_label+=("$1"); set_body+=("$2"); shift 2; set_args+=("$*"); }

    [ "$mc" = true ] || plan_set "allow merge commits" "" -X PATCH "repos/$full" -F allow_merge_commit=true
    local code
    code=$({ gh api -i "repos/$full/vulnerability-alerts" 2>/dev/null || true; } | awk 'NR == 1 { print $2 }')
    [ "$code" = 204 ] || plan_set "Dependabot alerts" "" -X PUT "repos/$full/vulnerability-alerts"
    [ "$(gh api "repos/$full/automated-security-fixes" --jq .enabled 2>/dev/null || echo false)" = true ] ||
        plan_set "Dependabot security updates" "" -X PUT "repos/$full/automated-security-fixes"

    if [ "$vis" = public ]; then
        if [ "$ss" != enabled ] || [ "$pp" != enabled ]; then
            plan_set "secret scanning and push protection" \
                '{"security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}}' \
                -X PATCH "repos/$full" --input -
        fi
        [ "$(gh api "repos/$full/private-vulnerability-reporting" --jq .enabled 2>/dev/null || echo false)" = true ] ||
            plan_set "private vulnerability reporting" "" -X PUT "repos/$full/private-vulnerability-reporting"
        if conv_has_codeql_workflow <<< "$workflows"; then
            say codeql "CodeQL workflow present; default setup left as it is"
        elif [ "$(gh api "repos/$full/code-scanning/default-setup" --jq .state 2>/dev/null || echo unknown)" != configured ]; then
            plan_set "CodeQL default setup" "" -X PATCH "repos/$full/code-scanning/default-setup" \
                -f state=configured -f query_suite=default
        fi

        # Required checks come from the default branch as it is now, never
        # from what the adopt PR adds: a check nothing reports blocks every
        # merge, the adopt PR included.
        local -a checks=() lint_jobs=() ci_jobs=()
        local j name mk_ready=false conclusion
        mapfile -t lint_jobs < <(conv_caller_jobs lint $self <<< "$workflows")
        mapfile -t ci_jobs < <(conv_caller_jobs ci $self <<< "$workflows")
        for j in "${lint_jobs[@]}"; do checks+=("$j / $CONV_JOB_LINT"); done
        [ "${#lint_jobs[@]}" -gt 0 ] ||
            say waiting "$CONV_CHECK_LINT not required yet: no caller on $branch; re-run adopt once one is merged"
        [ ! -f "$dir/Makefile" ] || ! conv_make_ready < "$dir/Makefile" || mk_ready=true
        [ "${#ci_jobs[@]}" -gt 0 ] ||
            say waiting "$CONV_CHECK_CI not required yet: no caller on $branch; re-run adopt once one is merged"
        for j in "${ci_jobs[@]}"; do
            name="$j / $CONV_JOB_CI"
            if ! $mk_ready; then
                say waiting "$name not required yet: the Makefile on $branch is missing a target or says configure me"
                continue
            fi
            conclusion=$(gh api -X GET "repos/$full/commits/$branch/check-runs" -f check_name="$name" \
                --jq '.check_runs[0].conclusion // ""' 2>/dev/null) || conclusion=
            if [ "$conclusion" = success ]; then
                checks+=("$name")
            else
                say waiting "$name not required yet: needs a green run on $branch; re-run adopt after one"
            fi
        done

        local nrulesets
        nrulesets=$(gh api "repos/$full/rulesets" --jq '[.[] | select(.target == "branch")] | length' 2>/dev/null || echo error)
        if [ "$nrulesets" = 0 ]; then
            plan_set "ruleset \"protect main\" requiring ${checks[*]:-no checks yet}" \
                "$(conv_ruleset_json "${checks[@]}")" -X POST "repos/$full/rulesets" --input -
        elif [ "$nrulesets" = error ]; then
            say error "cannot list rulesets"; failed=1
        else
            local lacks rules pm_id body
            local -a absent=()
            rules=$(gh api "repos/$full/rules/branches/$branch" 2>/dev/null || echo '[]')
            pm_id=$(gh api "repos/$full/rulesets" --jq '[.[] | select(.name == "protect main" and .target == "branch")][0].id // empty' 2>/dev/null) || pm_id=
            if [ -n "$pm_id" ]; then
                # Our own ruleset: add the wanted checks to it, never remove or loosen a rule.
                mapfile -t absent < <(conv_missing_checks "${checks[@]}" <<< "$rules")
                if [ "${#absent[@]}" -gt 0 ]; then
                    if body=$(gh api "repos/$full/rulesets/$pm_id" | conv_ruleset_with_checks "${absent[@]}"); then
                        plan_set "ruleset \"protect main\": also require ${absent[*]}" "$body" -X PUT "repos/$full/rulesets/$pm_id" --input -
                    else
                        say error "cannot read ruleset $pm_id"; failed=1
                    fi
                fi
                lacks=$(conv_rules_verdict <<< "$rules")
            else
                # Never replace a ruleset someone made: say what it lacks.
                lacks=$(conv_rules_verdict "${checks[@]}" <<< "$rules")
            fi
            [ "$lacks" = ok ] || say needs-you "existing ruleset lacks $lacks; edit it by hand"
        fi
    else
        say n/a "ruleset, secret scanning, CodeQL: not available on a private repo on GitHub Free"
    fi

    for path in "${set_label[@]}"; do say set "$path"; done
    [ "$(conv_desc_verdict "$desc")" = ok ] ||
        say needs-you "description is empty: write the repo's purpose statement (gh repo edit $full -d ...)"

    # An adopt PR still open: don't open a second one.
    local pending=""
    if [ "${#adding[@]}" -gt 0 ]; then
        # An adopt branch may carry a -2, -3 suffix (see open_pr).
        pending=$(gh pr list -R "$full" --state open --json number,headRefName \
            --jq ".[] | select(.headRefName | test(\"-$BRANCH_SUFFIX(-[0-9]+)?\$\")) | \"PR #\\(.number)\"" | head -1)
        [ -z "$pending" ] || say pending "$pending is still open: merge or close it, then re-run"
    fi

    if $dry; then
        [ "${#adding[@]}" -gt 0 ] || [ "${#set_label[@]}" -gt 0 ] || say "no-op" "nothing to change"
        return "$failed"
    fi

    if [ "${#adding[@]}" -gt 0 ] && [ -z "$pending" ]; then
        open_pr || failed=1
    fi

    local i err
    for i in "${!set_label[@]}"; do
        # shellcheck disable=SC2086 # the arguments are split on purpose
        if err=$(printf '%s' "${set_body[$i]}" | gh api ${set_args[$i]} --silent 2>&1); then
            say applied "${set_label[$i]}"
        else
            say failed "${set_label[$i]}: $(head -1 <<< "$err")"
            failed=1
        fi
    done
    [ "${#adding[@]}" -gt 0 ] || [ "${#set_label[@]}" -gt 0 ] || say "no-op" "nothing to change"
    return "$failed"
}

# One issue, one branch, one commit per file group, one PR. Uses adopt_repo's
# locals (bash scoping is dynamic): full, dir, gen, branch, add_*, conflicts.
open_pr() {
    local body="$work/body.md" url n path
    {
        echo "This repo lacks files the shared conventions in $SHARED call for, as \`scripts/audit-repos.sh\` there reports."
        echo
        echo "Files this adds:"
        for path in "${adding[@]}"; do echo "- \`$path\`"; done
        if [ "${#conflicts[@]}" -gt 0 ]; then
            echo
            echo "Left as they are (they differ from the convention; reconcile by hand):"
            for path in "${conflicts[@]}"; do echo "- \`$path\`"; done
        fi
        echo
        echo "Repo settings the conventions call for (merge commits, Dependabot, and on public repos the ruleset and security features) are applied separately through the API and not listed here."
    } > "$body"
    # A re-run after a closed, unmerged PR picks the same open issue up again.
    local listed
    listed=$(gh issue list -R "$full" --state open --search "in:title \"$ISSUE_TITLE\"" --json number,title,url) ||
        { say failed "issue list"; return 1; }
    url=$(jq -r --arg t "$ISSUE_TITLE" '[.[] | select(.title == $t)][0].url // empty' <<< "$listed") ||
        { say failed "issue list: unreadable answer"; return 1; }
    if [ -n "$url" ]; then
        say issue "$url (open already, reused)"
    else
        url=$(gh issue create -R "$full" --title "$ISSUE_TITLE" --body-file "$body") || { say failed "issue create"; return 1; }
        say issue "$url"
    fi
    n=${url##*/}
    [[ $n =~ ^[0-9]+$ ]] || { say failed "issue number from '$url'"; return 1; }

    # The first branch name the remote doesn't have yet: GitHub keeps a
    # merged PR's branch, so a later adopt PR must not reuse it.
    local head="$n-$BRANCH_SUFFIX" i=2
    while git -C "$dir" ls-remote --exit-code --heads origin "refs/heads/$head" >/dev/null 2>&1; do
        head="$n-$BRANCH_SUFFIX-$i"
        i=$((i + 1))
    done
    git -C "$dir" switch --quiet -c "$head" || { say failed "git switch -c $head"; return 1; }
    local -a groups=()
    [ "${#add_wf[@]}" -gt 0 ] && groups+=(add_wf)
    [ "${#add_dependabot[@]}" -gt 0 ] && groups+=(add_dependabot)
    [ "${#add_make[@]}" -gt 0 ] && groups+=(add_make)
    [ "${#add_editor[@]}" -gt 0 ] && groups+=(add_editor)
    [ "${#add_adr[@]}" -gt 0 ] && groups+=(add_adr)
    local g last=${groups[-1]} subject why trailer
    for g in "${groups[@]}"; do
        local -n list=$g
        case $g in
            add_wf) subject="ci: call the shared workflows at $latest"
                why="Their logic lives in $SHARED, so a fix there reaches this repo by moving one pin." ;;
            add_dependabot) subject="ci: keep actions and dependencies current with Dependabot"
                why="Dependabot opens a pull request when an action or dependency this repo uses has a newer release." ;;
            add_make) subject="build: add the make contract targets"
                why="CI runs make ci through the shared make-ci.yml, so every repo exposes the same help, lint, test, e2e and ci targets." ;;
            add_editor) subject="chore: add the shared .editorconfig"
                why="Editors then agree on UTF-8, LF line endings, a final newline and tabs in the Makefile." ;;
            add_adr) subject="docs: add the ADR template"
                why="Decisions that span the repo get a numbered record with the same sections in every repo." ;;
        esac
        trailer="Refs #$n"
        [ "$g" = "$last" ] && trailer="Closes #$n"
        for path in "${list[@]}"; do
            mkdir -p "$(dirname "$dir/$path")" || { say failed "mkdir for $path"; return 1; }
            cp "$gen/$path" "$dir/$path" || { say failed "copy $path"; return 1; }
            git -C "$dir" add -- "$path" || { say failed "git add $path"; return 1; }
        done
        unset -n list
        git -C "$dir" commit --quiet -m "$subject" -m "$why" -m "$trailer" || { say failed "commit: $subject"; return 1; }
    done
    git -C "$dir" push --quiet -u origin "$head" 2>/dev/null || { say failed "push $head"; return 1; }

    {
        echo "Adds the shared conventions' files this repo lacks, one commit per group."
        echo
        for path in "${adding[@]}"; do echo "- \`$path\`"; done
        echo
        echo "Closes #$n"
    } > "$body"
    url=$(gh pr create -R "$full" --base "$branch" --head "$head" --title "$ISSUE_TITLE" --body-file "$body") ||
        { say failed "pr create"; return 1; }
    say pr "$url"
}

status=0
if $dry; then
    echo "Dry run: nothing will change. Shared workflows: $SHARED $latest"
else
    echo "Shared workflows: $SHARED $latest"
fi
for r in "${repos[@]}"; do
    adopt_repo "$r" || status=1
done
exit "$status"
