#!/usr/bin/env bash
# Exercise interruption and rollback in a disposable reference image.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
image=${1:-$(nix eval --offline --raw -f modules/runtime-versions.nix builderImage.repository):$(nix eval --offline --raw -f modules/runtime-versions.nix builderImage.version)}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export idle_log="/var/log/builder's idle.log"
export guest_sources="$PWD/scripts/guest" ssh_key_path="$tmp/client" host_key_path="$tmp/host" ssh_user=hbtest
for file in "$ssh_key_path.pub" "$host_key_path" "$host_key_path.pub"; do echo fixture > "$file"; done
payload() {
  idle_enable=$1 timeout_seconds=$2 bootstrap_version=$3 ssh_port=$4 \
    bash -euo pipefail scripts/guest-payload.sh | base64 | tr -d '\n'
}
first=$(payload true 300 A 2222)
second=$(payload false 120 B 2223)
container run --rm -i --entrypoint /bin/sh "$image" -se "$first" "$second" "$idle_log" << 'GUEST'
expected_log=$3
printf '%s' "$1" | base64 -d > /tmp/A
printf '%s' "$2" | base64 -d > /tmp/B
mkdir -p /tmp/bin /etc/hexbox
echo true > /etc/hexbox/idle-enable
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
  /bin/sh -s < "/tmp/$1"
}
if FAIL_AT=/sbin/init bootstrap A; then exit 1; else test "$?" = 42; fi
cmp /tmp/original /sbin/init
cmp /tmp/original /nix/var/hexbox/image-init
printf '%s\n' '#!/bin/sh' 'echo started > /tmp/result' > /nix/var/hexbox/image-init

check_boot() {
  rm -f /tmp/result /tmp/watchdog
  # Record watchdog requests without shutting down the test container.
  if [ ! -e /tmp/watchdog-real ]; then cp /nix/var/hexbox/hexbox-idle-watchdog /tmp/watchdog-real; fi
  printf '%s\n' '#!/bin/sh' 'echo "$*" >> /tmp/watchdog' > /nix/var/hexbox/hexbox-idle-watchdog
  /sbin/init
  test "$(cat /tmp/result)" = started
  test ! -e /etc/hexbox/idle-enable
  if [ "$1" = true ] && [ "$3" != incomplete ]; then
    timeout 3 sh -c 'until [ -s /tmp/watchdog ]; do sleep 0.05; done'
    test "$(cat /tmp/watchdog)" = "$2 $expected_log"
  else
    test ! -e /tmp/watchdog
  fi
  if [ "$3" = incomplete ]; then
    test ! -e /nix/var/hexbox/bootstrap-version
  else
    test "$(cat /nix/var/hexbox/bootstrap-version)" = "$3 $(cat /proc/sys/kernel/random/boot_id)"
    grep -qx "Port ${4:-2222}" /etc/ssh/sshd_config
  fi
}
bootstrap A
check_boot true 300 A
if FAIL_AT=/etc/ssh/sshd_config bootstrap B; then exit 1; else test "$?" = 42; fi
grep -qx 'Port 2222' /etc/ssh/sshd_config
test ! -e /nix/var/hexbox/bootstrap-version
bootstrap A
check_boot true 300 A
getent group nixbld | grep -Eq '[:,]nixbld31(,|$)'
getent group nixbld | grep -Eq '[:,]nixbld32(,|$)'

# One empty sample on each side of a probe failure is not a minute of idle time.
(
  samples=0
  sleep() { samples=$((samples + 1)); if [ "$samples" -gt 3 ]; then exit 0; fi; }
  ss() { [ "$samples" -ne 2 ]; }
  set -- 300 "$expected_log"
  . /tmp/watchdog-real
)
test "$(grep -c 'idle=30$' "$expected_log")" = 2
grep -q 'socket check failed' "$expected_log"
if FAIL_AT=/etc/hexbox/boot-policy bootstrap B; then exit 1; else test "$?" = 42; fi
grep -qx 'Port 2223' /etc/ssh/sshd_config
test ! -e /nix/var/hexbox/bootstrap-version
check_boot true 300 incomplete
bootstrap A
check_boot true 300 A
bootstrap B
test ! -e /nix/var/hexbox/ssh_host_ed25519_key.pub
if FAIL_AT=/nix/var/hexbox/bootstrap-version /nix/var/hexbox/prepare-runtime; then exit 1; else test "$?" = 42; fi
test -z "$(find /nix/var/hexbox -name 'bootstrap-version.*')"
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
bootstrap A
echo '#!/bin/sh' > /nix/var/hexbox/hexbox-idle-watchdog
touch /tmp/resume
wait "$init"
test "$(cat /nix/var/hexbox/bootstrap-version)" = "A $(cat /proc/sys/kernel/random/boot_id)"
test "$(cat /etc/hexbox/boot-policy)" = "true 300 A"
grep -qx 'Port 2222' /etc/ssh/sshd_config
echo 'guest bootstrap tests passed'
GUEST
