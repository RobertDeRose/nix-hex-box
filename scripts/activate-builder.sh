# shellcheck shell=bash
# Retire obsolete launch agents and refresh host DNS when the service is available.
# Globals:
#   owner, container_bin, reconcile_host
: "${owner:?}" "${container_bin:?}" "${reconcile_host:?}"
/bin/rm -f /etc/ssh/ssh_config.d/201-container-builder-socat.conf
for label in com.github.robertderose.hexbox-proxy org.nixos.hexbox-machine-proxy org.nixos.hexbox-socktainer; do
  agent="/Users/$owner/Library/LaunchAgents/$label.plist"
  /bin/launchctl bootout "gui/$(/usr/bin/id -u "$owner")" "$agent" > /dev/null 2>&1 || true
  /bin/rm -f "$agent"
done

# Only the owner's launchd session can see the API server.
if ! "$container_bin" --version > /dev/null; then
  echo "error: Apple container is not installed; skipping host.container.internal DNS reconciliation" >&2
elif /usr/bin/sudo -n -u "$owner" -H "$container_bin" system status > /dev/null 2>&1; then
  "$reconcile_host"
else
  echo "warning: Apple container system is not running; skipping host.container.internal DNS reconciliation" >&2
fi
