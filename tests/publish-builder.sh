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
mkdir "$tmp/runtime"
for file in state/known_hosts hb state/proxy.sh runtime/ssh_config runtime/active-machine; do
  echo old > "$tmp/$file"
done
echo new > "$tmp/config"

# A fresh shell keeps errexit enabled while the test inspects its status.
cat > "$tmp/activate" << 'SH'
set -euo pipefail
runtime_dir="$1/runtime"
workdir="$1/state"
flock_bin=flock
source scripts/publish-builder.sh
refresh_keys() {
  "$tools/cp" "$1/config" "$1/refreshed" &&
    "$tools/mv" "$1/refreshed" "$workdir/known_hosts" &&
    [ "${FAIL_REFRESH:-0}" != 1 ]
}
begin_publication "$group" refresh_keys "$1"
publish 0755 "$1/config" "$workdir/start-container.sh"
publish 0755 "$1/config" "$1/hb"
publish 0644 "$1/config" "$runtime_dir/ssh_config"
publish 0644 "$2" "$runtime_dir/active-machine"
SH

if FAIL_REFRESH=1 bash "$tmp/activate" "$tmp" "$tmp/config" 2> "$tmp/error"; then exit 1; fi
grep -q 'could not refresh SSH keys' "$tmp/error"
grep -qx old "$tmp/state/known_hosts"
if bash "$tmp/activate" "$tmp" "$tmp/missing" 2> "$tmp/error"; then exit 1; fi
grep -q 'missing' "$tmp/error"
for file in state/known_hosts hb state/proxy.sh runtime/ssh_config runtime/active-machine; do
  grep -qx old "$tmp/$file"
done
[ ! -e "$tmp/state/start-container.sh" ]
[ "$("$tools/stat" -c '%u:%g %a' "$tmp/state")" = "$original 750" ]
[ "$("$tools/stat" -c '%u:%g' "$tmp/state/key")" = "$original" ]
[ "$("$tools/stat" -c '%u:%g' "$restored")" = "$restored_owner" ]
[ -z "$(find "$tmp" -name 'ownership.*' -print)" ]

bash "$tmp/activate" "$tmp" "$tmp/config"
[ ! -e "$tmp/state/proxy.sh" ]
for file in state/known_hosts hb state/start-container.sh runtime/ssh_config runtime/active-machine; do
  grep -qx new "$tmp/$file"
done
[ -x "$tmp/hb" ]
[ "$("$tools/stat" -c '%U %a' "$tmp/state")" = "$owner 700" ]
[ "$("$tools/stat" -c '%U' "$tmp/state/key")" = "$owner" ]
[ -z "$(find "$tmp" -mindepth 1 -type d ! -path "$tmp/state*" ! -path "$tmp/runtime" -print)" ]
[ -z "$(find "$tmp" -name 'ownership.*' -print)" ]
echo 'builder publication tests passed'
