# shellcheck shell=bash
# Reconcile one machine under an exclusive lock. The Nix wrapper supplies paths,
# image identity and machine settings. Run with errexit and pipefail enabled.
# Globals:
#   machine_request, machine_action, machine_name, machine_generation,
#   runtime_dir, workdir, flock_bin, machine_status, bootstrap_version,
#   container_bin, timeout_bin, runtime_lib, guest_sources, guest_payload,
#   host_key_path, image_tag, image_containerfile (empty for a registry image),
#   image_context, machine_create_cpus, machine_create_memory, machine_create_home_mount
: "${machine_request:?}" "${machine_action:?}" "${machine_name:?}" "${machine_generation:?}"
: "${runtime_dir:?}" "${workdir:?}" "${flock_bin:?}" "${machine_status:?}" "${bootstrap_version:?}"
: "${container_bin:?}" "${timeout_bin:?}" "${guest_payload:?}" "${image_tag:?}" "${image_containerfile?}"
: "${image_context?}" "${machine_create_cpus:?}" "${machine_create_memory:?}" "${machine_create_home_mount:?}"

# shellcheck source=/dev/null
source "${guest_sources:?}/layout.sh"
# shellcheck source=/dev/null
source "${runtime_lib:?}"
: "${command_seconds:?}"
: "${host_key_path:?}" "${legacy_host_public_key:?}" "${disk_marker:?}" "${active_marker:?}"

lock_seconds=600
create_seconds=300
stop_seconds=30
cleanup_seconds=30
settings_seconds=5
activation_seconds=30

