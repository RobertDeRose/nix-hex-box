# shellcheck shell=bash
# Create missing key pairs and atomically refresh the configured host names.
# Globals:
#   workdir, ssh_key_path, host_key_path, host_alias, machine_name,
#   known_hosts_path, known_hosts_aliases, tools
: "${workdir:?}" "${ssh_key_path:?}" "${host_key_path:?}" "${host_alias:?}" "${machine_name:?}"
: "${known_hosts_path:?}" "${known_hosts_aliases:?}" "${tools:?}"
mkdir -p "$workdir"

if [ ! -f "$ssh_key_path" ]; then
  /usr/bin/ssh-keygen -t ed25519 -f "$ssh_key_path" -N "" -C "$host_alias"
fi

if [ ! -f "$host_key_path" ]; then
  # verify_disk checks this original name when migrating generation-only records.
  /usr/bin/ssh-keygen -t ed25519 -f "$host_key_path" -N "" -C "$machine_name-host"
fi

for key in "$ssh_key_path" "$host_key_path"; do
  if [ ! -s "$key.pub" ]; then
    public_key=$(/usr/bin/ssh-keygen -y -f "$key")
    printf '%s\n' "$public_key" > "$key.pub"
  fi
done

host_key=$(/usr/bin/cut -d ' ' -f 1-2 "$host_key_path.pub")
tmp=$("$tools"/mktemp "$known_hosts_path.XXXXXXXX")
trap '/bin/rm -f "$tmp"' EXIT
/usr/bin/printf '%s %s\n' "$known_hosts_aliases" "$host_key" > "$tmp"
/bin/chmod 0644 "$tmp"
"$tools"/mv -fT "$tmp" "$known_hosts_path"
