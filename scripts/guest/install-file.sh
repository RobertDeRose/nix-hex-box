# shellcheck shell=sh
# Publish a complete file only if its producer succeeded. A subshell keeps
# the cleanup trap local to this write, including on an interrupted bootstrap.
# Arguments:
#   $1: Destination path.
#   $2: File mode.
#   Remaining arguments: Producer command and its arguments.
# Returns:
#   Nonzero if the producer or publication fails.
install_file() (
  dest=$1 mode=$2
  shift 2
  tmp=$(mktemp "$dest.XXXXXXXX")
  trap 'rm -f "$tmp"' EXIT
  "$@" > "$tmp" || exit $?
  chmod "$mode" "$tmp" || exit $?
  mv -f "$tmp" "$dest"
)