# Stop the verified backing container and wait for the machine to stop.
# Globals:
#   machine_status, timeout_bin, container_bin, machine_name, stop_seconds
# Arguments:
#   Expected disk ID.
# Returns:
#   1 if ownership cannot be verified or the machine never reports stopped.
stop_machine() {
  local attempt instance
  if [ "$("$machine_status")" = stopped ]; then
    return 0
  fi
  # A failed liveness probe alone is not permission to stop a guest.
  instance=$(verify_disk "$1") || return 1
  "$timeout_bin" "$stop_seconds" "$container_bin" stop "$instance" > /dev/null 2>&1 || true
  for ((attempt = 0; attempt < stop_seconds; attempt++)); do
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
#   command_seconds, machine_name, machine_boot_retry_delay_seconds
# Arguments:
#   Disk ID to verify before stopping a stale boot.
# Returns:
#   1 if a stop fails or all three probes fail.
boot_machine() {
  local attempt output
  for ((attempt = 1; attempt <= 3; attempt++)); do
    if output=$(machine_run "$command_seconds" true < /dev/null 2>&1); then
      return 0
    fi
    if [ "$attempt" -lt 3 ]; then
      stop_machine "$1" || return 1
      sleep "${machine_boot_retry_delay_seconds:-2}"
    fi
  done
  printf 'hexbox: failed to boot %s\n%s\n' "$machine_name" "$output" >&2
  return 1
}

# Remove a machine during explicit reset. The runtime deletes by name, so
# it cannot enforce an earlier identity check on the same disk.
# Globals:
#   timeout_bin, container_bin, machine_name, machine_status, stop_seconds, command_seconds
# Returns:
#   0 only after a successful removal or confirmed absence.
remove_machine() {
  local attempt output state
  echo "hexbox: replacing $machine_name and deleting its guest-local /nix store" >&2
  "$timeout_bin" "$stop_seconds" "$container_bin" machine stop "$machine_name" > /dev/null 2>&1 || true
  for attempt in 1 2; do
    if output=$("$timeout_bin" "$command_seconds" "$container_bin" machine rm "$machine_name" 2>&1); then
      return 0
    fi
    # Removal may have finished after the timeout. Retry only a stopped machine.
    state=$("$machine_status") || break
    if [ "$state" = missing ]; then return 0; fi
    if [ "$state" != stopped ]; then break; fi
  done
  printf 'hexbox: failed to remove %s\n%s\n' "$machine_name" "$output" >&2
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
    "$container_bin" build --pull --progress plain -f "$image_containerfile" -t "$image_tag" "${image_context:?missing local build context}"
  fi
}

# Create one machine and report the runtime error without retrying.
# A timed-out creation can still finish before the next inspection.
# Globals:
#   timeout_bin, container_bin, creation_tag, machine_name, create_seconds,
#   machine_create_cpus, machine_create_memory, machine_create_home_mount
# Returns:
#   1 when creation fails or times out.
create_machine() {
  local output
  if ! output=$("$timeout_bin" "$create_seconds" "$container_bin" machine create "$creation_tag" \
    --name "$machine_name" --cpus "$machine_create_cpus" --memory "$machine_create_memory" \
    --home-mount "$machine_create_home_mount" 2>&1); then
    printf 'hexbox: machine create failed for %s\n%s\n' "$machine_name" "$output" >&2
    return 1
  fi
}

# Run a short script from stdin as guest root.
# Globals:
#   command_seconds
# Arguments:
#   Positional parameters for the script on stdin.
guest_script() {
  machine_run "$command_seconds" /bin/sh -s "$@"
}

# Check the applied policy against the current Linux boot ID.
# Globals:
#   bootstrap_version, active_marker, activation_seconds
# Arguments:
#   --wait requires the new boot to publish the requested version.
# Outputs:
#   A check prints the active version or nothing if setup is needed.
#   A successful wait is silent.
# Returns:
#   Nonzero for failed transport, failed reads or a missed deadline.
active_version() {
  guest_script "$active_marker" /proc/sys/kernel/random/boot_id "$bootstrap_version" "${1:-check}" "$activation_seconds" << 'GUEST'
set -eu
boot_id=$(cat "$2")
test -n "$boot_id"
remaining=$5
while true; do
  marker=
  if [ -e "$1" ]; then marker=$(cat "$1"); fi
  if [ "$marker" = "$3 $boot_id" ]; then
    if [ "$4" = check ]; then printf '%s\n' "$3"; fi
    exit 0
  fi
  if [ "$4" = check ] && [ "${marker%% *}" != "$3" ]; then exit 0; fi
  if [ "$remaining" = 0 ]; then
    echo "hexbox: guest did not activate the requested bootstrap version" >&2
    exit 1
  fi
  remaining=$((remaining - 1))
  sleep 1
done
GUEST
}

# Stop active workloads before rewriting configuration. Bootstrap boots the
# previous init, so stop it again before testing the new boot policy.
# Globals:
#   guest_payload
# Arguments:
#   Verified disk ID to retain across both stops.
# Returns:
#   Exits on any failed transition.
bootstrap_and_boot() {
  stop_machine "$1"
  "$guest_payload" | guest_script
  stop_machine "$1"
  boot_machine "$1"
  active_version --wait
}

# Read the disk identity from one running backing container.
# Another client can start it during inspection. Leave an unverified boot alone.
# Globals:
#   machine_name, machine_status, command_seconds, disk_marker,
#   host_key_path, legacy_host_public_key
# Arguments:
#   Expected disk ID (empty for legacy migration).
# Outputs:
#   Prints the verified backing container ID.
# Returns:
#   Nonzero on a missing marker, mismatch or failed inspection.
verify_disk() {
  local path=$disk_marker expected=$1 actual instance
  if [ -z "$expected" ]; then
    # Legacy host key comments also bind the disk to its original name.
    path=$legacy_host_public_key
    expected=$(cut -d ' ' -f 1-2 "$host_key_path.pub")
    [ -n "$expected" ] || return 1
    expected="$expected $machine_name-host"
  fi
  instance=$("$machine_status" --instance) || return 1
  if actual=$(machine_exec "$command_seconds" "$instance" \
    /bin/cat "$path" < /dev/null) && [ "$actual" = "$expected" ]; then
    printf '%s\n' "$instance"
    return 0
  fi
  echo "hexbox: cannot verify disk identity for $machine_name. Check the machine name and state directory." >&2
  return 1
}

# Generate a new ID even if a custom image shipped with a disk marker.
# Outputs:
#   A 32-character lowercase hexadecimal disk ID.
new_disk_id() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
}

# Validate the disk ID used by host records and guest enrollment.
# Arguments:
#   Candidate disk ID.
# Returns:
#   Zero for exactly 16 bytes in lowercase hexadecimal.
valid_disk_id() {
  [[ $1 =~ ^[0-9a-f]{32}$ ]]
}

# Install the reserved ID only on the boot that proved ownership.
# Globals:
#   command_seconds, disk_marker, guest_sources
# Arguments:
#   Backing container ID and the random ID reserved for its disk.
# Returns:
#   Nonzero if the marker could not be written and verified.
enroll_disk() {
  valid_disk_id "$2" || return 1
  {
    cat "$guest_sources/install-file.sh"
    cat << 'GUEST'
set -eu
mkdir -p "${1%/*}"
install_file "$1" 0644 printf '%s\n' "$2"
test "$(cat "$1")" = "$2"
GUEST
  } | machine_exec "$command_seconds" -i "$1" /bin/sh -s "$disk_marker" "$2"
}

