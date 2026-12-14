# shellcheck shell=bash disable=SC2154
# Reconcile one machine under an exclusive lock. The Nix wrapper supplies paths,
# image identity and machine settings. Run with errexit and pipefail enabled.

# Restart the owner's runtime after a failed create or removal.
# Globals:
#   timeout_bin, container_bin
# Returns:
#   The exit status of system start.
restart_container_system() {
  "$timeout_bin" 60 "$container_bin" system stop > /dev/null 2>&1 || true
  "$timeout_bin" 60 "$container_bin" system start > /dev/null
}

# Stop the verified backing container and wait for the machine to stop.
# Globals:
#   machine_status, timeout_bin, container_bin, machine_name, disk_id
# Returns:
#   1 if ownership cannot be verified or the machine never reports stopped.
stop_machine() {
  local attempt instance
  if [ "$("$machine_status")" = stopped ]; then
    return 0
  fi
  # A failed liveness probe alone is not permission to stop a guest.
  verify_guest running "$disk_id" || return 1
  "$timeout_bin" 30 "$container_bin" stop "$instance" > /dev/null 2>&1 || true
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

# Only an explicit reset may remove a machine. The runtime deletes by name,
# so it cannot enforce an earlier identity check on the same disk.
# Globals:
#   timeout_bin, container_bin, machine_name, machine_status
# Returns:
#   0 only after a successful removal or confirmed absence.
remove_machine() {
  local attempt output state
  for attempt in 1 2; do
    echo "hexbox: replacing $machine_name and deleting its guest-local /nix store" >&2
    "$timeout_bin" 30 "$container_bin" machine stop "$machine_name" > /dev/null 2>&1 || true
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

# Retry only after confirmed absence. A failed create followed by an
# existing name cannot distinguish late success from another creator.
# Globals:
#   timeout_bin, container_bin, creation_tag, machine_name, machine_status,
#   machine_create_cpus, machine_create_memory, machine_create_home_mount
# Returns:
#   1 if the runtime cannot recover or creation does not converge.
create_machine() {
  local attempt output state
  for attempt in 1 2; do
    if output=$("$timeout_bin" 300 "$container_bin" machine create "$creation_tag" \
      --name "$machine_name" --cpus "$machine_create_cpus" --memory "$machine_create_memory" \
      --home-mount "$machine_create_home_mount" 2>&1); then
      return 0
    fi
    printf 'hexbox: machine create failed for %s\n%s\n' "$machine_name" "$output" >&2
    if [ "$attempt" = 1 ]; then
      state=$("$machine_status") || return 1
      [ "$state" = missing ] || return 1
      restart_container_system || return 1
      state=$("$machine_status") || return 1
      [ "$state" = missing ] || return 1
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

# Read the active marker. A matching policy from an earlier boot is still pending.
# Arguments:
#   --wait requires the new boot to publish. Otherwise a missing marker means repair.
# Returns:
#   Nonzero for failed transport, failed reads or a missed deadline.
active_version() {
  guest_script /nix/var/hexbox/bootstrap-version /proc/sys/kernel/random/boot_id "$bootstrap_version" "${1:-check}" << 'GUEST'
set -eu
boot_id=$(cat "$2")
test -n "$boot_id"
remaining=30
while true; do
  marker=
  if [ ! -e /nix/var/hexbox/setup-incomplete ] && [ -e "$1" ]; then marker=$(cat "$1"); fi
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
  active_version --wait
}

# Read identity from one backing container. Another client can start a stopped
# machine before inspection, so leave an unverified boot alone.
# Arguments:
#   Initial state and expected disk ID (empty for legacy migration).
# Outputs:
#   Sets instance in the caller for a targeted stop or legacy enrollment.
# Returns:
#   Nonzero on a missing marker, mismatch or failed inspection.
verify_guest() {
  local path=machine-id expected=$2 actual
  if [ -z "$expected" ]; then
    # Legacy host key comments also bind the disk to its original name.
    path=ssh_host_ed25519_key.pub
    expected=$(cut -d ' ' -f 1-2 ssh_host_ed25519_key.pub)
    [ -n "$expected" ] || return 1
    expected="$expected $machine_name-host"
  fi
  if [ "$1" = stopped ]; then
    guest_script < /dev/null || return 1
  fi
  instance=$("$machine_status" --instance) || return 1
  if actual=$("$timeout_bin" 60 "$container_bin" exec --user 0:0 "$instance" \
    /bin/cat "/nix/var/hexbox/$path" < /dev/null) && [ "$actual" = "$expected" ]; then
    return 0
  fi
  echo "hexbox: cannot verify disk identity for $machine_name. Check the machine name and state directory." >&2
  return 1
}

# Generate a new ID even if a custom image shipped with a disk marker.
new_disk_id() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
}

# Install the reserved ID only on the boot that proved ownership.
# Arguments:
#   Backing container ID and the random ID reserved for its disk.
enroll_disk() {
  [[ $2 =~ ^[0-9a-f]{32}$ ]] || return 1
  "$timeout_bin" 60 "$container_bin" exec --user 0:0 -i "$1" /bin/sh -s \
    /nix/var/hexbox/machine-id "$2" << 'GUEST'
set -eu
mkdir -p "${1%/*}"
printf '%s\n' "$2" > "$1.tmp"
mv -f "$1.tmp" "$1"
test "$(cat "$1")" = "$2"
GUEST
}

# Write one complete record. A pending record can only resume the same setup.
# Arguments:
#   Phase (pending, pending with a boot ID, or ready) and disk ID.
# Globals:
#   machine_generation, machine_name
write_record() {
  local tmp
  [[ $2 =~ ^[0-9a-f]{32}$ ]] || return 1
  tmp=$(mktemp ./machine-generation.XXXXXXXX) || return 1
  if ! printf '%s %s %s %s\n' "$1" "$2" "$machine_generation" "$machine_name" > "$tmp" ||
    ! mv -f "$tmp" machine-generation; then
    rm -f "$tmp"
    return 1
  fi
}

# Classify a record without authorizing any writes to the guest.
# Globals:
#   machine_generation, machine_name
# Outputs:
#   Sets action, disk_id and any enrollment boot ID in reconcile_machine.
# Returns:
#   Nonzero for missing, foreign, malformed or incompatible records.
read_record() {
  local record phase generation
  if [ -f machine-generation ] && record=$(cat machine-generation); then
    if [ "$record" = "$machine_generation" ] || [ "$record" = "$machine_generation $machine_name" ]; then
      action=migrate
      return
    fi
    read -r phase disk_id generation _ <<< "$record"
    if [[ $disk_id =~ ^[0-9a-f]{32}$ && $generation =~ ^[0-9a-f]{64}$ ]] &&
      [ "$record" = "$phase $disk_id $generation $machine_name" ]; then
      if [ "$generation" != "$machine_generation" ]; then
        echo "hexbox: image changed for $machine_name. Restore the previous image settings or run 'hb builder reset' to delete its guest store and apply the change." >&2
        return 1
      elif [ "$phase" = ready ]; then
        action=keep
        return
      elif [[ $phase == pending || $phase == pending:?* ]]; then
        action=resume
        if [[ $phase == pending:* ]]; then enrollment=${phase#pending:}; fi
        return
      fi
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
#   start or reset. Only reset may discard an existing guest.
# Returns:
#   Exits on an uncertain inspection or failed transition.
reconcile_machine() {
  local state action current_version='' disk_id='' instance='' enrollment=''
  if ! "$timeout_bin" 5 "$container_bin" system status > /dev/null 2>&1; then
    "$timeout_bin" 60 "$container_bin" system start --enable-kernel-install > /dev/null
  fi
  if ! state=$("$machine_status"); then
    sleep "${machine_inspection_retry_delay_seconds:-1}"
    if ! state=$("$machine_status"); then
      echo "hexbox: cannot inspect $machine_name. Check 'hb doctor runtime' before retrying." >&2
      return 1
    fi
  fi

  if [ "$state" = missing ] || [ "$1" = reset ]; then
    action=create
  else
    read_record
  fi

  if [ "$action" = create ]; then
    if [ -d machine-generation ]; then
      echo "hexbox: expected a file at $workdir/machine-generation" >&2
      return 1
    fi
    prepare_image
    # Apple create returns only the name. Its snapshot retains the image
    # reference, so a unique local tag binds the instance to this creation.
    disk_id=$(new_disk_id)
    creation_tag="localhost/hexbox-machine:$disk_id"
    "$container_bin" image tag "$image_tag" "$creation_tag" > /dev/null
    trap '"$timeout_bin" 30 "$container_bin" image delete "$creation_tag" > /dev/null || echo "hexbox: could not remove temporary tag $creation_tag" >&2' EXIT
    if [ "$1" = reset ] && [ "$state" != missing ]; then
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
    write_record "pending:$instance" "$disk_id" ||
      echo "hexbox: could not save boot identity, recovery will require the disk marker" >&2
    enroll_disk "$instance" "$disk_id"
  else
    if [ "$state" = running ] && [ "$action" = keep ]; then boot_machine; fi
    if [ -n "$enrollment" ] && [ "$state" = running ] && [ "$("$machine_status" --instance)" = "$enrollment" ]; then
      enroll_disk "$enrollment" "$disk_id"
    else
      verify_guest "$state" "$disk_id"
    fi
    if [ "$action" = migrate ]; then
      disk_id=$(new_disk_id)
      enroll_disk "$instance" "$disk_id"
    fi
    # Identity inspection boots a stopped guest. Restore its prior state so
    # machine set takes effect on the intended boot.
    if [ "$state" = stopped ]; then stop_machine; fi
    "$timeout_bin" 5 "$container_bin" machine set -n "$machine_name" \
      cpus="$machine_create_cpus" memory="$machine_create_memory" home-mount="$machine_create_home_mount" > /dev/null
    if [ "$action" != resume ]; then
      if [ "$state" = stopped ]; then boot_machine; fi
      current_version=$(active_version)
    fi
  fi
  if [ "$current_version" != "$bootstrap_version" ]; then
    # The previous init can publish the new policy before the final reboot.
    # Creation and resume already have a pending record with any boot proof.
    if [ "$action" = keep ] || [ "$action" = migrate ]; then
      write_record pending "$disk_id"
    fi
    bootstrap_and_boot
  elif [ "$action" = keep ]; then
    return 0
  fi
  write_record ready "$disk_id"
}

# Check the owner's active program before touching a possibly retired directory.
exec 9< "$runtime_dir/lifecycle.lock"
"$flock_bin" -w 600 9
if [ "$(cat "$runtime_dir/active-machine")" != "$machine_request" ]; then
  echo "hexbox: stale or missing active configuration. Retry with the currently installed hb." >&2
  exit 1
fi
cd "$workdir" || exit 1
reconcile_machine "$machine_action"
