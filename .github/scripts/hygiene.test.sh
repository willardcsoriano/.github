#!/usr/bin/env bash
# Tests for hygiene.sh: each case builds a throwaway git repo, runs the check
# in it, and compares the exit code and a line of its output. No network.
#   bash .github/scripts/hygiene.test.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
# Hermetic: the caller's global git config (hooks, ignores) must not leak in.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
trap 'rm -rf "$work"' EXIT
fails=0
n=0

# Builds a fresh repo, runs the given setup commands in it, then hygiene.sh.
# Usage: case_ NAME WANT_EXIT WANT_SUBSTRING SETUP...
case_() {
    local name=$1 want_rc=$2 want_out=$3 dir got_rc out
    shift 3
    n=$((n + 1))
    dir="$work/$n"
    mkdir -p "$dir"
    (cd "$dir" && git init -q && git config user.email t@t && git config user.name t && eval "$*")
    set +e
    out=$(cd "$dir" && MAX_FILE_BYTES=${MAX:-1048576} bash "$here/hygiene.sh" 2>&1)
    got_rc=$?
    set -e
    if [ "$got_rc" -eq "$want_rc" ] && grep -qF -- "$want_out" <<< "$out"; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        echo "      want: exit $want_rc, output containing '$want_out'"
        echo "      got:  exit $got_rc:"
        printf '        %s\n' "${out//$'\n'/$'\n'        }"
        fails=$((fails + 1))
    fi
}

case_ 'clean repo passes' 0 'no conflict markers' \
    'echo hi > a.txt; git add a.txt'
case_ 'empty repo passes' 0 'no conflict markers' \
    ':'
case_ 'conflict markers fail, with file and line' 1 'c.txt:2: leftover conflict marker' \
    'printf "x\n<<<<<<< HEAD\ny\n=======\nz\n>>>>>>> b\n" > c.txt; git add c.txt'
case_ 'uncommitted marker in a tracked file is caught' 1 'c.txt:1: leftover conflict marker' \
    'echo ok > c.txt; git add c.txt; git commit -qm c; printf ">>>>>>> b\n" > c.txt'
case_ 'untracked files are not checked for markers' 0 'no conflict markers' \
    'echo ok > a.txt; git add a.txt; printf "<<<<<<< HEAD\n" > untracked.txt'
case_ 'trailing whitespace alone is not a finding' 0 'no conflict markers' \
    'printf "a  \n\tb \n" > w.txt; git add w.txt'
case_ 'a whitespace= attribute is not a marker finding' 0 'no conflict markers' \
    'printf "a  \n" > f.txt; echo "* whitespace=trailing-space" > .gitattributes; git add .'
case_ 'markers still found under a whitespace= attribute' 1 'c.txt:1: leftover conflict marker' \
    'printf "a  \n" > f.txt; printf "<<<<<<< HEAD\n" > c.txt; echo "* whitespace=trailing-space" > .gitattributes; git add .'
case_ 'conflict-marker-size attribute opts a file out' 0 'no conflict markers' \
    'printf "Title\n=======\n" > s.md; echo "s.md conflict-marker-size=32" > .gitattributes; git add .'
case_ 'the opt-out covers only the named file' 1 'real.txt:1: leftover conflict marker' \
    'printf "Title\n=======\n" > s.md; printf "<<<<<<< HEAD\n" > real.txt; echo "s.md conflict-marker-size=32" > .gitattributes; git add .'
MAX=64 case_ 'file names with spaces and newlines' 1 'over 64 bytes' \
    'head -c 65 /dev/zero > "sp ace
nl.bin"; git add .'
MAX=64 case_ 'oversized file fails' 1 'big.bin' \
    'head -c 65 /dev/zero > big.bin; git add big.bin'
MAX=64 case_ 'untracked oversized file is caught' 1 'new.bin' \
    'head -c 65 /dev/zero > new.bin'
MAX=64 case_ 'ignored oversized file is skipped' 0 'no file over 64 bytes' \
    'head -c 65 /dev/zero > new.bin; echo new.bin > .git/info/exclude'
MAX=64 case_ 'file exactly at the limit passes' 0 'no file over 64 bytes' \
    'head -c 64 /dev/zero > at-limit.bin; git add at-limit.bin'
MAX=64 case_ 'large-file-ok attribute opts a file out' 0 'no file over 64 bytes' \
    'head -c 65 /dev/zero > big.bin; echo "big.bin large-file-ok" > .gitattributes; git add .'
MAX=64 case_ 'lfs-filtered file is skipped' 0 'no file over 64 bytes' \
    'head -c 65 /dev/zero > big.bin; echo "big.bin filter=lfs" > .gitattributes; git add .'
MAX=64 case_ 'symlink to a large file is not measured' 0 'no file over 64 bytes' \
    'head -c 200 /dev/zero > ../outside.bin; ln -s ../outside.bin link; git add link'
MAX=64 case_ 'tracked file deleted from the tree is skipped' 0 'no file over 64 bytes' \
    'head -c 65 /dev/zero > big.bin; git add big.bin; git commit -qm b; rm big.bin'
MAX=abc case_ 'bad limit is a usage error' 2 'must be a positive integer' \
    ':'
MAX=0 case_ 'zero limit is a usage error' 2 'must be a positive integer' \
    ':'

# Outside any repo: an environment error, not a pass.
set +e
out=$(cd "$work" && GIT_CEILING_DIRECTORIES=$work bash "$here/hygiene.sh" 2>&1)
rc=$?
set -e
n=$((n + 1))
if [ "$rc" -eq 2 ] && grep -qF 'not inside a git work tree' <<< "$out"; then
    echo "ok    outside a repo is an error"
else
    echo "FAIL  outside a repo is an error (exit $rc: $out)"
    fails=$((fails + 1))
fi

if (( fails )); then echo "$fails of $n failed"; exit 1; fi
echo "all $n passed"
