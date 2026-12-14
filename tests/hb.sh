#!/usr/bin/env bash
# Exercise the shipped CLI without accessing a live machine or Nix daemon.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export PATH="$tmp:$PATH" LOG="$tmp/commands"
export HB_HOST_ALIAS=alternate HB_SSH_CONFIG="$tmp/ssh_config" HB_CONTAINER_NAME=custom
export HB_PROBE_SSH_CONFIG="$tmp/probe_config"
export HB_CONTAINER_BIN="$tmp/container" HB_CONTAINER_TIMEOUT=timeout HB_MACHINE_STATUS="$tmp/status"
export HB_REMOTE_STORE=ssh-ng://alternate HB_EXPOSE_HOST_CONTAINER_INTERNAL=false
export HB_START_SCRIPT=/usr/bin/true HB_RESET_SCRIPT=/usr/bin/false HB_READINESS_SCRIPT=/usr/bin/true
export HB_RECONCILE_HOST_CONTAINER_INTERNAL=/usr/bin/false HB_READINESS_LOG="$tmp/readiness"
cat > "$tmp/status" << 'EOF'
#!/bin/sh
echo status >> "$LOG"
if [ "$STATE" = unknown ]; then exit 1; fi
echo "$STATE"
EOF
cat > "$tmp/container" << 'EOF'
#!/bin/sh
echo "$*" >> "$LOG"
case "$*" in
  *host.container.internal*) exit 1 ;;
  *google.com*) exit "${BLOCK_GOOGLE:-0}" ;;
esac
EOF
cat > "$tmp/nix" << 'EOF'
#!/bin/sh
echo "nix $*" >> "$LOG"
case "$1" in
  build)
    if [ "${IN_GUEST:-0}" = 1 ]; then
      [ "$2" = --builders ] && [ -z "$3" ] || exit 13
      case "$*" in *'--option substitute false'*'--expr'*'nonce = '* ) exit "${BUILD_RESULT:-0}" ;; *) exit 14 ;; esac
    fi
    [ "$2" = --store ] && [ "$3" = ssh-ng://alternate ] &&
      [ "$4" = --builders ] && [ -z "$5" ] || exit 11
    exit "${BUILD_RESULT:-0}" ;;
  store)
    echo "store options ${NIX_SSHOPTS:-}" >> "$LOG"
    if [ "${STALL_STORE:-0}" = 1 ]; then exec sleep 30; fi
    exit "${PING_RESULT:-0}" ;;
  *) exit 2 ;;
esac
EOF
cat > "$tmp/ssh" << 'EOF'
#!/bin/sh
echo "ssh $*" >> "$LOG"
[ "$1" = -F ] && [ "$2" = "$HB_SSH_CONFIG" ] && [ "$3" = alternate ] || exit 12
# Run the command as the guest shell would, using the fake nix below.
export IN_GUEST=1
exec /bin/sh -c "$4"
EOF
chmod +x "$tmp/status" "$tmp/container" "$tmp/nix" "$tmp/ssh"
hb() { bash assets/hb.sh "$@"; }

[ "$(hb --version)" = 'hb unversioned' ]
ssh_help=$(hb builder help ssh)
grep -Fq 'hb builder ssh' <<< "$ssh_help"
for flag in -h --help -help; do
  [ "$(hb builder ssh "$flag")" = "$ssh_help" ]
done

export STATE=stopped
hb builder > "$tmp/output"
grep -q stopped "$tmp/output"
[ "$(grep -c '^status$' "$LOG")" -eq 1 ]
STATE=unknown hb builder status > "$tmp/output"
grep -q unknown "$tmp/output"
hb builder logs boot -f -n 5
grep -Fxq 'machine logs --boot -n 5 --follow custom' "$LOG"
hb builder logs --follow --lines 6 boot
grep -Fxq 'machine logs --boot -n 6 --follow custom' "$LOG"
hb builder logs boot
grep -Fxq 'machine logs --boot -n 100 custom' "$LOG"

