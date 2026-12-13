#!/usr/bin/env bash
# Tests for install-tools.sh's refusals and skips.  No network: curl is a
# stub that logs each call and serves a file that matches no pinned digest,
# so these cover every path except a real download, which is exercised by
# running the workflows on a bare runner.
#   bash .github/scripts/install-tools.test.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script="$here/install-tools.sh"
fails=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# A PATH holding only what the script may use, so tools installed on this
# machine (gh and the others) never count as present.
sys="$tmp/sys"
mkdir -p "$sys"
for t in bash tar gzip sha256sum mkdir cat; do ln -s "$(command -v "$t")" "$sys/$t"; done

# Each case gets fresh runner directories and a stub curl.
setup() {
  case_dir=$(mktemp -d "$tmp/case.XXXX")
  mkdir -p "$case_dir/stub" "$case_dir/runner"
  export RUNNER_TEMP="$case_dir/runner" GITHUB_PATH="$case_dir/github_path"
  export RUNNER_OS=Linux RUNNER_ARCH=X64 CURL_LOG="$case_dir/curl.log"
  : > "$GITHUB_PATH"; : > "$CURL_LOG"
  cat > "$case_dir/stub/curl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$CURL_LOG"
[ -n "${CURL_FAIL:-}" ] && exit 22
while [ $# -gt 0 ]; do [ "$1" = -o ] && { echo tampered > "$2"; shift; }; shift; done
EOF
  chmod +x "$case_dir/stub/curl"
}
present() { printf '#!/bin/sh\n' > "$case_dir/stub/$1"; chmod +x "$case_dir/stub/$1"; }
run() { rc=0; out=$(PATH="$case_dir/stub:$sys" bash "$script" "$@" 2>&1) || rc=$?; }

verdict() {  # name; the case's assertions have just run with this status
  if [ "$1" -eq 0 ]; then echo "ok    $2"; else
    echo "FAIL  $2"; echo "      rc=$rc out: $out"; fails=$((fails + 1)); fi
}
no_download() { [ ! -s "$CURL_LOG" ]; }
no_path() { [ ! -s "$GITHUB_PATH" ]; }
no_bin() { [ ! -e "$RUNNER_TEMP/bin/gh" ] && [ ! -e "$RUNNER_TEMP/bin/shellcheck" ] && [ ! -e "$RUNNER_TEMP/bin/uv" ]; }
says() { [[ $out == *"$1"* ]]; }

setup; run
{ [ $rc -eq 2 ] && no_download; }; verdict $? "no tool named is a usage error"

setup; run gh nosuchtool
{ [ $rc -eq 2 ] && says "does not know 'nosuchtool'" && no_download; }
verdict $? "an unknown tool is refused before any download"

setup; present gh; present shellcheck; present uvx; run gh shellcheck uv
{ [ $rc -eq 0 ] && no_download && no_path && [ ! -e "$RUNNER_TEMP/bin" ]; }
verdict $? "tools already present install nothing and leave PATH alone"

setup; RUNNER_OS=macOS run gh
{ [ $rc -eq 1 ] && says "not macOS X64" && no_download && no_path; }
verdict $? "a missing tool on macOS X64 fails without downloading"

setup; RUNNER_ARCH=ARM64 run shellcheck
{ [ $rc -eq 1 ] && says "not Linux ARM64" && no_download; }
verdict $? "a missing tool on Linux ARM64 fails without downloading"

setup; present gh; RUNNER_ARCH=ARM64 run gh
{ [ $rc -eq 0 ] && no_download; }; verdict $? "a present tool needs no platform check"

for tool in gh shellcheck uv; do
  setup; run "$tool"
  { [ $rc -eq 1 ] && says "does not match its pinned digest" && no_bin && no_path; }
  verdict $? "a $tool download that misses its pinned digest is refused"
done

setup; CURL_FAIL=1 run gh
{ [ $rc -ne 0 ] && no_bin && no_path; }; verdict $? "a failed download fails the step and installs nothing"

setup; present uv; run uv
{ [ $rc -eq 1 ] && grep -q astral-sh/uv "$CURL_LOG"; }
verdict $? "uv without uvx counts as missing"

setup; present gh; run gh uv
{ [ $rc -eq 1 ] && [ "$(grep -c . "$CURL_LOG")" -eq 1 ] && grep -q astral-sh/uv "$CURL_LOG"; }
verdict $? "only the missing tool is fetched"

if (( fails )); then echo "$fails failed"; exit 1; fi
echo "all passed"
