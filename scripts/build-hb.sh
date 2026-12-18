#!/usr/bin/env bash
# Build a standalone CLI with a reproducible source identifier for --version.
# Arguments:
#   CLI source file and output path. argc derives the name from the input file.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
digest=$(sha256sum < "$1")
sed "s/^# @version .*/# @version source-${digest:0:12}/" "$1" > "$tmp/hb.sh"
argc --argc-build "$tmp/hb.sh" "$2"
