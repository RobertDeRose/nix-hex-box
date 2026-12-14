#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2034,SC2154
set -eo pipefail

# @describe Helper CLI for nix-hex-box container-builder operations
# @meta binname hb

hb_env_loaded=0

# Load the HB_* settings exported by the module wrapper once; abort if any is unset.
hb_init() {
  if [ "$hb_env_loaded" -eq 1 ]; then
    return
  fi

  host_alias=${HB_HOST_ALIAS:?}
  ssh_config=${HB_SSH_CONFIG:?}
  probe_ssh_config=${HB_PROBE_SSH_CONFIG:?}
  container_bin=${HB_CONTAINER_BIN:?}
  container_timeout=${HB_CONTAINER_TIMEOUT:?}
  container_name=${HB_CONTAINER_NAME:?}
  reconcile_host_container_internal=${HB_RECONCILE_HOST_CONTAINER_INTERNAL:?}
  readiness_log=${HB_READINESS_LOG:?}
  remote_store=${HB_REMOTE_STORE:?}
  start_script=${HB_START_SCRIPT:?}
  machine_status=${HB_MACHINE_STATUS:?}
  reset_script=${HB_RESET_SCRIPT:?}
  readiness_script=${HB_READINESS_SCRIPT:?}
  expose_host_container_internal=${HB_EXPOSE_HOST_CONTAINER_INTERNAL:?}
  hb_env_loaded=1
}

if [ "$#" -eq 1 ]; then
  case "$1" in
    builder) set -- builder status ;;
  esac
fi

if [ "${1:-}" = builder ] && [ "${2:-}" = ssh ] && [ "$#" -eq 3 ]; then
  case "${3:-}" in
    -h | --help | -help)
      cat << 'EOF'
Open an SSH session to the builder

USAGE: hb builder ssh [ARGS]...

ARGS:
  [ARGS]...
EOF
      exit 0
      ;;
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

recover_container_system() {
  "$container_timeout" 60 "$container_bin" system start --enable-kernel-install
}

# Attempt runtime startup only if the status probe fails.
# Returns:
#   1 if recovery failed.
doctor_runtime_impl() {
  if status_system > /dev/null; then
    print_mark ok 'Apple container runtime is healthy'
    return 0
  fi

  print_mark fail 'Apple container runtime is unhealthy; attempting recovery'
  if recover_container_system; then
    print_mark ok 'Apple container runtime recovery succeeded'
    return 0
  fi

  print_mark fail 'Apple container runtime recovery failed'
  return 1
}

status_system() {
  "$container_timeout" 15 "$container_bin" system status --format json 2> /dev/null || return 1
}

inspect_container() {
  "$container_timeout" 15 "$container_bin" machine inspect "$container_name" 2> /dev/null || return 1
}

status_remote_store() {
  # Nix launches its own SSH client. The normal proxy can apply a pending update.
  NIX_SSHOPTS="-F $probe_ssh_config" status_with_retries "$1" nix store ping --store "$remote_store"
}

# Retry quick failures one second apart, stopping on the first timeout.
# Globals:
#   container_timeout
# Arguments:
#   Attempt count followed by a command and its arguments.
# Returns:
#   0 on success, 124 on timeout, or 1 when every attempt failed.
status_with_retries() {
  local remaining="$1"
  shift

  while [ "$remaining" -gt 0 ]; do
    if "$container_timeout" -k 1 5 "$@" > /dev/null 2>&1; then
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

# @cmd Builder operations
builder() {
  builder::status
}

# @cmd Show builder status summary
builder::status() {
  hb_init
  local system_kind=fail
  local system_text='not running'
  local machine_kind=fail
  local machine_text
  local ssh_kind=skip
  local ssh_text='not checked'
  local remote_kind=skip
  local remote_text='not checked'

  if status_system > /dev/null; then
    system_kind=ok
    system_text=running
  fi

  machine_text=$("$machine_status" 2> /dev/null) || machine_text=unknown
  case "$machine_text" in
    running) machine_kind=ok ;;
    stopped) machine_kind=pending ;;
  esac

  if [ "$machine_text" = running ]; then
    if status_with_retries 3 /usr/bin/ssh -F "$probe_ssh_config" -o ConnectTimeout=2 "$host_alias" true; then
      ssh_kind=ok
      ssh_text=ready
    elif [ "$?" -eq 124 ]; then
      ssh_kind=fail
      ssh_text='timed out'
    else
      ssh_kind=pending
      ssh_text=starting
    fi

    if status_remote_store 3; then
      remote_kind=ok
      remote_text=reachable
    elif [ "$?" -eq 124 ]; then
      remote_kind=fail
      remote_text='timed out'
    else
      remote_kind=pending
      remote_text=starting
    fi
  fi

  print_heading '🔨' 'Builder status'
  print_state_row 'container system' "$system_kind" "$system_text"
  print_state_row 'builder machine' "$machine_kind" "$machine_text"
  print_state_row 'ssh handshake' "$ssh_kind" "$ssh_text"
  print_state_row 'remote store' "$remote_kind" "$remote_text"

  if [ "$system_kind" = ok ] && [ "$machine_text" = stopped ]; then
    return 0
  fi
  if [ "$system_kind" != ok ] || [ "$ssh_kind" != ok ] || [ "$remote_kind" != ok ]; then
    print_mark info 'Run hb builder repair to recover the builder.'
  fi
}

