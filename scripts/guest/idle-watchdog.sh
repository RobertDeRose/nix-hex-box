#!/bin/sh
# Shut down the guest after consecutive samples with no SSH connections.
set -eu
# The bootstrap writes one Port directive before init starts the watchdog.
ssh_port=$(awk '$1 == "Port" { print $2; exit }' /etc/ssh/sshd_config)
: "${ssh_port:?missing SSH port}"
timeout_seconds=300
if [ -f /etc/hexbox/idle-timeout-seconds ]; then
  timeout_seconds=$(cat /etc/hexbox/idle-timeout-seconds)
fi
interval_seconds=30
idle_seconds=0
log_file=/var/log/hexbox-idle.log
touch "$log_file"
exec >> "$log_file" 2>&1
echo "[$(date)] idle watchdog started timeout=$timeout_seconds"

if ! command -v ss > /dev/null 2>&1; then
  echo "[$(date)] ss not found; idle watchdog disabled"
  exit 0
fi

while true; do
  sleep "$interval_seconds"
  if ! connections=$(ss -H -tn state established "( sport = :$ssh_port )"); then
    idle_seconds=0
    echo "[$(date)] socket check failed, restarting idle timer"
    continue
  fi
  if [ -n "$connections" ]; then
    idle_seconds=0
    echo "[$(date)] active ssh connection detected"
    continue
  fi
  idle_seconds=$((idle_seconds + interval_seconds))
  echo "[$(date)] idle=$idle_seconds"
  if [ "$idle_seconds" -ge "$timeout_seconds" ]; then
    echo "[$(date)] idle timeout reached; stopping machine"
    kill -TERM 1
    sleep 5
    kill -KILL 1 2> /dev/null || true
    exit 0
  fi
done
