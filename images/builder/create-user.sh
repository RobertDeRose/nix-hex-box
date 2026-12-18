#!/bin/sh
# Apple machine creation supplies CONTAINER_USER, CONTAINER_UID and CONTAINER_GID.
# Map that account on first boot, reusing any group with the requested GID.
set -eu
group_name=$(getent group | awk -F: -v gid="$CONTAINER_GID" '$3 == gid { print $1; exit }')
if [ -z "$group_name" ]; then
  group_name="$CONTAINER_USER"
  addgroup -g "$CONTAINER_GID" "$group_name"
fi
if ! id "$CONTAINER_USER" > /dev/null 2>&1; then
  adduser -D -u "$CONTAINER_UID" -G "$group_name" -h "/home/$CONTAINER_USER" -s /bin/bash "$CONTAINER_USER"
  passwd -d "$CONTAINER_USER" > /dev/null 2>&1 || true
fi
