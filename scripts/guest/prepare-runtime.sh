# shellcheck shell=sh
# Prepare build users and devices, start idle policy and publish this boot.
# guest-payload.sh supplies layout.sh, install_file and ensure_build_users.
# Globals:
#   setup_lock, boot_policy, setup_pending, active_marker, watchdog, idle_log_b64
set -eu
: "${setup_lock:?}" "${boot_policy:?}" "${setup_pending:?}" "${active_marker:?}" "${watchdog:?}"
idle_log=$(printf '%s' "${idle_log_b64:?}" | base64 -d)

build_group=nixbld
ensure_build_users "$build_group"

mkdir -p /dev/net
if [ ! -e /dev/net/tun ] && command -v mknod > /dev/null 2>&1; then
  mknod /dev/net/tun c 10 200 2> /dev/null || true
fi
if [ -e /dev/net/tun ]; then
  if chgrp "$build_group" /dev/net/tun 2> /dev/null; then
    chmod 0660 /dev/net/tun
  else
    chmod 0666 /dev/net/tun
  fi
else
  echo "hexbox: /dev/net/tun is unavailable; sandboxed builds may not have networking" >&2
fi
# Apple only offers nested virtualization on M3 and later, so the "kvm"
# feature can be advertised without /dev/kvm. VM tests still run, under
# QEMU software emulation, which is CPU-bound and much slower.
if [ ! -e /dev/kvm ]; then
  echo "hexbox: /dev/kvm is unavailable; NixOS VM tests run under software emulation, keep maxJobs low (1-2)" >&2
fi

# Bootstrap may have changed the policy while the build users were created.
# Hold its lock from the policy read through publication of the active version.
exec 9> "$setup_lock"
flock -x 9
read -r idle_enable timeout_seconds bootstrap_version < "$boot_policy"
# Older image init programs check this flag. Retire it before handing off
# so a migrated disk never starts two watchdogs.
rm -f /etc/hexbox/idle-enable /etc/hexbox/idle-timeout-seconds
if [ -e "$setup_pending" ]; then
  exit 0
fi
if [ "$idle_enable" = true ]; then
  # The watchdog must not inherit the bootstrap lock.
  "$watchdog" "$timeout_seconds" "$idle_log" 9>&- &
fi
# A previous boot can have published the same policy on the persistent disk.
boot_id=$(cat /proc/sys/kernel/random/boot_id)
test -n "$boot_id"
install_file "$active_marker" 0644 printf '%s %s\n' "$bootstrap_version" "$boot_id"
