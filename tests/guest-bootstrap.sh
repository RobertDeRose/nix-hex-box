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
  /bin/sh -s ZHVtbXk= ZHVtbXk= "$watchdog" "$2" "$1" "$prepare" builder 2222 "$3" < /tmp/bootstrap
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
  test "$(cat /nix/var/hexbox/bootstrap-version)" = "$3"
}
bootstrap true 300 A
check_boot true 300 A
if FAIL_AT=/etc/hexbox/boot-policy bootstrap false 120 B; then exit 1; else test "$?" = 42; fi
check_boot true 300 A
bootstrap false 120 B
test ! -e /nix/var/hexbox/bootstrap-version
check_boot false 120 B
echo 'guest bootstrap tests passed'
GUEST
