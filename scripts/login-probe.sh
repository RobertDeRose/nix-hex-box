# shellcheck shell=bash
# Test a single login through the probe-only proxy.
# Globals:
#   probe_config, host_alias
exec /usr/bin/ssh -F "${probe_config:?}" -o ConnectTimeout=2 "${host_alias:?}" true
