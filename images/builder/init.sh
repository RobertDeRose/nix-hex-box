#!/bin/sh
# Start the daemon and optional watchdog, then keep sshd as PID 1.
set -eu
mkdir -p /run/sshd /var/empty /var/log
ssh-keygen -A > /dev/null 2>&1 || true
/nix/var/nix/profiles/default/bin/nix-daemon > /var/log/nix-daemon.log 2>&1 &
# Older host modules rely on image init. New boot wrappers remove the flag.
if [ "$(cat /etc/hexbox/idle-enable 2> /dev/null || echo false)" = true ]; then
  /nix/var/hexbox/hexbox-idle-watchdog &
fi
exec /usr/sbin/sshd -D -e
