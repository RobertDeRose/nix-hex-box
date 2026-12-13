# shellcheck shell=bash disable=SC2154
# Run in the activation subshell with errexit and the lifecycle lock held.
# Each backup stays on its destination filesystem so rollback is a rename.
declare -a destinations stages
file_count=0
state_directory=

# Preserve access to an existing state tree if publication later fails.
# Arguments:
#   Resolved state directory and group for the new runtime owner.
prepare_state() {
  previous_owner=$("$tools/stat" -c '%u:%g' "$1")
  previous_mode=$("$tools/stat" -c '%a' "$1")
  state_directory=$1
  "$tools/chown" -R "$owner:$2" "$1"
  "$tools/chmod" 0700 "$1"
}

# Remember an existing file or its absence before an atomic replacement.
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
# Arguments:
#   Exit status of the activation subshell.
finish_publication() {
  local i path stage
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
    "$tools/chown" -R "$previous_owner" "$state_directory" ||
      echo "hexbox: could not restore ownership of $state_directory" >&2
    "$tools/chmod" "$previous_mode" "$state_directory" ||
      echo "hexbox: could not restore permissions on $state_directory" >&2
  fi
}
trap 'finish_publication "$?"' EXIT
