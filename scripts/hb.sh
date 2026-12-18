#!/usr/bin/env bash
# HexBox CLI source. Nix builds the parser and supplies the HB_* bindings.
# Help and completion discovery require no installed builder.
set -eo pipefail

# @describe Helper CLI for nix-hex-box container-builder operations
# @version @source@
# @meta binname hb
# @flag -h --help Show command help
# @flag -V --version Show the CLI source version

# Load the module's bindings only when a command needs them.
# Globals:
#   HB_HOST_ALIAS, HB_SSH_CONFIG, HB_PROBE_SSH_CONFIG, HB_CONTAINER_BIN,
#   HB_TIMEOUT_BIN, HB_CONTAINER_NAME, HB_RECONCILE_HOST_CONTAINER_INTERNAL,
#   HB_READINESS_LOG, HB_REMOTE_STORE, HB_START_SCRIPT, HB_MACHINE_STATUS,
#   HB_RESET_SCRIPT, HB_READINESS_SCRIPT, HB_EXPOSE_HOST_CONTAINER_INTERNAL,
#   HB_SSH_BIN, HB_IDLE_LOG, HB_LOGIN_PROBE, HB_RUNTIME_LIB
# Returns:
#   Exits if any required binding is absent.
hb_init() {
  host_alias=${HB_HOST_ALIAS:?}
  ssh_config=${HB_SSH_CONFIG:?}
  probe_ssh_config=${HB_PROBE_SSH_CONFIG:?}
  container_bin=${HB_CONTAINER_BIN:?}
  timeout_bin=${HB_TIMEOUT_BIN:?}
  machine_name=${HB_CONTAINER_NAME:?}
  reconcile_host_container_internal=${HB_RECONCILE_HOST_CONTAINER_INTERNAL:?}
  readiness_log=${HB_READINESS_LOG:?}
  remote_store=${HB_REMOTE_STORE:?}
  start_script=${HB_START_SCRIPT:?}
  machine_status=${HB_MACHINE_STATUS:?}
  reset_script=${HB_RESET_SCRIPT:?}
  readiness_script=${HB_READINESS_SCRIPT:?}
  expose_host_container_internal=${HB_EXPOSE_HOST_CONTAINER_INTERNAL:?}
  ssh_bin=${HB_SSH_BIN:?}
  guest_ssh=("$ssh_bin" -F "$ssh_config" "$host_alias")
  idle_log=${HB_IDLE_LOG:?}
  login_probe=${HB_LOGIN_PROBE:?}
  # shellcheck source=/dev/null
  source "${HB_RUNTIME_LIB:?}"
  network_seconds=10
}

# Only a lone help flag belongs to hb. Pass flags such as "df -h" to SSH.
if [ "${1:-}" = builder ] && [ "${2:-}" = ssh ] && [ "$#" -eq 3 ]; then
  case "${3:-}" in
    -h | --help | -help) set -- builder help ssh ;;
  esac
fi

print_mark() {
  printf '%s %s\n' "$(status_icon "$1")" "$2"
}

print_error() {
  print_mark fail "$1" >&2
}

status_icon() {
  case "$1" in
    ok) printf '✅' ;;
    fail) printf '❌' ;;
    skip) printf '⚠️' ;;
    info) printf 'ℹ️' ;;
    pending) printf '⏳' ;;
  esac
}

print_heading() {
  printf '%s %s\n' "$1" "$2"
}

print_state_row() {
  printf '%-18s %s %s\n' "$1" "$(status_icon "$2")" "$3"
}

inspect_container() {
  "$timeout_bin" 15 "$container_bin" machine inspect "$machine_name"
}

# Use the probe config so Nix cannot start a guest or apply pending changes.
# Globals:
#   probe_ssh_config, remote_store
# Arguments:
#   Maximum number of ping attempts.
# Returns:
#   The retry helper's status.
status_remote_store() {
  NIX_SSHOPTS="-F $probe_ssh_config" status_with_retries "$1" nix store ping --store "$remote_store"
}

