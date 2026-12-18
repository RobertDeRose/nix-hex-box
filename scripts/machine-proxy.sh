# shellcheck shell=bash
# Connect OpenSSH to the guest as the account that owns the runtime.
# Globals:
#   owner, machine_name, container_bin, container_port, timeout_bin, runtime_lib,
#   machine_status, start_container, wait_script
: "${owner:?}" "${machine_name:?}" "${container_bin:?}" "${container_port:?}" "${timeout_bin:?}"
: "${machine_status:?}" "${start_container:?}" "${wait_script:?}"

# shellcheck source=/dev/null
source "${runtime_lib:?}"
: "${run_cmd:?}" "${exec_cmd:?}" "${probe_seconds:?}"
proxy_wait_seconds=30

# Forward the SSH byte stream, starting the machine only for ordinary connections.
# Globals:
#   container_port, machine_status, start_container, timeout_bin, wait_script,
#   run_cmd, exec_cmd, probe_seconds, proxy_wait_seconds
# Arguments:
#   --probe restricts the connection to an already running instance.
# Returns:
#   Exits on startup or readiness failure. Otherwise execs the SSH transport.
run_proxy() {
  local instance target="TCP:127.0.0.1:$container_port"
  # machine run can boot a stopped guest. Probe only the running instance.
  if [ "${1:-}" = --probe ]; then
    instance=$("$machine_status" --instance) || exit 1
    exec "${exec_cmd[@]}" -i "$instance" socat STDIO "$target"
  fi
  if ! "$start_container" > /dev/null; then
    echo "hexbox: failed to start builder machine; run 'hb builder repair' and inspect readiness logs" >&2
    exit 1
  fi
  if ! "$timeout_bin" -k 1 "$proxy_wait_seconds" "$wait_script" 1 \
    "$timeout_bin" --foreground "$probe_seconds" "${run_cmd[@]}" \
    socat - "$target,connect-timeout=$probe_seconds" < /dev/null > /dev/null 2>&1; then
    echo "hexbox: builder SSH did not become ready; run 'hb builder repair' and inspect readiness logs" >&2
    exit 1
  fi
  exec "${run_cmd[@]}" socat STDIO "$target"
}

if [ "$(/usr/bin/id -un)" = "$owner" ]; then
  run_proxy "$@"
fi

if [ "$(/usr/bin/id -u)" = 0 ]; then
  owner_uid=$(/usr/bin/id -u "$owner")
  exec /bin/launchctl asuser "$owner_uid" /usr/bin/sudo -n -u "$owner" -H /usr/bin/env PATH="$PATH" "$0" "$@"
fi

echo "hexbox: proxy must run as $owner or root" >&2
exit 1
