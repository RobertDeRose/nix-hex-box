#!/usr/bin/env bash
# Exercise interruption and rollback in a disposable reference image.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../scripts/guest"
image=${1:-ghcr.io/robertderose/nix-hex-box/hexbox-builder:latest}

encode() { base64 < "$1" | tr -d '\n'; }
container run --rm -i --entrypoint /bin/sh "$image" -se \
  "$(encode bootstrap.sh)" "$(encode idle-watchdog.sh)" "$(encode prepare-runtime.sh)" << 'GUEST'
printf '%s' "$1" | base64 -d > /tmp/bootstrap
watchdog=$2
prepare=$3
mkdir -p /nix/var/hexbox /tmp/bin
echo fixture > /nix/var/hexbox/ssh_host_ed25519_key
cp /sbin/init /tmp/original

# Exercise missing and primary-group-only build users on a shadow image.
if command -v usermod >/dev/null; then
  if id -u nixbld32 >/dev/null 2>&1; then userdel nixbld32; fi
  if id -u nixbld31 >/dev/null 2>&1; then usermod -G '' nixbld31; fi
fi

# Fail just before publication. Never start actual guest services.
cat > /tmp/bin/mv << 'SH'
#!/bin/sh
for dest do :; done
if [ "$dest" = "${FAIL_AT:-}" ]; then exit 42; fi
exec /bin/mv "$@"
SH
chmod +x /tmp/bin/mv
export PATH="/tmp/bin:$PATH"
bootstrap() {
  /bin/sh -s ZHVtbXk= ZHVtbXk= "$watchdog" "$2" "$1" "$prepare" hbtest "${4:-2222}" "$3" < /tmp/bootstrap
}
if FAIL_AT=/sbin/init bootstrap true 300 A; then exit 1; else test "$?" = 42; fi
cmp /tmp/original /sbin/init
cmp /tmp/original /nix/var/hexbox/image-init
printf '%s\n' '#!/bin/sh' 'echo started > /tmp/result' > /nix/var/hexbox/image-init

check_boot() {
  rm -f /tmp/result
  /sbin/init
  test "$(cat /tmp/result)" = started
  test "$(cat /etc/hexbox/idle-enable)" = "$1"
  test "$(cat /etc/hexbox/idle-timeout-seconds)" = "$2"
  if [ "$3" = incomplete ]; then
    test ! -e /nix/var/hexbox/bootstrap-version
  else
    test "$(cat /nix/var/hexbox/bootstrap-version)" = "$3 $(cat /proc/sys/kernel/random/boot_id)"
    grep -qx "Port ${4:-2222}" /etc/ssh/sshd_config
  fi
}
bootstrap true 300 A
check_boot true 300 A
getent group nixbld | grep -Eq '[:,]nixbld31(,|$)'
getent group nixbld | grep -Eq '[:,]nixbld32(,|$)'

# One empty sample on each side of a probe failure is not a minute of idle time.
(
  samples=0
  sleep() { samples=$((samples + 1)); if [ "$samples" -gt 3 ]; then exit 0; fi; }
  ss() { [ "$samples" -ne 2 ]; }
  . /nix/var/hexbox/hexbox-idle-watchdog
)
test "$(grep -c 'idle=30$' /var/log/hexbox-idle.log)" = 2
grep -q 'socket check failed' /var/log/hexbox-idle.log
if FAIL_AT=/etc/hexbox/boot-policy bootstrap false 120 B 2223; then exit 1; else test "$?" = 42; fi
grep -qx 'Port 2223' /etc/ssh/sshd_config
test ! -e /nix/var/hexbox/bootstrap-version
check_boot true 300 incomplete
bootstrap true 300 A
check_boot true 300 A
bootstrap false 120 B 2223
test ! -e /nix/var/hexbox/bootstrap-version
check_boot false 120 B 2223

# Pause init during user setup. Complete an update before init publishes its
# marker, as can happen when bootstrap's first command boots the machine.
real_getent=$(command -v getent)
export real_getent
cat > /tmp/bin/getent << 'SH'
#!/bin/sh
if [ "${PAUSE_INIT:-}" = yes ] && [ ! -f /tmp/resume ]; then
  touch /tmp/paused
  while [ ! -f /tmp/resume ]; do sleep 0.05; done
fi
exec "$real_getent" "$@"
SH
chmod +x /tmp/bin/getent
PAUSE_INIT=yes timeout 15 /sbin/init &
init=$!
timeout 5 /bin/sh -c 'until [ -f /tmp/paused ]; do sleep 0.05; done'
bootstrap true 300 A
touch /tmp/resume
wait "$init"
test "$(cat /nix/var/hexbox/bootstrap-version)" = "A $(cat /proc/sys/kernel/random/boot_id)"
test "$(cat /etc/hexbox/idle-enable)" = true
test "$(cat /etc/hexbox/idle-timeout-seconds)" = 300
grep -qx 'Port 2222' /etc/ssh/sshd_config
echo 'guest bootstrap tests passed'
GUEST
