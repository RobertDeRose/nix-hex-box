# shellcheck shell=bash disable=SC2154
# Reconcile one machine under an exclusive lock. The Nix wrapper supplies paths,
# image identity and machine settings. Run with errexit and pipefail enabled.

# Restart the owner's runtime after a failed inspection or transition.
# Globals:
#   timeout_bin, container_bin
# Returns:
#   The exit status of system start.
restart_container_system() {
  "$timeout_bin" 60 "$container_bin" system stop > /dev/null 2>&1 || true
  "$timeout_bin" 60 "$container_bin" system start > /dev/null
}

# Wait for a confirmed stop before changing guest state.
# Globals:
#   machine_status, timeout_bin, container_bin, machine_name
# Returns:
#   1 if the machine never reports stopped.
stop_machine() {
  local attempt
  if [ "$("$machine_status")" = stopped ]; then
    return 0
  fi
  "$timeout_bin" 30 "$container_bin" machine stop "$machine_name" > /dev/null 2>&1 || true
  for ((attempt = 0; attempt < 30; attempt++)); do
    if [ "$("$machine_status")" = stopped ]; then
      return 0
    fi
    sleep 1
  done
  echo "hexbox: $machine_name did not stop" >&2
  return 1
}

# Probe guest liveness, booting it if needed. A stale running state can
# recover after a stop, even when the previous run timed out.
# Globals:
#   timeout_bin, container_bin, machine_name, machine_boot_retry_delay_seconds
# Returns:
#   1 if a stop fails or all three probes fail.
boot_machine() {
  local attempt output
  for ((attempt = 1; attempt <= 3; attempt++)); do
    if output=$("$timeout_bin" 60 "$container_bin" machine run --root -i -n "$machine_name" true < /dev/null 2>&1); then
      return 0
    fi
    if [ "$attempt" -lt 3 ]; then
      stop_machine || return 1
      sleep "${machine_boot_retry_delay_seconds:-2}"
    fi
  done
  printf 'hexbox: failed to boot %s\n%s\n' "$machine_name" "$output" >&2
  return 1
}

# Retry removal once. A timed-out request may have completed in the meantime.
# Globals:
#   timeout_bin, container_bin, machine_name, machine_status
# Returns:
#   0 only after a successful removal or confirmed absence.
remove_machine() {
  local attempt output state
  "$timeout_bin" 30 "$container_bin" machine stop "$machine_name" > /dev/null 2>&1 || true
  for attempt in 1 2; do
    if output=$("$timeout_bin" 60 "$container_bin" machine rm "$machine_name" 2>&1); then
      return 0
    fi
    if state=$("$machine_status") && [ "$state" = missing ]; then
      return 0
    fi
    printf 'hexbox: failed to remove %s\n%s\n' "$machine_name" "$output" >&2
    if [ "$attempt" = 1 ]; then
      restart_container_system || return 1
      state=$("$machine_status") || return 1
      if [ "$state" = missing ]; then
        return 0
      fi
    fi
  done
  return 1
}

# Resolve a replacement before touching the existing guest or its store.
# Globals:
#   container_bin, image_tag, image_containerfile, image_context
# Returns:
#   The status of the pull or local build, or 0 for a cached recipe.
prepare_image() {
  if [ -z "$image_containerfile" ]; then
    "$container_bin" image pull "$image_tag"
  elif ! "$container_bin" image inspect "$image_tag" > /dev/null 2>&1; then
    "$container_bin" build --pull --progress plain -f "$image_containerfile" -t "$image_tag" "$image_context"
  fi
}

# Use normal creation for Apple's first-boot user setup. Recover a late
# success by probing the guest. Never delete an unexpected partial machine.
# Globals:
#   timeout_bin, container_bin, image_tag, machine_name, machine_status,
#   machine_create_cpus, machine_create_memory, machine_create_home_mount
# Returns:
#   1 if the runtime cannot recover or creation does not converge.
create_machine() {
  local attempt output state
  for attempt in 1 2; do
    if output=$("$timeout_bin" 300 "$container_bin" machine create "$image_tag" \
      --name "$machine_name" --cpus "$machine_create_cpus" --memory "$machine_create_memory" \
      --home-mount "$machine_create_home_mount" 2>&1); then
      return 0
    fi
    printf 'hexbox: machine create failed for %s\n%s\n' "$machine_name" "$output" >&2
    if state=$("$machine_status") && [ "$state" != missing ]; then
      boot_machine
      return
    fi
    if [ "$attempt" = 1 ]; then
      restart_container_system || return 1
      state=$("$machine_status") || return 1
      if [ "$state" != missing ]; then
        boot_machine
        return
      fi
    fi
  done
  return 1
}

# Run a short script as guest root. Its arguments are fixed paths or hashes.
# Globals:
#   timeout_bin, container_bin, machine_name
# Arguments:
#   Positional parameters for the script on stdin.
guest_script() {
  "$timeout_bin" 60 "$container_bin" machine run --root -i -n "$machine_name" /bin/sh -s "$@"
}

