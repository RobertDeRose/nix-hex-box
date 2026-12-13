#!/usr/bin/env bash
# Exercise the activation transaction with normal files and no system changes.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tools owner
tools=$(dirname "$(command -v install)")
owner=$(id -un)
for file in known_hosts hb proxy.sh active-machine; do
  echo old > "$tmp/$file"
done
echo new > "$tmp/config"

# A fresh shell keeps errexit enabled while the test inspects its status.
cat > "$tmp/activate" << 'SH'
set -euo pipefail
source scripts/publish-builder.sh
save_previous "$1/known_hosts"
"$tools/cp" "$1/config" "$1/refreshed"
"$tools/mv" "$1/refreshed" "$1/known_hosts"
publish 0755 "$1/config" "$1/proxy.sh"
publish 0755 "$1/config" "$1/start-container.sh"
publish 0755 "$1/config" "$1/hb"
publish 0644 "$2" "$1/active-machine"
SH

if bash "$tmp/activate" "$tmp" "$tmp/missing" 2> "$tmp/error"; then exit 1; fi
grep -q 'missing' "$tmp/error"
for file in known_hosts hb proxy.sh active-machine; do
  grep -qx old "$tmp/$file"
done
[ ! -e "$tmp/start-container.sh" ]

bash "$tmp/activate" "$tmp" "$tmp/config"
for file in known_hosts hb proxy.sh start-container.sh active-machine; do
  grep -qx new "$tmp/$file"
done
[ -x "$tmp/hb" ]
[ -z "$(find "$tmp" -mindepth 1 -type d -print)" ]
echo 'builder publication tests passed'