# Replace the disk record atomically. Pending setup can resume with new settings.
# Globals:
#   machine_generation, machine_name
# Arguments:
#   Phase, disk ID and optional backing container ID for pending enrollment.
# Returns:
#   Nonzero if the ID is invalid or the record could not be replaced.
write_record() {
  local tmp
  valid_disk_id "$2" || return 1
  tmp=$(mktemp ./machine-generation.XXXXXXXX) || return 1
  if ! printf '%s %s %s %s%s\n' "$1" "$2" "$machine_generation" "$machine_name" "${3:+ $3}" > "$tmp" ||
    ! mv -f "$tmp" machine-generation; then
    rm -f "$tmp"
    return 1
  fi
}

# Load the disk record in its on-disk order. Missing and malformed records
# are distinct because only the former permits automatic creation.
# Globals:
#   machine_name, workdir. Sets phase, disk_id, generation and enrollment.
# Returns:
#   Nonzero if the record cannot be read or belongs to another machine.
read_record() {
  local record name generation_pattern='^[0-9a-f]{64}$'
  phase=absent
  disk_id=''
  generation=''
  enrollment=''
  if [ ! -e machine-generation ]; then return 0; fi
  if [ ! -f machine-generation ] || ! record=$(cat machine-generation); then
    echo "hexbox: cannot read $workdir/machine-generation" >&2
    return 1
  fi
  # Released builders wrote only a generation. Retire this migration when
  # upgrades from those builders no longer need to preserve their disks.
  if [[ $record =~ $generation_pattern ]]; then
    phase=legacy
    generation=$record
    return 0
  fi
  read -r phase disk_id generation name enrollment _ <<< "$record"
  if ! valid_disk_id "$disk_id" || ! [[ $generation =~ $generation_pattern ]] ||
    ! [[ $phase =~ ^(ready|pending)$ ]] || [ -z "$name" ] ||
    [ "$record" != "$phase $disk_id $generation $name${enrollment:+ $enrollment}" ] ||
    [[ $phase == ready && -n $enrollment ]]; then
    phase=invalid
    return 0
  fi
  if [ "$name" != "$machine_name" ]; then
    echo "hexbox: $workdir belongs to $name. Restore that containerName or choose a separate workingDirectory for $machine_name." >&2
    return 1
  fi
}

# Release the temporary image tag on every exit after tagging succeeds.
# Globals:
#   timeout_bin, container_bin, creation_tag, cleanup_seconds
# Outputs:
#   A warning on stderr if cleanup fails.
delete_creation_tag() {
  "$timeout_bin" "$cleanup_seconds" "$container_bin" image delete "$creation_tag" > /dev/null ||
    echo "hexbox: could not remove temporary tag $creation_tag" >&2
}

# Mark a pending setup ready only after a fresh boot confirms the policy.
# Arguments:
#   Reserved disk ID.
# Returns:
#   Nonzero if setup, reboot or record replacement fails.
finish_setup() {
  bootstrap_and_boot "$1"
  write_record ready "$1"
}

# Reserve and enroll a new disk. An existing machine implies explicit reset.
# Globals:
#   Sets creation_tag for the exit trap. Uses image_tag, machine_name,
#   container_bin, timeout_bin and machine_status.
# Arguments:
#   Inspected state before replacement.
# Returns:
#   Nonzero if replacement or enrollment cannot finish.
replace_machine() {
  local disk_id instance
  prepare_image
  # Apple create returns only the name. Its snapshot retains the image
  # reference, so a unique local tag binds the instance to this creation.
  disk_id=$(new_disk_id)
  creation_tag="localhost/hexbox-machine:$disk_id"
  "$container_bin" image tag "$image_tag" "$creation_tag" > /dev/null
  trap delete_creation_tag EXIT
  if [ "$1" != missing ]; then
    remove_machine
  fi
  # Reserve the ID before creation. A failed first write cannot strand a
  # new guest, and a pending ID can never authorize removal.
  write_record pending "$disk_id"
  if ! create_machine; then
    rm -f machine-generation
    return 1
  fi
  if ! instance=$("$machine_status" --instance "$creation_tag"); then
    echo "hexbox: cannot confirm newly created $machine_name. Refusing enrollment." >&2
    return 1
  fi
  # Keep the reservation if the additional boot proof cannot be saved.
  # Successful enrollment still makes the reserved ID verifiable.
  write_record pending "$disk_id" "$instance" ||
    echo "hexbox: could not save boot identity, recovery will require the disk marker" >&2
  enroll_disk "$instance" "$disk_id"
  finish_setup "$disk_id"
}

