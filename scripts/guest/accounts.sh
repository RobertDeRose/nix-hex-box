# shellcheck shell=sh
# Support shadow-utils and BusyBox guests with the same account policy.

# Create a group if missing. Prefer GID 30000 for the build group.
# Arguments:
#   Group name and account type (login or build).
# Returns:
#   Nonzero if no available tool could create the group.
ensure_group() {
  if getent group "$1" > /dev/null 2>&1; then return 0; fi
  if command -v groupadd > /dev/null 2>&1; then
    if [ "$2" = build ]; then
      groupadd --system --gid 30000 "$1" 2> /dev/null || groupadd --system "$1"
    else
      groupadd "$1"
    fi
  elif command -v addgroup > /dev/null 2>&1; then
    if [ "$2" = build ]; then
      addgroup -S -g 30000 "$1" 2> /dev/null || addgroup -S "$1"
    else
      addgroup "$1"
    fi
  else
    echo "hexbox: cannot create missing group $1" >&2
    return 1
  fi
}

# Create an SSH login with a home, or a restricted build user without one.
# Arguments:
#   User, primary group and optional login shell.
# Returns:
#   Nonzero if no available tool could create the account.
ensure_user() {
  if id -u "$1" > /dev/null 2>&1; then return 0; fi
  if command -v useradd > /dev/null 2>&1; then
    if [ "$#" = 3 ]; then
      useradd -m -g "$2" -s "$3" "$1"
    else
      useradd --system --no-create-home -g "$2" -s /sbin/nologin "$1"
    fi
  elif command -v adduser > /dev/null 2>&1; then
    if [ "$#" = 3 ]; then
      adduser -D -G "$2" -s "$3" "$1"
    else
      adduser -S -D -H -G "$2" -s /sbin/nologin "$1"
    fi
  else
    echo "hexbox: cannot create missing user $1" >&2
    return 1
  fi
}
