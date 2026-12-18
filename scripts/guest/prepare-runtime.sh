#!/bin/sh
# Prepare build users and devices, start the requested idle policy and publish
# the active version for this boot. The host prepends the guest layout.
set -eu
: "${setup_lock:?}" "${boot_policy:?}" "${setup_pending:?}" "${active_marker:?}" "${watchdog:?}" "${idle_log:?}"

build_group=nixbld
if ! getent group "$build_group" > /dev/null 2>&1; then
  if command -v groupadd > /dev/null 2>&1; then
    groupadd --system --gid 30000 "$build_group" 2> /dev/null || groupadd --system "$build_group"
  elif command -v addgroup > /dev/null 2>&1; then
    addgroup -S -g 30000 "$build_group" 2> /dev/null || addgroup -S "$build_group"
  else
    echo "hexbox: neither groupadd nor addgroup is available" >&2
    exit 1
  fi
fi

# Lix enumerates the explicit group list, even for users with this primary GID.
members=$(getent group "$build_group" | cut -d: -f4)
index=1
while [ "$index" -le 32 ]; do
  build_user="$build_group$index"
  if ! id -u "$build_user" > /dev/null 2>&1; then
    if command -v useradd > /dev/null 2>&1; then
      useradd --system --no-create-home --shell /sbin/nologin --gid "$build_group" "$build_user"
    elif command -v adduser > /dev/null 2>&1; then
      adduser -S -D -H -s /sbin/nologin -G "$build_group" "$build_user"
    else
      echo "hexbox: neither useradd nor adduser is available" >&2
      exit 1
    fi
  fi
  case ",$members," in
    *,"$build_user",*) ;;
    *)
      if command -v usermod > /dev/null 2>&1; then
        usermod -a -G "$build_group" "$build_user"
      else
        addgroup "$build_user" "$build_group"
      fi
      ;;
  esac
  index=$((index + 1))
done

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
  rm -f "$active_marker"
  exit 0
fi
if [ "$idle_enable" = true ]; then
  # The watchdog must not inherit the bootstrap lock.
  "$watchdog" "$timeout_seconds" "$idle_log" 9>&- &
fi
# A previous boot can have published the same policy on the persistent disk.
boot_id=$(cat /proc/sys/kernel/random/boot_id)
test -n "$boot_id"
tmp=$(mktemp "$active_marker.XXXXXXXX")
printf '%s %s\n' "$bootstrap_version" "$boot_id" > "$tmp"
mv -f "$tmp" "$active_marker"
