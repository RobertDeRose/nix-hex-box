#!/usr/bin/env bash
# Run host programs with a disposable runtime and no real machine or SSH connection.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export owner
owner=$(id -un)
export runtime_lib="$PWD/scripts/runtime.sh"
export machine_name=test container_port=2222 timeout_bin=timeout
export container_bin="$tmp/container" machine_status="$tmp/status" wait_script="$tmp/wait"
export start_container="$tmp/start" LOG="$tmp/log"
cp scripts/wait-for.sh "$wait_script"
cat > "$container_bin" << 'EOF'
#!/bin/sh
echo "$*" >> "$LOG"
EOF
cat > "$machine_status" << 'EOF'
#!/bin/sh
[ "$1" = --instance ] && [ "$STATE" = running ] || exit 1
echo test-123
EOF
cat > "$start_container" << 'EOF'
#!/bin/sh
echo start >> "$LOG"
EOF
chmod +x "$container_bin" "$machine_status" "$start_container" "$wait_script"
bash -eu scripts/container-command.sh --version
grep -Fxq -- --version "$LOG"
: > "$LOG"
if STATE=stopped bash -eu scripts/machine-proxy.sh --probe; then exit 1; fi
[ ! -s "$LOG" ]
STATE=running bash -eu scripts/machine-proxy.sh --probe
grep -Fxq 'exec --user 0:0 -i test-123 socat STDIO TCP:127.0.0.1:2222' "$LOG"
if grep -qx start "$LOG"; then exit 1; fi
bash -eu scripts/machine-proxy.sh
grep -qx start "$LOG"
grep -Fxq 'machine run --root -i -n test socat STDIO TCP:127.0.0.1:2222' "$LOG"

export host_alias=alternate readiness_log="$tmp/readiness" interval_seconds=8 timeout_seconds=1
login_probe=/usr/bin/true bash -eu scripts/readiness.sh
grep -q 'SSH is ready on alternate' "$readiness_log"
if login_probe=/usr/bin/false bash -eu scripts/readiness.sh; then exit 1; fi
grep -q 'timed out waiting' "$readiness_log"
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
echo 'host script tests passed'
