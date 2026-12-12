#!/usr/bin/env bash
# Build the standalone CLI, or compare it with the checked-in artifact.
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
argc --argc-build scripts/hb.sh "$tmp/hb.sh"
shfmt -i 2 -s -ci -sr "$tmp/hb.sh" > "$tmp/formatted"
case ${1:-} in
  --check) diff -u assets/hb.sh "$tmp/formatted" ;;
  '') install -m 0755 "$tmp/formatted" assets/hb.sh ;;
  *)
    echo 'usage: bash scripts/build-hb.sh [--check]' >&2
    exit 2
    ;;
esac
