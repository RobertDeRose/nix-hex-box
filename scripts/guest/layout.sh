# shellcheck shell=sh
# Shared paths for host disk checks, guest installation and boot preparation.
export guest_dir=/nix/var/hexbox
export disk_marker="$guest_dir/machine-id"
export active_marker="$guest_dir/bootstrap-version"
export setup_pending="$guest_dir/setup-incomplete"
export setup_lock="$guest_dir/setup.lock"
export guest_host_key="$guest_dir/ssh_host_ed25519_key"
export watchdog="$guest_dir/hexbox-idle-watchdog"
export boot_policy=/etc/hexbox/boot-policy
export idle_log=/var/log/hexbox-idle.log
