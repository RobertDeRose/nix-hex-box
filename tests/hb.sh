#!/usr/bin/env bash
# Exercise the Nix-built CLI with a simulated machine and remote store.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix build --out-link "$tmp/hb" .#hb-parser

export PATH="$tmp:$PATH" LOG="$tmp/commands"
export HB_HOST_ALIAS=alternate HB_SSH_CONFIG="$tmp/ssh_config" HB_CONTAINER_NAME=custom
export HB_PROBE_SSH_CONFIG="$tmp/probe_config"
export HB_CONTAINER_BIN="$tmp/container" HB_TIMEOUT_BIN=timeout HB_MACHINE_STATUS="$tmp/status"
export HB_RUNTIME_LIB="$PWD/scripts/runtime.sh" HB_SSH_BIN="$tmp/ssh" HB_LOGIN_PROBE="$tmp/login"
export HB_IDLE_LOG=/var/log/custom-idle.log
export HB_REMOTE_STORE=ssh-ng://alternate HB_EXPOSE_HOST_CONTAINER_INTERNAL=false
export HB_START_SCRIPT="$tmp/startup" HB_RESET_SCRIPT="$tmp/reset" HB_READINESS_SCRIPT="$tmp/readiness"
export HB_RECONCILE_HOST_CONTAINER_INTERNAL=/usr/bin/false HB_READINESS_LOG="$tmp/readiness.log"
# Bind the real login fragment to the disposable SSH config.
{
  echo '#!/bin/sh'
  printf 'probe_config="%s" host_alias="%s"\n' "$HB_PROBE_SSH_CONFIG" "$HB_HOST_ALIAS"
  cat scripts/login-probe.sh
} > "$tmp/login"
cat > "$tmp/step" << 'EOF'
#!/bin/sh
echo "${0##*/}" >> "$LOG"
if [ "${0##*/}" = readiness ]; then exit "${LOGIN_RESULT:-0}"; fi
EOF
chmod +x "$tmp/step" "$tmp/login"
for step in reset readiness startup; do ln -s step "$tmp/$step"; done
cat > "$tmp/status" << 'EOF'
#!/bin/sh
echo status >> "$LOG"
if [ "$STATE" = unknown ]; then echo "inspect failed" >&2; exit 1; fi
echo "$STATE"
EOF
cat > "$tmp/container" << 'EOF'
#!/bin/sh
echo "$*" >> "$LOG"
case "$*" in
  "system status") exit "${SERVICE_DOWN:-0}" ;;
  "system start --enable-kernel-install") exit "${START_RESULT:-0}" ;;
  *host.container.internal*) exit "${HOST_RESULT:-1}" ;;
  *google.com*)
    if [ -f "$LOG.first" ]; then rm "$LOG.first"; exit 1; fi
    exit "${BLOCK_GOOGLE:-0}" ;;
esac
EOF
cat > "$tmp/nix" << 'EOF'
#!/bin/sh
echo "nix $*" >> "$LOG"
case "$1" in
  build)
    args=" $* "
    while [ "$#" -gt 0 ] && [ "$1" != --builders ]; do shift; done
    [ "$#" -ge 2 ] && [ -z "$2" ] || exit 11
    if [ "${IN_GUEST:-0}" = 1 ]; then
      case "$args" in *'--option substitute false'*'--expr'*'nonce = '* ) exit "${BUILD_RESULT:-0}" ;; *) exit 14 ;; esac
    fi
    case "$args" in *" --store ssh-ng://alternate "*) ;; *) exit 11 ;; esac
    exit "${BUILD_RESULT:-0}" ;;
  store)
    [ "$2" = info ] || exit 2
    echo "store options ${NIX_SSHOPTS:-}" >> "$LOG"
    if [ "${STALL_STORE:-0}" = 1 ]; then exec sleep 30; fi
    exit "${STORE_INFO_RESULT:-0}" ;;
  *) exit 2 ;;
esac
EOF
cat > "$tmp/ssh" << 'EOF'
#!/bin/sh
echo "ssh $*" >> "$LOG"
[ "$1" = -F ] && [ "$2" = "$HB_SSH_CONFIG" ] && [ "$3" = alternate ] || exit 12
case "${4:-}" in
  "nix build "*) ;;
  *) exit 0 ;;