# Stream a guest, host or boot log using the target's native reader.
# Arguments:
#   Target, follow flag (0 or 1), and validated line count.
# Globals:
#   ssh_config, host_alias, readiness_log, container_bin, container_name
show_logs() {
  local target="$1"
  local follow="$2"
  local lines="$3"
  local logfile

  case "$target" in
    idle)
      if [ "$follow" -eq 1 ]; then
        exec /usr/bin/ssh -F "$ssh_config" "$host_alias" "tail -n $lines -f /var/log/hexbox-idle.log"
      else
        exec /usr/bin/ssh -F "$ssh_config" "$host_alias" "tail -n $lines /var/log/hexbox-idle.log"
      fi
      ;;
    readiness) logfile="$readiness_log" ;;
    boot)
      local -a args=(machine logs --boot -n "$lines")
      if [ "$follow" -eq 1 ]; then
        args+=(--follow)
      fi
      exec "$container_bin" "${args[@]}" "$container_name"
      ;;
    *)
      print_error "Unknown log target: $target"
      exit 2
      ;;
  esac

  if [ ! -f "$logfile" ]; then
    print_error "Log file not found: $logfile"
    exit 1
  fi

  if [ "$follow" -eq 1 ]; then
    exec /usr/bin/tail -n "$lines" -f "$logfile"
  else
    print_heading '📜' "Builder logs: $target"
    exec /usr/bin/tail -n "$lines" "$logfile"
  fi
}

# @cmd Show builder logs
# @arg target![idle|readiness|boot] Log target
# @flag -f --follow Follow log output
# @option -n --lines <LINES> Number of lines to show
builder::logs() {
  hb_init
  local lines="${argc_lines:-100}"

  case "$lines" in
    *[!0-9]* | '')
      print_error "Lines must be numeric: $lines"
      exit 2
      ;;
  esac

  show_logs "$argc_target" "${argc_follow:-0}" "$lines"
}

