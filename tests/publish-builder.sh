#!/usr/bin/env bash
# Exercise the activation transaction with normal files and no system changes.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tools owner
tools=$(dirname "$(command -v install)")
owner=$(id -un)
mkdir -m 0750 "$tmp/state"
echo original > "$tmp/state/key"
mkdir "$tmp/state/restored files"
restored="$tmp/state/restored files/"$'cache\nentry'
echo restored > "$restored"
original=$("$tools/stat" -c '%u:%g' "$tmp/state")
group=$(id -gn)
if [ "$(id -u)" = 0 ]; then
  owner=nobody
  group=$(id -gn nobody)
  # A restored directory can contain files owned by different accounts.
  "$tools/chown" "$owner:$group" "$restored"
fi
restored_owner=$("$tools/stat" -c '%u:%g' "$restored")
export group
for file in known_hosts hb proxy.sh ssh_config active-machine; do
  echo old > "$tmp/$file"
done
echo new > "$tmp/config"

# A fresh shell keeps errexit enabled while the test inspects its status.
cat > "$tmp/activate" << 'SH'
set -euo pipefail
runtime_dir=$1
source scripts/publish-builder.sh
prepare_state "$1/state" "$group"
save_previous "$1/known_hosts"
"$tools/cp" "$1/config" "$1/refreshed"
"$tools/mv" "$1/refreshed" "$1/known_hosts"
publish 0755 "$1/config" "$1/proxy.sh"
publish 0755 "$1/config" "$1/start-container.sh"
publish 0755 "$1/config" "$1/hb"
publish 0644 "$1/config" "$1/ssh_config"
publish 0644 "$2" "$1/active-machine"
SH

if bash "$tmp/activate" "$tmp" "$tmp/missing" 2> "$tmp/error"; then exit 1; fi
grep -q 'missing' "$tmp/error"
for file in known_hosts hb proxy.sh ssh_config active-machine; do
  grep -qx old "$tmp/$file"
done
[ ! -e "$tmp/start-container.sh" ]
[ "$("$tools/stat" -c '%u:%g %a' "$tmp/state")" = "$original 750" ]
[ "$("$tools/stat" -c '%u:%g' "$tmp/state/key")" = "$original" ]
[ "$("$tools/stat" -c '%u:%g' "$restored")" = "$restored_owner" ]
[ -z "$(find "$tmp" -name 'ownership.*' -print)" ]

bash "$tmp/activate" "$tmp" "$tmp/config"
for file in known_hosts hb proxy.sh start-container.sh ssh_config active-machine; do
  grep -qx new "$tmp/$file"
done
[ -x "$tmp/hb" ]
[ "$("$tools/stat" -c '%U %a' "$tmp/state")" = "$owner 700" ]
[ "$("$tools/stat" -c '%U' "$tmp/state/key")" = "$owner" ]
[ -z "$(find "$tmp" -mindepth 1 -type d ! -path "$tmp/state*" -print)" ]
[ -z "$(find "$tmp" -name 'ownership.*' -print)" ]
echo 'builder publication tests passed'
