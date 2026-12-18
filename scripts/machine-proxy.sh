# shellcheck shell=bash
# Connect OpenSSH to the guest as the account that owns the runtime.
: "${owner:?}" "${machine_name:?}" "${container_bin:?}" "${container_port:?}" "${timeout_bin:?}"
: "${machine_status:?}" "${start_container:?}" "${wait_script:?}"

# Forward the SSH byte stream, starting the machine only for ordinary connections.
# Globals:
#   container_bin, container_port, machine_name, machine_status, start_container,
#   timeout_bin, wait_script
# Arguments:
#   --probe restricts the connection to an already running instance.
run_proxy() {
  local instance target="TCP:127.0.0.1:$container_port"
  # machine run can boot a stopped guest. Probe only the running instance.
  if [ "${1:-}" = --probe ]; then
    instance=$("$machine_status" --instance) || exit 1
    exec "$container_bin" exec --user 0:0 -i "$instance" socat STDIO "$target"
  fi
  if ! "$start_container" > /dev/null; then
    echo "hexbox: failed to start builder machine; run 'hb builder repair' and inspect readiness logs" >&2
    exit 1
  fi
  if ! "$timeout_bin" -k 1 30 "$wait_script" 1 \
    "$timeout_bin" --foreground 5 "$container_bin" machine run --root -i -n "$machine_name" \
    socat - "$target,connect-timeout=5" < /dev/null > /dev/null 2>&1; then
    echo "hexbox: builder SSH did not become ready; run 'hb builder repair' and inspect readiness logs" >&2
    exit 1
  fi
  exec "$container_bin" machine run --root -i -n "$machine_name" socat STDIO "$target"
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
