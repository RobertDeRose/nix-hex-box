# shellcheck shell=sh
# Shared paths for host disk checks, guest installation and boot preparation.
readonly guest_dir=/nix/var/hexbox
# These constants are read by the scripts that source this file.
# shellcheck disable=SC2034
readonly disk_marker="$guest_dir/machine-id" \
  active_marker="$guest_dir/bootstrap-version" \
  setup_pending="$guest_dir/setup-incomplete" \
  setup_lock="$guest_dir/setup.lock" \
  legacy_host_public_key="$guest_dir/ssh_host_ed25519_key.pub" \
  watchdog="$guest_dir/hexbox-idle-watchdog" \
  boot_policy=/etc/hexbox/boot-policy
