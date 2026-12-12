#!/usr/bin/env bash
# The caller wraps the whole loop in timeout, including the last pause.
set -eu
interval=$1
shift
until "$@"; do
  sleep "$interval"
done
