# shellcheck shell=bash
# Shared Apple runtime commands. Machine run can boot a stopped guest. Use
# exec with a verified instance ID for operations that must never start one.
# Globals:
#   container_bin, timeout_bin, machine_name
: "${container_bin:?}" "${timeout_bin:?}" "${machine_name:?}"

runtime_status() {
  "$timeout_bin" 5 "$container_bin" system status > /dev/null 2>&1
}

runtime_start() {
  "$timeout_bin" 60 "$container_bin" system start --enable-kernel-install
}

# Run a guest command with the caller's input and deadline.
# Arguments:
#   Timeout in seconds followed by the command and its arguments.
machine_run() {
  local seconds=$1
  shift
  "$timeout_bin" "$seconds" "$container_bin" machine run --root -i -n "$machine_name" "$@"
}

# Target a running instance by ID, optionally passing -i before the ID for stdin.
machine_exec() {
  "$timeout_bin" 60 "$container_bin" exec --user 0:0 "$@"
}
