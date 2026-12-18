# shellcheck shell=sh
# Install the named inputs emitted by guest-payload.sh under the setup lock.
# The payload supplies layout.sh, install_file, ensure_group and ensure_user.
# Globals:
#   guest_dir, setup_lock, setup_pending, active_marker, watchdog, boot_policy,
#   ssh_user_b64, ssh_port, auth_key_b64, host_key_b64, host_key_pub_b64,
#   runtime_prepare_b64, watchdog_b64, idle_enable, timeout_seconds, bootstrap_version
set -eu
: "${guest_dir:?}" "${setup_lock:?}" "${setup_pending:?}" "${active_marker:?}" "${watchdog:?}" "${boot_policy:?}"
: "${ssh_user_b64:?}" "${ssh_port:?}" "${auth_key_b64:?}" "${host_key_b64:?}" "${host_key_pub_b64:?}"
: "${runtime_prepare_b64:?}" "${watchdog_b64:?}" "${idle_enable:?}" "${timeout_seconds:?}" "${bootstrap_version:?}"

# Decode one base64 payload field.
# Arguments:
#   Encoded value.
# Outputs:
#   Original bytes, without an extra newline.
decode() {
  printf '%s' "$1" | base64 -d
}

for tool in getent base64 flock socat; do
  if ! command -v "$tool" > /dev/null 2>&1; then
    echo "$tool is required inside the builder image for HexBox bootstrap" >&2
    exit 1
  fi
done
if [ ! -x /sbin/init ]; then
  echo "an executable /sbin/init is required for HexBox boot" >&2
  exit 1
fi
ssh_user=$(decode "$ssh_user_b64")
ssh_shell=/bin/bash
if [ ! -x "$ssh_shell" ]; then
  ssh_shell=/bin/sh
fi

mkdir -p /etc/hexbox /etc/nix /etc/ssh /etc/sudoers.d "$guest_dir" /var/log
# Boot preparation publishes under the same lock. Exit releases it even if
# bootstrap fails with setup-incomplete still present.
exec 9> "$setup_lock"
flock -x 9

# SSH and user configuration change before the boot policy. A failed update
# must force setup even when the next request rolls back to the old version.
rm -f "$active_marker"
: > "$setup_pending"
ensure_group "$ssh_user" login
ensure_user "$ssh_user" "$ssh_user" login "$ssh_shell"

ssh_home=$(getent passwd "$ssh_user" | cut -d: -f6)
if [ -z "$ssh_home" ]; then
  ssh_home="/home/$ssh_user"
fi
mkdir -p "$ssh_home/.ssh"
chmod 0700 "$ssh_home/.ssh"
install_file "$ssh_home/.ssh/authorized_keys" 0600 decode "$auth_key_b64"
install_file /etc/ssh/ssh_host_ed25519_key 0600 decode "$host_key_b64"
install_file /etc/ssh/ssh_host_ed25519_key.pub 0644 decode "$host_key_pub_b64"
chown -R "$ssh_user:$ssh_user" "$ssh_home/.ssh"
passwd -d "$ssh_user" > /dev/null 2>&1 || true

install_file /etc/nix/nix.conf 0644 cat << NIXCONF
trusted-users = root $ssh_user
experimental-features = nix-command flakes
build-users-group = nixbld
substituters = https://cache.nixos.org/
trusted-substituters = https://cache.nixos.org/
trusted-public-keys = cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
narinfo-cache-positive-ttl = 3600
narinfo-cache-negative-ttl = 60
NIXCONF

install_file /etc/sudoers.d/hexbox-builder 0440 cat << SUDOERS
$ssh_user ALL=(root) NOPASSWD: /nix/var/nix/profiles/default/bin/nix-daemon --stdio
SUDOERS

install_file /etc/ssh/sshd_config 0644 cat << SSHCONF
Port $ssh_port
ListenAddress 0.0.0.0
HostKey /etc/ssh/ssh_host_ed25519_key
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
X11Forwarding no
AllowTcpForwarding yes
PrintMotd no
SetEnv PATH=/usr/local/sbin:/usr/local/bin:/nix/var/nix/profiles/default/bin:/usr/sbin:/usr/bin:/sbin:/bin
Subsystem sftp internal-sftp
MaxStartups 64:30:128
MaxSessions 64
SSHCONF

if [ ! -e "$guest_dir/image-init" ]; then
  install_file "$guest_dir/image-init" 0755 cat /sbin/init
fi
install_file "$watchdog" 0755 decode "$watchdog_b64"
install_file "$guest_dir/prepare-runtime" 0755 decode "$runtime_prepare_b64"

# Boot preparation must see the policy and requested version together.
install_file "$boot_policy" 0600 printf '%s %s %s\n' "$idle_enable" "$timeout_seconds" "$bootstrap_version"
install_file /sbin/init 0755 cat << INIT
#!/bin/sh
set -eu
"$guest_dir/prepare-runtime"
exec "$guest_dir/image-init" "\$@"
INIT
rm -f "$setup_pending"
