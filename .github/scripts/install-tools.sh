#!/usr/bin/env bash
# Installs the tools a reusable workflow needs when the runner lacks them,
# so a lean self-hosted image works as well as ubuntu-latest.
#
#   bash install-tools.sh gh shellcheck uv
#
# A tool whose command is already on PATH is left alone, so on ubuntu-latest this installs
# nothing. A missing one is downloaded at the version pinned below and
# checked against the GitHub asset digest pinned with it: a digest from the
# same release as the binary would catch corruption but not tampering. Only
# Linux X64 binaries are pinned, so any other runner fails here rather than
# running a binary built for another platform.
#
# Needs curl, tar, gzip and sha256sum. Reads RUNNER_OS, RUNNER_ARCH,
# RUNNER_TEMP and GITHUB_PATH, which the Actions runner sets; GITHUB_PATH
# is written only when something was installed.
set -euo pipefail

# name: the command that shows it is present, asset URL, sha256, members to
# extract, path components to strip
spec() {
  case $1 in
    gh)
      local v=2.107.0
      probe=gh
      url="https://github.com/cli/cli/releases/download/v$v/gh_${v}_linux_amd64.tar.gz"
      sha=3ff57ee1d323cf8ccb836f8fa4e59b9490aec0ebf596478e90f2ddd796bbb270
      members=("gh_${v}_linux_amd64/bin/gh"); strip=2 ;;
    shellcheck)
      local v=0.12.0
      probe=shellcheck
      url="https://github.com/koalaman/shellcheck/releases/download/v$v/shellcheck-v$v.linux.x86_64.tar.gz"
      sha=11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e
      members=("shellcheck-v$v/shellcheck"); strip=1 ;;
    uv)
      local v=0.13.14 d=uv-x86_64-unknown-linux-gnu
      # The workflows run uvx, which a uv install does not always include.
      probe=uvx
      url="https://github.com/astral-sh/uv/releases/download/$v/$d.tar.gz"
      sha=7102a7a85acbd33cd847451ead0b1e955ce28029e17ddb6bcc2bbc35f8fa2595
      members=("$d/uv" "$d/uvx"); strip=1 ;;
    *) return 1 ;;
  esac
}

if (( $# == 0 )); then
  echo "usage: install-tools.sh TOOL..." >&2
  exit 2
fi
for tool in "$@"; do
  if ! spec "$tool"; then
    echo "::error::install-tools.sh does not know '$tool'" >&2
    exit 2
  fi
done

bin="$RUNNER_TEMP/bin"
installed=0
for tool in "$@"; do
  spec "$tool"
  command -v "$probe" >/dev/null && continue
  if [ "${RUNNER_OS:-}" != Linux ] || [ "${RUNNER_ARCH:-}" != X64 ]; then
    echo "::error::$tool is missing, and only a Linux X64 build is pinned, not ${RUNNER_OS:-?} ${RUNNER_ARCH:-?}" >&2
    exit 1
  fi
  tarball="$RUNNER_TEMP/${url##*/}"
  curl -sSfL -o "$tarball" "$url"
  if ! echo "$sha  $tarball" | sha256sum -c --quiet -; then
    echo "::error::$tool download does not match its pinned digest" >&2
    exit 1
  fi
  mkdir -p "$bin"
  tar -xzf "$tarball" -C "$bin" --strip-components="$strip" "${members[@]}"
  echo "installed $tool from $url"
  installed=1
done
if (( installed )); then echo "$bin" >> "$GITHUB_PATH"; fi