# Build a fresh output directly in the configured remote store.
# Globals:
#   remote_store, ssh_config, host_alias
# Returns:
#   Nix's status, or 124 on timeout.
run_remote_build_smoke() {
  local expr
  local smoke_timeout_seconds=60
  local status
  local -a build_args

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
    build_args=(
      "$BASH" -ec 'nix store ping --store "$1" </dev/null; shift; exec "$@"'
      hb "$remote_store" ssh -F "$ssh_config" "$host_alias"
      'nix build --builders "" --no-link --option substitute false --impure --expr "$(cat)"'
    )
  else
    build_args=(nix build --store "$remote_store" --builders "" --no-link
      --option substitute false --impure --expr "$expr")
  fi

  # Bound the entire Nix process group, including a stalled SSH proxy.
  if /usr/bin/perl -e '
    my $timeout = shift @ARGV;
    my $pid = fork();
    die "failed to fork: $!\n" unless defined $pid;
    if ($pid == 0) {
      setpgrp(0, 0);
      exec @ARGV or die "failed to exec @ARGV: $!\n";
    }
    sub terminate_child {
      my ($signal, $exit_status) = @_;
      kill $signal, -$pid;
      select undef, undef, undef, 1;
      kill "KILL", -$pid;
      waitpid($pid, 0);
      exit $exit_status;
    }
    local $SIG{ALRM} = sub { terminate_child("TERM", 124) };
    local $SIG{INT} = sub { terminate_child("INT", 130) };
    local $SIG{TERM} = sub { terminate_child("TERM", 143) };
    local $SIG{HUP} = sub { terminate_child("HUP", 129) };
    alarm $timeout;
    waitpid($pid, 0);
    my $status = $?;
    alarm 0;
    exit 128 + ($status & 127) if $status & 127;
    exit $status >> 8;
  ' "$smoke_timeout_seconds" "${build_args[@]}" <<< "$expr"; then
    return 0
  else
    status=$?
  fi

  if [ "$status" -eq 124 ]; then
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

repair_failed() {
  local next_step="${1:-Check hb builder logs boot and hb builder logs readiness before resetting the builder.}"

  print_mark info "$next_step"
  exit 1
}

# @cmd Verify builder health and recover runtime if needed
builder::repair() {
  hb_init
  local readiness_attempt=1
  local readiness_ok=0

  if ! doctor_runtime_impl; then
    repair_failed 'Run hb doctor runtime to recover the Apple container runtime.'
  fi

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

  while [ "$readiness_attempt" -le 3 ]; do
    if "$readiness_script" > /dev/null 2>&1; then
      readiness_ok=1
      break
    fi

    readiness_attempt=$((readiness_attempt + 1))
    if [ "$readiness_attempt" -le 3 ]; then
      "$start_script" > /dev/null 2>&1 || true
      /bin/sleep 2
    fi
  done

  if [ "$readiness_ok" -eq 1 ]; then
    print_mark ok 'SSH handshake succeeded'
  else
    print_mark fail 'SSH handshake failed'
    repair_failed
  fi

  if ! probe_common_external_domains; then
    print_mark info 'Some external checks failed. Check builder network or proxy settings.'
  fi

  if status_remote_store 1; then
    print_mark ok 'Host can reach remote store'
  elif [ "$?" -eq 124 ]; then
    print_mark fail 'Remote store check timed out'
    repair_failed
  else
    print_mark fail 'Host cannot reach remote store'
    repair_failed
  fi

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
  exec /usr/bin/ssh -F "$ssh_config" "$host_alias" 'nix-collect-garbage -d'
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
  exec /usr/bin/ssh -F "$ssh_config" "$host_alias" "$@"
}

# @cmd Run runtime and connectivity diagnostics
doctor() {
  hb_init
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

probe_container_dns_name() {
  local host="$1"

  "$container_timeout" 10 "$container_bin" machine run --root -i -n "$container_name" getent hosts "$host" < /dev/null > /dev/null 2>&1
}

probe_container_tcp_target() {
  local host="$1"
  local port="$2"

  "$container_timeout" 10 "$container_bin" machine run --root -i -n "$container_name" socat - "TCP:$host:$port,connect-timeout=5" < /dev/null > /dev/null 2>&1
}

# @cmd Check and recover Apple container runtime
doctor::runtime() {
  hb_init
  print_heading '🩻' 'Runtime check'
  doctor_runtime_impl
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

# @cmd Check container access to common external domains
doctor::dns() {
  hb_init

  print_heading '🌐' 'DNS check'

  "$start_script" > /dev/null

  if probe_common_external_domains; then
    return 0
  fi

  print_mark fail 'Builder external reachability failed. Requesting runtime start and retrying.'
  if ! recover_container_system > /dev/null; then
    exit 1
  fi

  if ! probe_common_external_domains; then
    exit 1
  fi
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
  case "$port" in
    *[!0-9]*)
      print_error "Port must be numeric: $port"
      return 2
      ;;
  esac

  "$start_script" > /dev/null
  if ! probe_container_dns_name host.container.internal; then
    reconcile_host_dns
    if ! probe_container_dns_name host.container.internal; then
      print_mark fail 'Builder cannot resolve host.container.internal'
      return 1
    fi
  fi
  print_mark ok 'Builder resolves host.container.internal'
  if [ -z "$port" ]; then
    return 0
  fi

  if probe_container_tcp_target host.container.internal "$port"; then
    print_mark ok "Builder can reach host.container.internal:$port"
    exit 0
  fi

  reconcile_host_dns

  if probe_container_tcp_target host.container.internal "$port"; then
    print_mark ok "Builder can reach host.container.internal:$port"
  else
    print_mark fail "Builder cannot reach host.container.internal:$port"
    exit 1
  fi
}

if [ "$#" -eq 1 ] && [ "$1" = doctor ]; then
  doctor
  exit $?
fi
