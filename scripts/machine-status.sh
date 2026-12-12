# shellcheck shell=bash disable=SC2154
# Print one stable state for the CLI and lifecycle. Fail on ambiguous results.
if inspection=$("$timeout_bin" 5 "$container_bin" machine inspect "$machine_name" 2>&1); then
  "$jq_bin" --slurp --exit-status --raw-output '
    select(length == 1) | .[0]
    | if type == "array" and length == 1 then .[0] else . end
    | .status | select(. == "running" or . == "stopped")
  ' <<< "$inspection"
else
  code=$?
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
