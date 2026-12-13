#!/bin/sh
# Install guest configuration from the host bootstrap, then let init load it on reboot.
set -eu
auth_key_b64=$1
host_key_pub_b64=$2
watchdog_b64=$3
timeout_seconds=$4
idle_enable=$5
runtime_prepare_b64=$6

ssh_user=$7
ssh_port=$8
bootstrap_version=$9
ssh_shell=/bin/bash
if [ ! -x "$ssh_shell" ]; then
  ssh_shell=/bin/sh
fi

if ! command -v getent > /dev/null 2>&1; then
  echo "getent is required inside the builder image for HexBox bootstrap" >&2
  exit 1
fi

mkdir -p /etc/hexbox /etc/nix /etc/ssh /etc/sudoers.d /nix/var/hexbox /run/sshd /usr/local/bin /var/log
# Boot preparation publishes under the same lock. Exit releases it even if
# bootstrap fails with setup-incomplete still present.
exec 9> /nix/var/hexbox/setup.lock
flock -x 9

# SSH and user configuration change before the boot policy. A failed update
# must force setup even when the next request rolls back to the old version.
: > /nix/var/hexbox/setup-incomplete
rm -f /nix/var/hexbox/bootstrap-version
if ! getent group "$ssh_user" > /dev/null 2>&1; then
  if command -v addgroup > /dev/null 2>&1; then
    addgroup "$ssh_user"
  elif command -v groupadd > /dev/null 2>&1; then
    groupadd "$ssh_user"
  else
    echo "cannot create missing group: $ssh_user" >&2
    exit 1
  fi
fi
if ! id -u "$ssh_user" > /dev/null 2>&1; then
  if command -v adduser > /dev/null 2>&1; then
    adduser -D -G "$ssh_user" -s "$ssh_shell" "$ssh_user"
  elif command -v useradd > /dev/null 2>&1; then
    useradd -m -g "$ssh_user" -s "$ssh_shell" "$ssh_user"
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
printf '%s' "$auth_key_b64" | base64 -d > /nix/var/hexbox/authorized_keys
if [ ! -s /nix/var/hexbox/ssh_host_ed25519_key ]; then
  echo "builder SSH host private key was not transferred" >&2
  exit 1
fi
printf '%s' "$host_key_pub_b64" | base64 -d > /nix/var/hexbox/ssh_host_ed25519_key.pub
cp /nix/var/hexbox/authorized_keys "$ssh_home/.ssh/authorized_keys"
cp /nix/var/hexbox/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key
cp /nix/var/hexbox/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ed25519_key.pub
chmod 0700 "$ssh_home/.ssh"
chmod 0600 "$ssh_home/.ssh/authorized_keys" /etc/ssh/ssh_host_ed25519_key /nix/var/hexbox/ssh_host_ed25519_key
chmod 0644 /nix/var/hexbox/authorized_keys /nix/var/hexbox/ssh_host_ed25519_key.pub
chown -R "$ssh_user:$ssh_user" "$ssh_home/.ssh"
passwd -d "$ssh_user" > /dev/null 2>&1 || true

cat > /nix/var/hexbox/nix.conf << NIXCONF
trusted-users = root $ssh_user
experimental-features = nix-command flakes
build-users-group = nixbld
substituters = https://cache.nixos.org/
trusted-substituters = https://cache.nixos.org/
trusted-public-keys = cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
narinfo-cache-positive-ttl = 3600
narinfo-cache-negative-ttl = 60
NIXCONF
cp /nix/var/hexbox/nix.conf /etc/nix/nix.conf

cat > /nix/var/hexbox/hexbox-builder.sudoers << SUDOERS
$ssh_user ALL=(root) NOPASSWD: /nix/var/nix/profiles/default/bin/nix-daemon --stdio
SUDOERS
cp /nix/var/hexbox/hexbox-builder.sudoers /etc/sudoers.d/hexbox-builder
chmod 0440 /etc/sudoers.d/hexbox-builder /nix/var/hexbox/hexbox-builder.sudoers

cat > /nix/var/hexbox/sshd_config << SSHCONF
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
cp /nix/var/hexbox/sshd_config /etc/ssh/sshd_config

# Never truncate a program that the current init may need on the next boot.
# Arguments:
#   Base64 program and absolute destination.
install_program() {
  tmp=$(mktemp "$2.XXXXXXXX")
  printf '%s' "$1" | base64 -d > "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" "$2"
}

trap 'rm -f "${tmp:-}"' EXIT
if [ ! -e /nix/var/hexbox/image-init ]; then
  tmp=$(mktemp /nix/var/hexbox/image-init.XXXXXXXX)
  cp /sbin/init "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" /nix/var/hexbox/image-init
fi

install_program "$watchdog_b64" /nix/var/hexbox/hexbox-idle-watchdog
install_program "$watchdog_b64" /usr/local/bin/hexbox-idle-watchdog
install_program "$runtime_prepare_b64" /nix/var/hexbox/prepare-runtime

# Init and the watchdog must see a single policy, even after an interrupted
# update followed by a rollback. Only boot preparation publishes active values.
tmp=$(mktemp /etc/hexbox/boot-policy.XXXXXXXX)
printf '%s %s %s\n' "$idle_enable" "$timeout_seconds" "$bootstrap_version" > "$tmp"
mv -f "$tmp" /etc/hexbox/boot-policy

tmp=$(mktemp /sbin/init.XXXXXXXX)
cat > "$tmp" << 'INIT'
#!/bin/sh
set -eu
/nix/var/hexbox/prepare-runtime
exec /nix/var/hexbox/image-init "$@"
INIT
chmod 0755 "$tmp"
mv -f "$tmp" /sbin/init
rm -f /nix/var/hexbox/bootstrap-version /nix/var/hexbox/setup-incomplete
