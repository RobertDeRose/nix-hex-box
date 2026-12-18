# shellcheck shell=bash
# Resolve the configured Apple CLI for interactive and background callers.
# Globals:
#   owner, container_bin
: "${owner:?}" "${container_bin:?}"
fallback_path="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin"
search_path="$fallback_path:/Users/$owner/.local/share/mise/shims"

if [ "$(/usr/bin/id -u)" -eq 0 ] && [ "${container_bin#/}" = "$container_bin" ]; then
  # mise shims need the owner's HOME, so resolve the real binary as the owner.
  resolved=$(/usr/bin/sudo -n -u "$owner" -H /usr/bin/env PATH="$search_path" /bin/sh -c '
    cd / || exit 0
    bin=$(command -v "$1") || exit 0
    case "$bin" in
      */mise/shims/*) "$(/usr/bin/readlink -f "$bin")" which "$1" ;;
      *) printf "%s\n" "$bin" ;;
    esac
  ' sh "$container_bin") || resolved=
  container_bin=${resolved:-$container_bin}
  export PATH="$fallback_path"
else
  export PATH="$search_path"
fi

if ! command -v "$container_bin" > /dev/null 2>&1; then
  echo "hexbox: $container_bin not found on PATH. Install Apple container (Homebrew, mise, or https://github.com/apple/container/releases) or set services.container-builder.containerBinary." >&2
  exit 127
fi
exec "$container_bin" "$@"
