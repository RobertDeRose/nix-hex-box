# shellcheck shell=bash
# Publish one activation transaction with errexit enabled. Each backup stays
# on its destination filesystem so rollback is a rename under the same lock.
# Globals:
#   tools, owner, runtime_dir, workdir and flock_bin come from the module.
: "${tools:?}" "${owner:?}" "${runtime_dir:?}" "${workdir:?}" "${flock_bin:?}"
declare -a destinations stages
file_count=0
state_directory=
previous_mode=
ownership_log=

# Preserve access to an existing state tree if publication later fails.
# Globals:
#   tools, runtime_dir, owner. Records the old mode, directory and ownership log.
# Arguments:
#   Resolved state directory and group for the new runtime owner.
prepare_state() {
  previous_mode=$("$tools/stat" -c '%a' "$1")
  # Restored keys can have a different owner from their directory. Save both
  # fields with NUL delimiters so whitespace in a path survives rollback.
  ownership_log=$("$tools/mktemp" "$runtime_dir/ownership.XXXXXXXX")
  find "$1" -exec "$tools/stat" --printf='%u:%g\0%n\0' {} + > "$ownership_log"
  state_directory=$1
  "$tools/chown" -R "$owner:$2" "$1"
  "$tools/chmod" 0700 "$1"
}

# Remember an existing file or its absence before an atomic replacement.
# Globals:
#   tools, destinations, stages, file_count
# Arguments:
#   Absolute destination path.
save_previous() {
  local stage
  stage=$("$tools/mktemp" -d "$1.XXXXXXXX")
  if [ -e "$1" ] || [ -L "$1" ]; then
    if ! "$tools/ln" -PT "$1" "$stage/previous"; then
      "$tools/rmdir" "$stage"
      return 1
    fi
  fi
  destinations[file_count]=$1
  stages[file_count]=$stage
  file_count=$((file_count + 1))
}

# Replace one entry point while retaining its predecessor until activation ends.
# Globals:
#   tools, owner, stages, file_count
# Arguments:
#   Mode, source, destination and optional owner.
publish() {
  local next
  save_previous "$3"
  next=${stages[file_count - 1]}/next
  "$tools/install" -m "$1" -o "${4:-$owner}" "$2" "$next"
  "$tools/mv" -fT "$next" "$3"
}

# Undo a partial switch before releasing the lock. Retain a backup if its
# restoration fails so the operator can recover it.
# Globals:
#   tools, file_count, destinations, stages, state_directory, previous_mode, ownership_log
# Arguments:
#   Exit status of the activation subshell.
# shellcheck disable=SC2329 # The EXIT trap calls this function.
finish_publication() {
  local i path stage previous_owner
  # One failed cleanup must not prevent restoration of the other files.
  set +e
  for ((i = file_count - 1; i >= 0; i--)); do
    path=${destinations[i]}
    stage=${stages[i]}
    if [ "$1" -ne 0 ]; then
      if [ -e "$stage/previous" ] || [ -L "$stage/previous" ]; then
        if [ ! "$stage/previous" -ef "$path" ] && ! "$tools/mv" -fT "$stage/previous" "$path"; then
          echo "hexbox: could not restore $path. Backup retained in $stage" >&2
          continue
        fi
      else
        "$tools/rm" -f "$path"
      fi
    fi
    "$tools/rm" -f "$stage/previous" "$stage/next"
    "$tools/rmdir" "$stage"
  done
  if [ "$1" -ne 0 ] && [ -n "$state_directory" ]; then
    while IFS= read -r -d '' previous_owner && IFS= read -r -d '' path; do
      "$tools/chown" -h "$previous_owner" "$path" ||
        echo "hexbox: could not restore ownership of $path" >&2
    done < "$ownership_log"
    "$tools/chmod" "$previous_mode" "$state_directory" ||
      echo "hexbox: could not restore permissions on $state_directory" >&2
  fi
  if [ -n "$ownership_log" ]; then "$tools/rm" -f "$ownership_log"; fi
}
trap 'finish_publication "$?"' EXIT

# Hold the lifecycle lock through key refresh, publication and any rollback.
# Globals:
#   runtime_dir, workdir, tools, flock_bin
# Arguments:
#   Runtime group followed by the command to refresh keys as their owner.
# Returns:
#   Exits on invalid directories, lock timeout or key refresh failure.
begin_publication() {
  local state_path old group=$1
  shift
  if [ -L "$runtime_dir" ] || [ -L "$runtime_dir/lifecycle.lock" ]; then
    echo "hexbox: expected a system directory and regular lock in $runtime_dir" >&2
    exit 1
  fi
  "$tools/install" -d -m 0755 -o "$(id -u)" -g "$(id -g)" "$runtime_dir"
  exec 9>> "$runtime_dir/lifecycle.lock"
  "$tools/chmod" 0644 "$runtime_dir/lifecycle.lock"
  "$flock_bin" -w 600 9

  "$tools/mkdir" -p "$workdir"
  state_path=$("$tools/realpath" "$workdir")
  if [[ $state_path == / || "$runtime_dir/" == "$state_path/"* || "$state_path/" == "$runtime_dir/"* ]]; then
    echo "hexbox: workingDirectory and $runtime_dir must be separate directories" >&2
    exit 1
  fi
  prepare_state "$state_path" "$group"
  save_previous "$workdir/known_hosts"
  if ! "$@" > /dev/null; then
    echo "hexbox: could not refresh SSH keys and known_hosts in $workdir" >&2
    exit 1
  fi

  # Retire generated entry points in the same transaction as their replacements.
  for old in socktainer.sh bootstrap-machine.sh ssh-wrapper.sh ssh_config_root ssh_config proxy.sh reconcile-host-container-internal.sh; do
    if [ -f "$workdir/$old" ]; then
      save_previous "$workdir/$old"
      "$tools/rm" -f "$workdir/$old"
    fi
  done
}
