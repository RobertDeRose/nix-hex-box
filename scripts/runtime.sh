# shellcheck shell=bash
# Bound lifecycle calls as process groups. Nested SSH probes stay in the
# caller's timeout group. The SSH data stream itself has no time limit.
# Globals:
#   container_bin, timeout_bin, machine_name
: "${container_bin:?}" "${timeout_bin:?}" "${machine_name:?}"
inspect_seconds=5
command_seconds=60
run_cmd=("$container_bin" machine run --root -i -n "$machine_name")
exec_cmd=("$container_bin" exec --user 0:0)

# Check the runtime without requesting startup.
# Globals:
#   timeout_bin, inspect_seconds, container_bin
# Returns:
#   The status command's exit code, including timeout.
runtime_status() {
  "$timeout_bin" "$inspect_seconds" "$container_bin" system status > /dev/null 2>&1
}

# Start the service only if the current check fails.
# Globals:
#   timeout_bin, command_seconds, container_bin
# Returns:
#   Zero when healthy or successfully started.
ensure_runtime() {
  runtime_status || "$timeout_bin" "$command_seconds" "$container_bin" system start --enable-kernel-install > /dev/null
}

# Run a command, booting the guest if needed.
# Globals:
#   timeout_bin, run_cmd
# Arguments:
#   Deadline in seconds, then the guest command and arguments.
# Returns:
#   The command status or a timeout.
machine_run() {
  local seconds=$1
  shift
  "$timeout_bin" "$seconds" "${run_cmd[@]}" "$@"
}

# Target a specific running instance without booting it.
# Globals:
#   timeout_bin, exec_cmd
# Arguments:
#   Deadline in seconds, optional -i for stdin, instance ID and guest command.
# Returns:
#   The command status or a timeout.
machine_exec() {
  local seconds=$1
  shift
  "$timeout_bin" "$seconds" "${exec_cmd[@]}" "$@"
}
