#!/usr/bin/env bash
# hygiene.sh -- repo-wide checks no language linter makes.
#
#   1. Leftover merge-conflict markers, found by git's own detector
#      (`git diff --check`) with its whitespace rules switched off, so only the
#      markers count. A file that must contain a marker-like line (a setext
#      heading of exactly seven '=') opts out with git's own attribute, e.g.
#      `README.md conflict-marker-size=32` in .gitattributes.
#   2. Files larger than MAX_FILE_BYTES (default 1 MiB): tracked ones, plus
#      untracked ones that aren't ignored, since those are about to be added. Git LFS files
#      are pointers and never count. A file that must be large opts out with
#      the `large-file-ok` attribute in .gitattributes.
#
# Checks files as they stand in the working tree, so it catches a problem
# before it is committed. Run from anywhere inside the repo:
#
#   bash hygiene.sh
#
# Run by the shared make-ci.yml before `make`, so every repo gets it in CI
# without keeping a copy; this repo's `make lint` runs it too.
# Exit: 0 clean, 1 findings, 2 usage or environment error.
set -euo pipefail

max=${MAX_FILE_BYTES:-1048576}
if ! [[ "$max" =~ ^[1-9][0-9]*$ ]]; then
    echo "hygiene: MAX_FILE_BYTES must be a positive integer, got '$max'" >&2
    exit 2
fi
top=$(git rev-parse --show-toplevel 2>/dev/null) || {
    echo "hygiene: not inside a git work tree" >&2
    exit 2
}
cd "$top"
fails=0

# 1. Conflict markers: diff the working tree against the empty tree, so every
# tracked line is "added" and gets checked.
empty=$(git hash-object -t tree /dev/null)
ws_off=-trailing-space,-space-before-tab,-indent-with-non-tab,-tab-in-indent,-blank-at-eol,-blank-at-eof,-cr-at-eol
# Exit 2 means "something flagged", which can also be a whitespace rule a
# repo's own `whitespace=` attribute turns on (attributes beat
# core.whitespace), so only lines naming a marker count as findings.
status=0
out=$(git -c core.whitespace="$ws_off" diff --no-color --check "$empty" -- . 2>&1) || status=$?
if [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; then
    echo "hygiene: git diff --check failed:" >&2
    echo "$out" >&2
    exit 2
fi
markers=$(grep ': leftover conflict marker$' <<< "$out" || true)
if [ -n "$markers" ]; then
    echo "Leftover conflict markers:"
    while IFS= read -r line; do printf '  %s\n' "$line"; done <<< "$markers"
    fails=1
fi

# 2. Oversized files. NUL-separated throughout, so any file name is safe.
large=()
while IFS= read -r -d '' path; do
    if [ ! -f "$path" ] || [ -L "$path" ]; then continue; fi  # deleted in the tree, or a symlink
    size=$(wc -c < "$path" | tr -d ' ')  # portable, unlike GNU stat -c
    [ "$size" -gt "$max" ] || continue
    attrs=$(git check-attr filter large-file-ok -- "$path")
    case "$attrs" in
        *"filter: lfs"* | *"large-file-ok: set"*) continue ;;
    esac
    large+=("$size $path")
done < <(git ls-files -z --cached --others --exclude-standard)
if [ "${#large[@]}" -gt 0 ]; then
    echo "Files over $max bytes (mark one 'large-file-ok' in .gitattributes if it must stay):"
    printf '  %s\n' "${large[@]}"
    fails=1
fi

if [ "$fails" -eq 0 ]; then
    echo "hygiene: no conflict markers, no file over $max bytes"
fi
exit "$fails"