# Retry quick failures one second apart, stopping on the first timeout.
# Globals:
#   timeout_bin
# Arguments:
#   Attempt count followed by a command and its arguments.
# Returns:
#   0 on success, 124 on timeout, or 1 when every attempt failed.
status_with_retries() {
  local remaining="$1"
  shift

  while [ "$remaining" -gt 0 ]; do
    if "$timeout_bin" -k 1 5 "$@" > /dev/null 2>&1; then
      return 0
    else
      case $? in
        124 | 137) return 124 ;;
      esac
    fi
    remaining=$((remaining - 1))
    if [ "$remaining" -gt 0 ]; then
      /bin/sleep 1
    fi
  done

  return 1
}

# Report each external TCP check independently of store health.
# Outputs:
#   One result per domain.
# Returns:
#   1 if any target is unreachable.
probe_common_external_domains() {
  local failed=0
  local domains
  local domain

  domains=(google.com github.com cache.nixos.org)
  for domain in "${domains[@]}"; do
    if probe_container_tcp_target "$domain" 443; then
      print_mark ok "Builder machine can reach $domain:443"
    else
      print_mark fail "Builder machine cannot reach $domain:443"
      failed=1
    fi
  done

  if [ "$failed" -ne 0 ]; then
    return 1
  fi
}

# Show a diagnostic result without conflating quick failures with timeouts.
# Arguments:
#   Label, success text, failure text and probe command with its arguments.
# Outputs:
#   A health row on stdout.
# Returns:
#   Nonzero when the row warrants a repair suggestion.
probe_row() {
  local label=$1 success=$2 failure=$3
  shift 3
  if "$@"; then
    print_state_row "$label" ok "$success"
    return 0
  elif [ "$?" -eq 124 ]; then
    print_state_row "$label" fail 'timed out'
  else
    if [ "$failure" = starting ]; then
      print_state_row "$label" pending "$failure"
    else
      print_state_row "$label" fail "$failure"
    fi
  fi
  return 1
}

# @cmd Builder operations (defaults to status)
builder() {
  builder::status
}

# Observe without starting the guest. The rows report health. A completed
# summary returns success even when a probe fails.
# @cmd Show builder status summary
builder::status() {
  hb_init
  local state needs_repair=0
  print_heading '🔨' 'Builder status'
  if runtime_status; then
    print_state_row 'container system' ok running
  else
    print_state_row 'container system' fail 'not running'
    needs_repair=1
  fi
  state=$("$machine_status") || state=unknown
  case "$state" in
    running) print_state_row 'builder machine' ok "$state" ;;
    stopped) print_state_row 'builder machine' pending "$state" ;;
    *)
      print_state_row 'builder machine' fail "$state"
      needs_repair=1
      ;;
  esac
  if [ "$state" = running ]; then
    probe_row 'ssh handshake' ready starting status_with_retries 3 "$login_probe" || needs_repair=1
    probe_row 'remote store' reachable starting status_remote_store 3 || needs_repair=1
  else
    print_state_row 'ssh handshake' skip 'not checked'
    print_state_row 'remote store' skip 'not checked'
  fi
  if [ "$needs_repair" = 1 ]; then
    print_mark info 'Run hb builder repair to recover the builder.'
  fi
}

# Stream a guest, host or boot log using the target's native reader.
# Globals:
#   guest_ssh, idle_log, readiness_log, container_bin, machine_name
# Arguments:
#   Target, follow flag (0 or 1), and validated line count.
show_logs() {
  local target="$1"
  local follow="$2"
  local lines="$3"
  local -a tail_args=(-n "$lines")
  if [ "$follow" -eq 1 ]; then tail_args+=(-f); fi

  case "$target" in
    idle) exec "${guest_ssh[@]}" tail "${tail_args[@]}" "$idle_log" ;;
    readiness)
      if [ ! -f "$readiness_log" ]; then
        print_error "Log file not found: $readiness_log"
        return 1
      fi
      exec /usr/bin/tail "${tail_args[@]}" "$readiness_log"
      ;;
    boot)
      local -a args=(machine logs --boot -n "$lines")
      if [ "$follow" -eq 1 ]; then
        args+=(--follow)
      fi
      exec "$container_bin" "${args[@]}" "$machine_name"
      ;;
  esac
}

