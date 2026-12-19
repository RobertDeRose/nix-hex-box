# shellcheck shell=bash
# Bound the complete SSH login polling loop and record its outcome.
# Globals:
#   host_alias, timeout_seconds, interval_seconds, readiness_log, timeout_bin,
#   wait_script, login_probe
: "${host_alias:?}" "${timeout_seconds:?}" "${interval_seconds:?}" "${readiness_log:?}"
: "${timeout_bin:?}" "${wait_script:?}" "${login_probe:?}"
echo "[$(/bin/date)] waiting for SSH readiness on $host_alias" >> "$readiness_log"
if "$timeout_bin" -k 1 "$timeout_seconds" "$wait_script" "$interval_seconds" \
  "$login_probe" > /dev/null 2>&1; then
  echo "[$(/bin/date)] SSH is ready on $host_alias" >> "$readiness_log"
  exit 0
fi
echo "[$(/bin/date)] timed out waiting for SSH readiness on $host_alias" >> "$readiness_log"
exit 1