hb doctor > "$tmp/output"
grep -q 'Host check skipped' "$tmp/output"
if hb doctor host > "$tmp/output" 2>&1; then exit 1; fi
grep -q 'exposure is disabled' "$tmp/output"
if grep -q host.container.internal "$LOG"; then exit 1; fi

export STATE=running BLOCK_GOOGLE=1
# Keep the proxy pipe open until the command is logged. Redirecting the
# proxy itself lets OpenSSH see EOF and terminate it before the write.
cat > "$tmp/proxy" << 'EOF'
#!/bin/sh
echo "$1" >> "$LOG"
EOF
chmod +x "$tmp/proxy"
printf 'ProxyCommand "%s/proxy" start\n' "$tmp" > "$HB_SSH_CONFIG"
printf 'ProxyCommand "%s/proxy" probe\n' "$tmp" > "$HB_PROBE_SSH_CONFIG"
: > "$LOG"
hb builder > "$tmp/output"
HB_REMOTE_STORE=ssh://alternate hb builder status > "$tmp/output"
grep -q 'ssh handshake.*starting' "$tmp/output"
grep -q 'remote store.*reachable' "$tmp/output"
if grep -qx start "$LOG"; then exit 1; fi
[ "$(grep -cx probe "$LOG")" -eq 6 ]
[ "$(grep -Fxc "store options -F $HB_PROBE_SSH_CONFIG" "$LOG")" -eq 2 ]

: > "$LOG"
hb builder repair > "$tmp/output"
grep -Fxq "store options -F $HB_PROBE_SSH_CONFIG" "$LOG"
grep -q 'cannot reach google.com' "$tmp/output"
grep -q 'Host can reach remote store' "$tmp/output"
if PING_RESULT=1 hb builder repair > "$tmp/output"; then exit 1; fi
grep -q 'Host cannot reach remote store' "$tmp/output"

# A timed-out store must not consume three full timeouts or hide the status rows.
: > "$LOG"
PING_RESULT=124 hb builder status > "$tmp/output"
grep -q 'remote store.*timed out' "$tmp/output"
[ "$(grep -c '^nix store ping ' "$LOG")" -eq 1 ]
if STALL_STORE=1 timeout 12 bash assets/hb.sh builder repair > "$tmp/output"; then
  exit 1
else
  [ "$?" -eq 1 ]
fi
grep -q 'Remote store check timed out' "$tmp/output"

export NIX_CONFIG='builders = ssh-ng://other aarch64-linux'
hb builder test
if BUILD_RESULT=7 hb builder test; then exit 1; else [ "$?" -eq 7 ]; fi
[ "$(grep 'nonce = ' "$LOG" | sort -u | wc -l)" -eq 2 ]
# The legacy store cannot evaluate a derivation. Probe it first, then
# run the same fresh build with the configured SSH alias on the guest.
: > "$LOG"
export HB_REMOTE_STORE=ssh://alternate
if PING_RESULT=6 hb builder test; then exit 1; else [ "$?" -eq 6 ]; fi
grep -Fxq 'nix store ping --store ssh://alternate' "$LOG"
if grep -q '^ssh ' "$LOG"; then exit 1; fi
hb builder test
if BUILD_RESULT=8 hb builder test; then exit 1; else [ "$?" -eq 8 ]; fi
[ "$(grep 'nonce = ' "$LOG" | sort -u | wc -l)" -eq 2 ]

# A check budget includes both a long interval and a stuck child process.
for probe in "false" "sleep 8"; do
  start=$SECONDS
  if timeout -k 1 1 bash scripts/wait-for.sh 8 bash -c "$probe"; then
    exit 1
  else
    [ "$?" -eq 124 ]
  fi
  [ $((SECONDS - start)) -lt 6 ]
done
echo 'hb CLI tests passed'
