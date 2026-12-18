#!/bin/sh
# Install the named inputs emitted by guest-payload.sh under the setup lock.
# Globals:
#   The shared layout, encoded keys and programs, SSH settings and boot policy
#   are prepended to this script before it reaches the guest.
set -eu
: "${guest_dir:?}" "${guest_host_key:?}" "${setup_lock:?}" "${setup_pending:?}" "${active_marker:?}" "${watchdog:?}" "${boot_policy:?}"
: "${ssh_user_b64:?}" "${ssh_port:?}" "${auth_key_b64:?}" "${host_key_b64:?}" "${host_key_pub_b64:?}"
: "${runtime_prepare_b64:?}" "${watchdog_b64:?}" "${idle_enable:?}" "${timeout_seconds:?}" "${bootstrap_version:?}"

# Install a guest program atomically so an interrupted update leaves it usable.
# Arguments:
#   Base64 program and absolute destination.
install_program() {
  tmp=$(mktemp "$2.XXXXXXXX")
  printf '%s' "$1" | base64 -d > "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" "$2"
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
ssh_user=$(printf '%s' "$ssh_user_b64" | base64 -d)
ssh_shell=/bin/bash
if [ ! -x "$ssh_shell" ]; then
  ssh_shell=/bin/sh
fi

mkdir -p /etc/hexbox /etc/nix /etc/ssh /etc/sudoers.d "$guest_dir" /run/sshd /usr/local/bin /var/log
# Boot preparation publishes under the same lock. Exit releases it even if
# bootstrap fails with setup-incomplete still present.
exec 9> "$setup_lock"
flock -x 9

# SSH and user configuration change before the boot policy. A failed update
# must force setup even when the next request rolls back to the old version.
: > "$setup_pending"
rm -f "$active_marker"
if ! getent group "$ssh_user" > /dev/null 2>&1; then
  if command -v groupadd > /dev/null 2>&1; then
    groupadd "$ssh_user"
  elif command -v addgroup > /dev/null 2>&1; then
    addgroup "$ssh_user"
  else
    echo "cannot create missing group: $ssh_user" >&2
    exit 1
  fi
fi
if ! id -u "$ssh_user" > /dev/null 2>&1; then
  if command -v useradd > /dev/null 2>&1; then
    useradd -m -g "$ssh_user" -s "$ssh_shell" "$ssh_user"
  elif command -v adduser > /dev/null 2>&1; then
    adduser -D -G "$ssh_user" -s "$ssh_shell" "$ssh_user"
  else
    echo "cannot create missing user: $ssh_user" >&2
    exit 1
  fi
fi

ssh_home=$(getent passwd "$ssh_user" | cut -d: -f6)
if [ -z "$ssh_home" ]; then
  ssh_home="/home/$ssh_user"
fi
mkdir -p "$ssh_home/.ssh"
printf '%s' "$auth_key_b64" | base64 -d > "$ssh_home/.ssh/authorized_keys"
printf '%s' "$host_key_b64" | base64 -d > /etc/ssh/ssh_host_ed25519_key
printf '%s' "$host_key_pub_b64" | base64 -d > "$guest_host_key.pub"
cp "$guest_host_key.pub" /etc/ssh/ssh_host_ed25519_key.pub
chmod 0700 "$ssh_home/.ssh"
chmod 0600 "$ssh_home/.ssh/authorized_keys" /etc/ssh/ssh_host_ed25519_key
chmod 0644 "$guest_host_key.pub"
chown -R "$ssh_user:$ssh_user" "$ssh_home/.ssh"
passwd -d "$ssh_user" > /dev/null 2>&1 || true

cat > /etc/nix/nix.conf << NIXCONF
trusted-users = root $ssh_user
experimental-features = nix-command flakes
build-users-group = nixbld
substituters = https://cache.nixos.org/
trusted-substituters = https://cache.nixos.org/
trusted-public-keys = cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
narinfo-cache-positive-ttl = 3600
narinfo-cache-negative-ttl = 60
NIXCONF

cat > /etc/sudoers.d/hexbox-builder << SUDOERS
$ssh_user ALL=(root) NOPASSWD: /nix/var/nix/profiles/default/bin/nix-daemon --stdio
SUDOERS
chmod 0440 /etc/sudoers.d/hexbox-builder

cat > /etc/ssh/sshd_config << SSHCONF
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

trap 'rm -f "${tmp:-}"' EXIT
if [ ! -e "$guest_dir/image-init" ]; then
  tmp=$(mktemp "$guest_dir/image-init.XXXXXXXX")
  cp /sbin/init "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" "$guest_dir/image-init"
fi

install_program "$watchdog_b64" "$watchdog"
install_program "$runtime_prepare_b64" "$guest_dir/prepare-runtime"

# Init and the watchdog must see a single policy, even after an interrupted
# update followed by a rollback. Only boot preparation publishes active values.
tmp=$(mktemp "$boot_policy.XXXXXXXX")
printf '%s %s %s\n' "$idle_enable" "$timeout_seconds" "$bootstrap_version" > "$tmp"
mv -f "$tmp" "$boot_policy"

tmp=$(mktemp /sbin/init.XXXXXXXX)
cat > "$tmp" << INIT
#!/bin/sh
set -eu
"$guest_dir/prepare-runtime"
exec "$guest_dir/image-init" "\$@"
INIT
chmod 0755 "$tmp"
mv -f "$tmp" /sbin/init
rm -f "$active_marker" "$setup_pending"
