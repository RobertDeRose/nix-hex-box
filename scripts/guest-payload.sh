# shellcheck shell=bash
# Stream one self-contained bootstrap to the guest shell over stdin.
# Globals:
#   guest_sources, ssh_key_path, host_key_path, ssh_user, ssh_port, idle_log,
#   idle_enable, timeout_seconds, bootstrap_version
# Outputs:
#   Shell assignments followed by the program. Never log the resulting stream.
: "${idle_log:?}" "${guest_sources:?}" "${ssh_key_path:?}" "${host_key_path:?}"
: "${ssh_user:?}" "${ssh_port:?}" "${idle_enable:?}" "${timeout_seconds:?}" "${bootstrap_version:?}"

# Encode each input separately so the guest needs no positional argument order.
# Arguments:
#   Variable name. Data comes from stdin and can contain shell metacharacters.
# Outputs:
#   A shell assignment with the base64-encoded input.
encode() {
  local encoded
  encoded=$(base64 | tr -d '\n')
  printf "%s='%s'\n" "$1" "$encoded"
}

for key in "$ssh_key_path.pub" "$host_key_path" "$host_key_path.pub"; do
  if [ ! -s "$key" ]; then
    echo "hexbox: missing $key. Refresh the builder keys before retrying." >&2
    exit 1
  fi
done

shared=("$guest_sources/layout.sh" "$guest_sources/install-file.sh" "$guest_sources/accounts.sh")
cat "${shared[@]}"
encode auth_key_b64 < "$ssh_key_path.pub"
encode host_key_b64 < "$host_key_path"
encode host_key_pub_b64 < "$host_key_path.pub"
encode watchdog_b64 < "$guest_sources/idle-watchdog.sh"
{
  echo '#!/bin/sh'
  printf '%s' "$idle_log" | encode idle_log_b64
  cat "${shared[@]}" "$guest_sources/prepare-runtime.sh"
} | encode runtime_prepare_b64
printf '%s' "$ssh_user" | encode ssh_user_b64
printf 'ssh_port=%s\nidle_enable=%s\ntimeout_seconds=%s\nbootstrap_version=%s\n' \
  "$ssh_port" "$idle_enable" "$timeout_seconds" "$bootstrap_version"
cat "$guest_sources/bootstrap.sh"
