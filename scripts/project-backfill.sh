#!/usr/bin/env bash
# project-backfill: add every open issue that is missing from the "Work"
# project (the gap the audit's project column counts). The project is found
# by its exact title at run time, never by number, and the script stops
# unless exactly one open project has that title.
#
#   bash scripts/project-backfill.sh [--dry-run] [REPO..]  # default: active repos
#
# --dry-run lists what it would add and changes nothing. Re-runnable: an
# issue already in the project is left alone. Exits 1 when an add failed.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib/conventions.sh
. "$here/lib/conventions.sh"

dry=false repos=()
for a in "$@"; do
    case $a in
        --dry-run) dry=true ;;
        -*) echo "usage: project-backfill.sh [--dry-run] [REPO..]" >&2; exit 2 ;;
        *) repos+=("$a") ;;
    esac
done
if [ "${#repos[@]}" -eq 0 ]; then
    mapfile -t repos < <(gh repo list "$CONV_OWNER" --limit 500 --no-archived --source \
        --json name --jq '.[].name' | sort)
fi

project=$(conv_fetch_project) || {
    echo "project-backfill: cannot resolve the \"$CONV_PROJECT_TITLE\" project" >&2
    exit 2
}
project_id=${project%% *} number=${project##* }

status=0 added=0
for r in "${repos[@]}"; do
    urls=$(conv_fetch_outside "$r" "$project_id") || {
        echo "$r: cannot list open issues" >&2
        status=1
        continue
    }
    while IFS= read -r url; do
        [ -n "$url" ] || continue
        if $dry; then
            echo "would add $url"
        elif gh project item-add "$number" --owner @me --url "$url" >/dev/null; then
            echo "added $url"
            added=$((added + 1))
        else
            echo "failed $url" >&2
            status=1
        fi
    done <<< "$urls"
done
$dry || echo "$added added to \"$CONV_PROJECT_TITLE\"."
exit "$status"
