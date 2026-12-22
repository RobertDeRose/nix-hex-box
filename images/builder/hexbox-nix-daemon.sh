#!/bin/sh
# Forward SSH store requests to the daemon. The bootstrap sudo rule permits
# the SSH user to invoke it with --stdio.
set -eu
if [ "$(id -u)" -eq 0 ]; then
  exec /nix/var/nix/profiles/default/bin/nix-daemon "$@"
fi
exec sudo -n /nix/var/nix/profiles/default/bin/nix-daemon "$@"
