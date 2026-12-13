# shellcheck shell=bash disable=SC2154
# Print one stable state, or the backing container ID for this boot only.
# Arguments:
#   --instance [image] requires a running machine and optionally its creation tag.
if inspection=$("$timeout_bin" --foreground 5 "$container_bin" machine inspect "$machine_name" 2>&1); then
  # The filter uses jq variables supplied by --arg.
  # shellcheck disable=SC2016
  "$jq_bin" --slurp --exit-status --raw-output --arg mode "${1:-}" --arg name "$machine_name" --arg image "${2:-}" '
    select(length == 1) | .[0]
    | if type == "array" and length == 1 then .[0] else . end
    | if $mode == "--instance" then
        select(.id == $name and .status == "running")
        | select($image == "" or .image.reference == $image) | .containerId
        | select(type == "string" and startswith($name + "-") and test("^[A-Za-z0-9][A-Za-z0-9._-]+$"))
      else
        .status | select(. == "running" or . == "stopped")
      end
  ' <<< "$inspection"
else
  code=$?
  if [ "${1:-}" = --instance ]; then exit "$code"; fi
  case "$code:$inspection" in
    1:*"container machine with ID $machine_name not found"* | 1:*"container machine not found"* | \
      1:*"No such machine: $machine_name"* | 1:*"machine $machine_name does not exist"*)
      echo missing
      ;;
    *)
      printf '%s\n' "$inspection" >&2
      exit "$code"
      ;;
  esac
fi