# Report invalid numeric arguments consistently before launching guest commands.
# Arguments:
#   Display name and value.
# Outputs:
#   A diagnostic on stderr for an invalid value.
# Returns:
#   2 for invalid input, otherwise 0.
require_number() {
  case "$2" in
    *[!0-9]* | '')
      print_error "$1 must be numeric: $2"
      return 2
      ;;
  esac
}

# @cmd Show builder logs
# @arg target![idle|readiness|boot] Log target
# @flag -f --follow Follow log output
# @option -n --lines <LINES> Number of lines to show
builder::logs() {
  hb_init
  local lines="${argc_lines:-100}"

  require_number Lines "$lines"
  show_logs "${argc_target:?}" "${argc_follow:-0}" "$lines"
}

# Build a fresh output directly in the configured remote store.
# Globals:
#   remote_store, guest_ssh, timeout_bin
# Outputs:
#   Test target and Nix output, with failures on stderr.
# Returns:
#   Nix's status, or 124 on timeout.
run_remote_build_smoke() {
  local expr
  local smoke_timeout_seconds=60
  local status
  local -a build_args

  # shellcheck disable=SC2016 # Nix supplies the output path in the build shell.
  expr='
    derivation {
      name = "hexbox-builder-smoke";
      system = "aarch64-linux";
      builder = "/bin/sh";
      nonce = "@NONCE@";
      args = [ "-c" "printf ok > \"$out\"" ];
    }
  '
  # A fresh derivation avoids a cache hit. Target this store directly so
  # another eligible remote builder cannot make a broken HexBox pass.
  expr=${expr/@NONCE@/$(/bin/date +%s)-$$}

  print_heading '🧪' "Remote build smoke test on $remote_store (aarch64-linux)"

  if [[ $remote_store == ssh://* ]]; then
    # Legacy stores cannot evaluate --expr. Share one deadline between the
    # protocol check and the guest build, passing the expression over stdin.
    # shellcheck disable=SC2016 # The caller and guest expand different arguments.
    build_args=(
      "$BASH" -ec 'nix store ping --store "$1" </dev/null; shift; exec "$@"'
      hb "$remote_store" "${guest_ssh[@]}"
      'nix build --builders "" --no-link --option substitute false --impure --expr "$(cat)"'
    )
  else
    build_args=(nix build --store "$remote_store" --builders "" --no-link
      --option substitute false --impure --expr "$expr")
  fi

  # Bound the entire Nix process group, including a stalled SSH proxy.
  if "$timeout_bin" -k 1 "$smoke_timeout_seconds" "${build_args[@]}" <<< "$expr"; then
    return 0
  else
    status=$?
  fi

  if [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then
    print_error "Remote build smoke test timed out after ${smoke_timeout_seconds}s"
    return 124
  fi

  return "$status"
}

# @cmd Run a simple remote build smoke test through the builder
builder::test() {
  hb_init
  run_remote_build_smoke
}

# Exit with status 1 after a failed repair.
# Arguments:
#   Optional next step to replace the default log advice.
# Outputs:
#   Recovery advice on stdout.
repair_failed() {
  local next_step="${1:-Check hb builder logs boot and hb builder logs readiness before resetting the builder.}"

  print_mark info "$next_step"
  exit 1
}

# Run one lifecycle request and one bounded readiness check. External
# connectivity is advisory. Failed startup, login or store access exits 1.
# @cmd Verify builder health and recover runtime if needed
builder::repair() {
  hb_init
  if ! "$start_script"; then
    repair_failed 'Check the startup error above before retrying. Reset deletes the guest store.'
  fi

  local state
  state=$("$machine_status") || state=unknown
  if [ "$state" != running ]; then
    print_mark fail "Builder machine state: $state"
    repair_failed
  fi
  print_mark ok 'Builder machine running'

  if "$readiness_script"; then
    print_mark ok 'SSH handshake succeeded'
  else
    print_mark fail 'SSH handshake failed'
    repair_failed
  fi

  if ! probe_common_external_domains; then
    print_mark info 'Some external checks failed. Check builder network or proxy settings.'
  fi

  probe_row 'remote store' reachable unreachable status_remote_store 1 || repair_failed

  print_mark info 'Run hb builder test to verify remote builds.'
}

# @cmd Destroy and recreate the builder machine
builder::reset() {
  hb_init
  "$reset_script"
  "$readiness_script"
  builder::status
}

# @cmd Run nix garbage collection inside the builder
builder::gc() {
  hb_init
  exec "${guest_ssh[@]}" 'nix-collect-garbage -d'
}

# @cmd Show raw container machine inspection data
builder::inspect() {
  hb_init
  print_heading '🔎' 'container machine inspect'
  inspect_container
}

# @cmd Open an SSH session to the builder
# @arg args~
builder::ssh() {
  hb_init
  exec "${guest_ssh[@]}" "$@"
}

# @cmd Run all diagnostics by default, or select a single check
doctor() {
  doctor::runtime
  printf '\n'
  doctor::dns
  printf '\n'
  if [ "$expose_host_container_internal" = true ]; then
    doctor::host
  else
    print_mark skip 'Host check skipped because host.container.internal is disabled'
  fi
}

# Resolve a hostname inside the selected machine. Return the lookup status.
probe_container_dns_name() {
  local host="$1"

  machine_run "$network_seconds" getent hosts "$host" < /dev/null > /dev/null 2>&1
}

# Check a host and port from the guest, bounding both connect and exec time.
probe_container_tcp_target() {
  local host="$1"
  local port="$2"

  machine_run "$network_seconds" socat - "TCP:$host:$port,connect-timeout=5" < /dev/null > /dev/null 2>&1
}

# @cmd Check and recover Apple container runtime
doctor::runtime() {
  hb_init
  print_heading '🩻' 'Runtime check'
  if ensure_runtime; then
    print_mark ok 'Apple container runtime is available'
  else
    print_error 'Apple container runtime recovery failed'
    return 1
  fi
}

# Recreate the host DNS record with the privileges required by Apple.
# Globals:
#   reconcile_host_container_internal
reconcile_host_dns() {
  if [ "$(/usr/bin/id -u)" -eq 0 ]; then
    "$reconcile_host_container_internal"
  else
    /usr/bin/sudo "$reconcile_host_container_internal"
  fi
}

# Retry one host check after reconciling the DNS entry.
# Arguments:
#   Probe command and arguments.
# Returns:
#   Nonzero if reconciliation or the second probe fails.
check_host_access() {
  if "$@"; then return 0; fi
  reconcile_host_dns || return 1
  "$@"
}

# @cmd Check container access to common external domains
doctor::dns() {
  hb_init

  print_heading '🌐' 'DNS check'

  "$start_script" > /dev/null

  if probe_common_external_domains; then
    return 0
  fi

  print_mark info 'Retrying external reachability checks.'
  ensure_runtime || return 1
  probe_common_external_domains
}

# @cmd Check container access to host.container.internal
# @arg port TCP port to probe on host.container.internal
doctor::host() {
  hb_init
  local port="${argc_port:-}"
  print_heading '🏠' 'Host reachability check'

  if [ "$expose_host_container_internal" != true ]; then
    print_error 'host.container.internal exposure is disabled in services.container-builder.exposeHostContainerInternal'
    return 1
  fi
  if [ -n "$port" ]; then require_number Port "$port"; fi

  "$start_script" > /dev/null
  if ! check_host_access probe_container_dns_name host.container.internal; then
    print_mark fail 'Builder cannot resolve host.container.internal'
    return 1
  fi
  print_mark ok 'Builder resolves host.container.internal'
  if [ -z "$port" ]; then
    return 0
  fi

  if ! check_host_access probe_container_tcp_target host.container.internal "$port"; then
    print_mark fail "Builder cannot reach host.container.internal:$port"
    return 1
  fi
  print_mark ok "Builder can reach host.container.internal:$port"
}

# argc treats groups as help topics. Both groups have a useful default.
if [ "$#" -eq 1 ]; then
  case "$1" in
    builder | doctor)
      "$1"
      exit $?
      ;;
  esac
fi