# Identify the current disk before changing its settings. Only the original
# creation boot may finish enrollment without an existing marker.
# Globals:
#   phase, enrollment, machine_status, command_seconds. Updates disk_id during migration.
# Arguments:
#   Machine state before inspection.
# Returns:
#   Nonzero if ownership or enrollment fails.
identify_disk() {
  local instance
  if [ "$1" = stopped ]; then
    # Boot once with the old settings to read the marker. Changing settings
    # or stopping the guest for a retry must wait for proof of ownership.
    machine_run "$command_seconds" true < /dev/null > /dev/null
  elif [ "$phase" = ready ]; then
    boot_machine "$disk_id"
  fi
  if [ -n "$enrollment" ] && [ "$1" = running ] && [ "$("$machine_status" --instance)" = "$enrollment" ]; then
    enroll_disk "$enrollment" "$disk_id"
    return
  fi
  instance=$(verify_disk "$disk_id")
  if [ "$phase" = legacy ]; then
    disk_id=$(new_disk_id)
    enroll_disk "$instance" "$disk_id"
  fi
}

# Reuse a verified disk or resume incomplete setup under the lifecycle lock.
# Globals:
#   phase, disk_id, generation, machine_generation, machine_name, bootstrap_version,
#   timeout_bin, container_bin, settings_seconds and the machine_create_* resource settings.
# Arguments:
#   Inspected machine state.
# Returns:
#   Nonzero on an image mismatch or a failed transition.
reuse_machine() {
  local state=$1 current_version
  if [ "$generation" != "$machine_generation" ]; then
    echo "hexbox: image changed for $machine_name. Restore the previous image settings or run 'hb builder reset' to delete its guest store and apply the change." >&2
    return 1
  fi
  identify_disk "$state"
  if [ "$state" = stopped ]; then stop_machine "$disk_id"; fi
  "$timeout_bin" "$settings_seconds" "$container_bin" machine set -n "$machine_name" \
    cpus="$machine_create_cpus" memory="$machine_create_memory" home-mount="$machine_create_home_mount" > /dev/null
  if [ "$phase" = pending ]; then
    finish_setup "$disk_id"
    return
  fi
  if [ "$state" = stopped ]; then boot_machine "$disk_id"; fi
  current_version=$(active_version)
  if [ "$current_version" != "$bootstrap_version" ]; then
    # The previous init can publish the new policy before the final reboot.
    write_record pending "$disk_id"
    finish_setup "$disk_id"
  elif [ "$phase" = legacy ]; then
    write_record ready "$disk_id"
  fi
}

# Dispatch one locked request. Only an explicit reset permits removal.
# Globals:
#   machine_name, machine_status, machine_inspection_retry_delay_seconds,
#   timeout_bin, container_bin
# Arguments:
#   start, stop or reset.
# Returns:
#   2 for an unknown request, otherwise the lifecycle operation status.
reconcile_machine() {
  local state phase disk_id generation enrollment
  read_record
  ensure_runtime
  if ! state=$("$machine_status"); then
    sleep "${machine_inspection_retry_delay_seconds:-1}"
    if ! state=$("$machine_status"); then
      echo "hexbox: cannot inspect $machine_name. Check 'hb doctor runtime' before retrying." >&2
      return 1
    fi
  fi

  if [ "$1" = reset ]; then
    replace_machine "$state"
  elif [ "$1" = stop ] && [ "$state" != running ]; then
    return 0
  elif [ "$1" = start ] && [ "$state" = missing ] && [ "$phase" != invalid ]; then
    replace_machine "$state"
  elif [ "$phase" = absent ] || [ "$phase" = invalid ]; then
    echo "hexbox: cannot verify $machine_name. Restore its matching machine-generation file or explicitly run 'hb builder reset' to delete its store." >&2
    return 1
  elif [ "$1" = stop ]; then
    stop_machine "$disk_id"
  elif [ "$1" = start ]; then
    reuse_machine "$state"
  else
    return 2
  fi
}

# Check the owner's active program before touching a possibly retired directory.
exec 9< "$runtime_dir/lifecycle.lock"
"$flock_bin" -w "$lock_seconds" 9
if [ "$(cat "$runtime_dir/active-machine")" != "$machine_request" ]; then
  echo "hexbox: stale or missing active configuration. Retry with the currently installed hb." >&2
  exit 1
fi
cd "$workdir" || exit 1
reconcile_machine "$machine_action"