# Read the active marker, waiting after bootstrap for init to publish it.
# Arguments:
#   Optional expected version. Without it, an absent marker means repair.
# Returns:
#   Nonzero for failed transport, failed reads or a missed deadline.
active_version() {
  guest_script /nix/var/hexbox/bootstrap-version "$@" << 'GUEST'
set -eu
remaining=30
while true; do
  version=
  if [ -e "$1" ]; then version=$(cat "$1"); fi
  if [ "$#" = 1 ]; then printf '%s\n' "$version"; exit 0; fi
  if [ "$version" = "$2" ]; then exit 0; fi
  if [ "$remaining" = 0 ]; then
    echo "hexbox: guest did not activate the requested bootstrap version" >&2
    exit 1
  fi
  remaining=$((remaining - 1))
  sleep 1
done
GUEST
}

# Bootstrap uses machine run, which boots the previous init and watchdog.
# Stop again so the next boot loads the new guest configuration.
# Globals:
#   bootstrap_machine
# Returns:
#   Exits on any failed transition.
bootstrap_and_boot() {
  stop_machine
  "$bootstrap_machine"
  stop_machine
  boot_machine
  active_version "$bootstrap_version"
}

# Accept an older unnamed hash only when it matches the requested image.
# Unknown records must never authorize deletion, even via an SSH probe.
# Globals:
#   machine_generation, machine_name
# Outputs:
#   Prints keep, migrate or replace.
# Returns:
#   1 for missing, unreadable, malformed or foreign records.
generation_action() {
  local record
  if [ -f machine-generation ] && record=$(cat machine-generation); then
    if [ "$record" = "$machine_generation $machine_name" ]; then
      echo keep
      return
    elif [ "$record" = "$machine_generation" ]; then
      echo migrate
      return
    elif [[ $record == *" "* && ${record%% *} =~ ^[0-9a-f]{64}$ ]] && [ "${record#* }" = "$machine_name" ]; then
      echo replace
      return
    fi
  fi
  echo "hexbox: cannot verify $machine_name. Restore its matching machine-generation file or explicitly run 'hb builder reset' to delete its store." >&2
  return 1
}

# Reconcile an existing guest or create a replacement under the lifecycle lock.
# Globals:
#   timeout_bin, container_bin, machine_status, machine_name, machine_generation,
#   bootstrap_version, machine_create_cpus, machine_create_memory, machine_create_home_mount
# Arguments:
#   start or reset. Only reset may discard a guest with an unknown record.
# Returns:
#   Exits on an uncertain inspection or failed transition.
reconcile_machine() {
  local state action current_version record_tmp
  if ! "$timeout_bin" 5 "$container_bin" system status > /dev/null 2>&1; then
    "$timeout_bin" 60 "$container_bin" system start --enable-kernel-install > /dev/null
  fi
  if ! state=$("$machine_status"); then
    echo "hexbox: machine state unavailable, restarting Apple container services" >&2
    restart_container_system
    state=$("$machine_status")
  fi

  if [ "$state" = missing ]; then
    action=create
  elif [ "$1" = reset ]; then
    action=replace
  else
    action=$(generation_action)
  fi
  if [ "$action" = create ] || [ "$action" = replace ]; then
    if [ -d machine-generation ]; then
      echo "hexbox: expected a file at $workdir/machine-generation" >&2
      return 1
    fi
    prepare_image
    if [ "$action" = replace ]; then
      echo "hexbox: replacing $machine_name and deleting its guest-local /nix store" >&2
      remove_machine
    fi
    # A partial replacement must not inherit authority from the old disk.
    rm -f machine-generation
    create_machine
    bootstrap_and_boot
  else
    "$timeout_bin" 5 "$container_bin" machine set -n "$machine_name" \
      cpus="$machine_create_cpus" memory="$machine_create_memory" home-mount="$machine_create_home_mount" > /dev/null
    boot_machine
    current_version=$(active_version)
    if [ "$current_version" != "$bootstrap_version" ]; then
      bootstrap_and_boot
    fi
  fi
  if [ "$action" != keep ]; then
    record_tmp=$(mktemp ./machine-generation.XXXXXXXX)
    printf '%s %s\n' "$machine_generation" "$machine_name" > "$record_tmp"
    mv -f "$record_tmp" machine-generation
  fi
}

mkdir -p "$workdir"
cd "$workdir" || exit 1
# Opening the file fails immediately on a bad directory. The OS releases the
# lock on exit, including interruption, without stale PID recovery.
exec 9> lifecycle.lock
"$flock_bin" -w 600 9
if [ "$(cat active-machine)" != "$machine_request" ]; then
  echo "hexbox: stale or missing active configuration. Retry with the currently installed hb." >&2
  exit 1
fi
reconcile_machine "$machine_action"
