# shellcheck shell=bash
# Reconcile the optional host DNS entry during activation or a host check.
# Globals:
#   container_bin, domain, loopback, expose
: "${container_bin:?}" "${domain:?}" "${loopback:?}" "${expose:?}"
if [ "$(/usr/bin/id -u)" -ne 0 ]; then
  echo "must run as root" >&2
  exit 1
fi

if "$container_bin" system dns list | /usr/bin/grep -Fx "$domain" > /dev/null; then
  if [ "$expose" = false ]; then
    echo "removing Apple container DNS entry for $domain" >&2
    "$container_bin" system dns delete "$domain"
  fi
elif [ "$expose" = true ]; then
  echo "creating Apple container DNS entry for $domain" >&2
  "$container_bin" system dns create "$domain" --localhost "$loopback"
fi