esac
# Run the command as the guest shell would, using the fake nix below.
export IN_GUEST=1
exec /bin/sh -c "$4"
EOF
chmod +x "$tmp/status" "$tmp/container" "$tmp/nix" "$tmp/ssh"
hb() { bash "$tmp/hb" "$@"; }

digest=$(sha256sum < scripts/hb.sh)
for flag in -V --version; do
  [ "$(hb "$flag")" = "hb source-${digest:0:12}" ]
done
ssh_help=$(hb builder help ssh)
grep -Fq 'hb builder ssh' <<< "$ssh_help"
for flag in -h --help -help; do
  [ "$(hb builder ssh "$flag")" = "$ssh_help" ]
done

export STATE=stopped
hb builder > "$tmp/output"
grep -q stopped "$tmp/output"
[ "$(grep -c '^status$' "$LOG")" -eq 1 ]
STATE=unknown hb builder status > "$tmp/output" 2> "$tmp/error"
grep -q unknown "$tmp/output"
grep -q 'inspect failed' "$tmp/error"
if STATE=unknown hb builder repair > "$tmp/output" 2> "$tmp/error"; then exit 1; fi
grep -q 'inspect failed' "$tmp/error"
grep -q unknown "$tmp/output"
hb builder logs boot -f -n 5
grep -Fxq 'machine logs --boot -n 5 --follow custom' "$LOG"
hb builder logs --follow --lines 6 boot
grep -Fxq 'machine logs --boot -n 6 --follow custom' "$LOG"
hb builder logs boot
grep -Fxq 'machine logs --boot -n 100 custom' "$LOG"

printf 'earlier\nready\n' > "$HB_READINESS_LOG"
[ "$(hb builder logs readiness -n 1)" = ready ]
hb builder logs idle --follow -n 4
hb builder gc
hb builder ssh df -h
hb builder inspect > "$tmp/output"
grep -Fq "alternate tail -n 4 -f $HB_IDLE_LOG" "$LOG"
grep -Fq 'alternate nix-collect-garbage -d' "$LOG"
grep -Fq 'alternate df -h' "$LOG"
grep -Fxq 'machine inspect custom' "$LOG"
: > "$LOG"
hb builder reset > "$tmp/output"
[ "$(head -n 2 "$LOG")" = "$(printf 'reset\nreadiness')" ]
if LOGIN_RESULT=1 hb builder reset > "$tmp/output"; then exit 1; fi
: > "$LOG"
touch "$LOG.first"
hb doctor dns > "$tmp/output"
[ "$(grep -c 'TCP:google.com' "$LOG")" -eq 2 ]
[ "$(grep -cx startup "$LOG")" -eq 1 ]
if grep -q '^system ' "$LOG"; then exit 1; fi
SERVICE_DOWN=1 hb doctor runtime > "$tmp/output"
grep -Fxq 'system start --enable-kernel-install' "$LOG"
if SERVICE_DOWN=1 START_RESULT=1 hb doctor runtime > "$tmp/output"; then exit 1; fi
grep -Eq '^container system +❌ recovery failed$' "$tmp/output"
hb doctor > "$tmp/output"
grep -Eq '^container system +✅ available$' "$tmp/output"
grep -Eq '^google[.]com:443 +✅ reachable$' "$tmp/output"
grep -Eq '^host[.]container[.]internal +⚠️ disabled$' "$tmp/output"
if hb doctor host > "$tmp/output" 2>&1; then exit 1; fi
grep -q 'exposure is disabled' "$tmp/output"
if grep -q host.container.internal "$LOG"; then exit 1; fi

