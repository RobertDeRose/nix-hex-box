#!/bin/sh
# Route SSH store requests through the guest daemon rule.
set -eu
if [ "$(id -u)" -eq 0 ]; then
  exec /nix/var/nix/profiles/default/bin/nix-daemon "$@"
fi
exec sudo -n /nix/var/nix/profiles/default/bin/nix-daemon "$@"
