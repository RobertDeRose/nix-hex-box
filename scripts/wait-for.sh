#!/usr/bin/env bash
# Retry a command until it succeeds. The caller bounds the entire loop.
# Arguments:
#   Pause in seconds, then the command and its arguments.
# Returns:
#   Zero after the first success. The outer timeout handles stalled children.
set -eu
interval=$1
shift
until "$@"; do
  sleep "$interval"
done