HB_EXPOSE_HOST_CONTAINER_INTERNAL=true HOST_RESULT=0 hb doctor host 8080 > "$tmp/output"
grep -Eq '^host[.]container[.]internal +✅ resolved$' "$tmp/output"
grep -Eq '^host[.]container[.]internal:8080 +✅ reachable$' "$tmp/output"
if HB_EXPOSE_HOST_CONTAINER_INTERNAL=true hb doctor host bad > "$tmp/output" 2>&1; then exit 1; fi
grep -q 'Port must be numeric' "$tmp/output"
if hb builder logs idle --lines bad > "$tmp/output" 2>&1; then exit 1; fi
grep -q 'Lines must be numeric' "$tmp/output"
: > "$LOG"
if BLOCK_GOOGLE=1 HB_EXPOSE_HOST_CONTAINER_INTERNAL=true HOST_RESULT=0 hb doctor > "$tmp/output"; then exit 1; fi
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
for protocol in ssh-ng ssh; do
  : > "$LOG"
  HB_REMOTE_STORE="$protocol://alternate" hb builder status > "$tmp/output"
  grep -Fxq "nix store info --store $protocol://alternate" "$LOG"
  grep -q 'ssh handshake.*⏳ starting' "$tmp/output"
  grep -q 'remote store.*✅ reachable' "$tmp/output"
  if grep -Eq '^(start|startup)$' "$LOG"; then exit 1; fi
  grep -qx probe "$LOG"
  [ "$(grep -Fxc "store options -F $HB_PROBE_SSH_CONFIG" "$LOG")" -eq 1 ]
done

: > "$LOG"
if LOGIN_RESULT=1 hb builder repair > "$tmp/output"; then exit 1; fi
grep -q 'ssh handshake.*❌ failed' "$tmp/output"
[ "$(grep -cx readiness "$LOG")" -eq 1 ]
[ "$(grep -cx startup "$LOG")" -eq 1 ]
if grep -q '^nix store' "$LOG"; then exit 1; fi
: > "$LOG"
hb builder repair > "$tmp/output"
grep -Fxq "store options -F $HB_PROBE_SSH_CONFIG" "$LOG"
grep -q 'google[.]com:443.*❌ unreachable' "$tmp/output"
grep -q 'remote store.*✅ reachable' "$tmp/output"
if STORE_INFO_RESULT=1 hb builder repair > "$tmp/output"; then exit 1; fi
grep -q 'remote store.*❌ unreachable' "$tmp/output"

# A timed-out store must not consume three full timeouts or hide the status rows.
: > "$LOG"
STORE_INFO_RESULT=124 hb builder status > "$tmp/output"
grep -q 'remote store.*timed out' "$tmp/output"
[ "$(grep -c '^nix store info ' "$LOG")" -eq 1 ]
if STALL_STORE=1 timeout 12 bash "$tmp/hb" builder repair > "$tmp/output"; then
  exit 1
else
  [ "$?" -eq 1 ]
fi
grep -q 'remote store.*timed out' "$tmp/output"

# Simulate the two possible deadline exits without a minute-long test.
cat > "$tmp/deadline" << 'EOF'
#!/bin/sh
[ "$1 $2 $3" = '-k 1 60' ] || exit 10
exit "$DEADLINE"
EOF
chmod +x "$tmp/deadline"
for code in 124 137; do
  if DEADLINE=$code HB_TIMEOUT_BIN="$tmp/deadline" hb builder test > "$tmp/output" 2>&1; then
    exit 1
  else
    [ "$?" -eq 124 ]
  fi
  grep -q 'timed out after 60s' "$tmp/output"
done
export NIX_CONFIG='builders = ssh-ng://other aarch64-linux'
hb builder test
if BUILD_RESULT=7 hb builder test; then exit 1; else [ "$?" -eq 7 ]; fi
[ "$(grep 'nonce = ' "$LOG" | sort -u | wc -l)" -eq 2 ]
# The legacy store cannot evaluate a derivation. Probe it first, then
# run the same fresh build with the configured SSH alias on the guest.
: > "$LOG"
export HB_REMOTE_STORE=ssh://alternate
if STORE_INFO_RESULT=6 hb builder test; then exit 1; else [ "$?" -eq 6 ]; fi
grep -Fxq 'nix store info --store ssh://alternate' "$LOG"
if grep -q '^ssh ' "$LOG"; then exit 1; fi
hb builder test
if BUILD_RESULT=8 hb builder test; then exit 1; else [ "$?" -eq 8 ]; fi
[ "$(grep 'nonce = ' "$LOG" | sort -u | wc -l)" -eq 2 ]

echo 'hb CLI tests passed'
