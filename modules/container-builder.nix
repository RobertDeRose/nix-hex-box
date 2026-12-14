{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.container-builder;
  runtimeVersions = import ./runtime-versions.nix;
  # Fail evaluation when a removed services.container-builder option is set.
  removedOption =
    path:
    mkRemovedOptionModule (
      [
        "services"
        "container-builder"
      ]
      ++ path
    );
  owner = cfg.user;

  workDir = cfg.workingDirectory;
  # The system-wide hb and its active lifecycle program switch together.
  runtimeDir = "/private/var/db/hexbox";
  # Run the user-installed container CLI. Search the caller's PATH first, then the
  # Homebrew, /usr/local, and runtime-user mise shim directories, because
  # background services may have a minimal PATH. Exit 127 if it is not found.
  containerCommand = pkgs.writeShellScript "hexbox-container" ''
    set -euo pipefail
    fallback_path="''${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin"
    search_path="$fallback_path:"${escapeShellArg "/Users/${owner}/.local/share/mise/shims"}
    container_bin=${escapeShellArg cfg.containerBinary}

    if [ "$(/usr/bin/id -u)" -eq 0 ] && [ "''${container_bin#/}" = "$container_bin" ]; then
      # mise shims need the owner's HOME, so resolve the real binary as the owner.
      resolved=$(/usr/bin/sudo -n -u ${escapeShellArg owner} -H /usr/bin/env PATH="$search_path" /bin/sh -c '
        cd / || exit 0
        bin=$(command -v "$1") || exit 0
        case "$bin" in
          */mise/shims/*) "$(/usr/bin/readlink -f "$bin")" which "$1" ;;
          *) printf "%s\n" "$bin" ;;
        esac
      ' sh "$container_bin") || resolved=
      container_bin=''${resolved:-$container_bin}
      export PATH="$fallback_path"
    else
      export PATH="$search_path"
    fi

    if ! command -v "$container_bin" >/dev/null 2>&1; then
      echo ${escapeShellArg "hexbox: `${cfg.containerBinary}` not found on PATH. Install Apple container (Homebrew, mise, or https://github.com/apple/container/releases) or set services.container-builder.containerBinary."} >&2
      exit 127
    fi
    exec "$container_bin" "$@"
  '';
  hostContainerInternalDomain = "host.container.internal";
  hostContainerInternalLoopback = "203.0.113.113";
  sshKeyPath = "${workDir}/builder_ed25519";
  hostKeyPath = "${workDir}/ssh_host_ed25519_key";
  knownHostsPath = "${workDir}/known_hosts";
  knownHostsAliases = concatStringsSep "," [
    cfg.hostAlias
    "nix-builder"
    machineName
    "[${cfg.hostAlias}]:${toString cfg.containerPort}"
    "[nix-builder]:${toString cfg.containerPort}"
    "[${machineName}]:${toString cfg.containerPort}"
  ];
  readinessLogPath = "${workDir}/hexbox-readiness.log";
  machineName = cfg.containerName;
  hasCustomImageContainerfile = cfg.imageContainerfile != null;
  # Guest setup changes restart the same disk. Include the scripts themselves
  # so changes to their behavior cannot leave an old watchdog installed.
  bootstrapVersion = builtins.hashString "sha256" (
    builtins.toJSON {
      inherit (cfg) sshUser containerPort idleShutdown;
      bootstrap = builtins.hashFile "sha256" ./../scripts/guest/bootstrap.sh;
      watchdog = builtins.hashFile "sha256" idleWatchdogScript;
      prepare = builtins.hashFile "sha256" runtimePrepareScript;
    }
  );
  image = import ./builder-image.nix cfg;
  customImageBuildContext =
    if cfg.imageBuildContext != null then cfg.imageBuildContext else "${workDir}/builder-image/context";
  remoteStore = "${cfg.protocol}://${cfg.hostAlias}";

  reconcileHostContainerInternalScript = pkgs.writeShellScript "hexbox-reconcile-host-container-internal" ''
    set -euo pipefail

    if [ "$(/usr/bin/id -u)" -ne 0 ]; then
      echo "must run as root" >&2
      exit 1
    fi

    if ${boolToString cfg.exposeHostContainerInternal}; then
      if ${escapeShellArg containerCommand} system dns list 2>/dev/null | /usr/bin/grep -qx ${escapeShellArg hostContainerInternalDomain}; then
        echo "Apple container DNS entry already present for ${hostContainerInternalDomain}" >&2
      else
        echo "creating Apple container DNS entry for ${hostContainerInternalDomain}" >&2
        ${escapeShellArg containerCommand} system dns create ${escapeShellArg hostContainerInternalDomain} --localhost ${escapeShellArg hostContainerInternalLoopback}
      fi
    elif ${escapeShellArg containerCommand} system dns list 2>/dev/null | /usr/bin/grep -qx ${escapeShellArg hostContainerInternalDomain}; then
      echo "removing Apple container DNS entry for ${hostContainerInternalDomain}" >&2
      ${escapeShellArg containerCommand} system dns delete ${escapeShellArg hostContainerInternalDomain}
    fi
  '';

  bootstrapKeysScript = pkgs.writeShellScript "hexbox-bootstrap-keys" ''
    set -euo pipefail

    workdir=${escapeShellArg workDir}
    known_hosts_path=${escapeShellArg knownHostsPath}
    mkdir -p "$workdir"

    if [ ! -f "$workdir/builder_ed25519" ]; then
      /usr/bin/ssh-keygen -t ed25519 -f "$workdir/builder_ed25519" -N "" -C ${escapeShellArg cfg.hostAlias}
    fi

    if [ ! -f "$workdir/ssh_host_ed25519_key" ]; then
      /usr/bin/ssh-keygen -t ed25519 -f "$workdir/ssh_host_ed25519_key" -N "" -C ${escapeShellArg "${machineName}-host"}
    fi

    for key in "$workdir/builder_ed25519" "$workdir/ssh_host_ed25519_key"; do
      if [ ! -s "$key.pub" ]; then
        public_key=$(/usr/bin/ssh-keygen -y -f "$key")
        printf '%s\n' "$public_key" > "$key.pub"
      fi
    done

    host_key=$(/usr/bin/cut -d ' ' -f 1-2 "$workdir/ssh_host_ed25519_key.pub")
    tmp=$(${pkgs.coreutils}/bin/mktemp "$known_hosts_path.XXXXXXXX")
    trap '/bin/rm -f "$tmp"' EXIT
    /usr/bin/printf '%s %s\n' ${escapeShellArg knownHostsAliases} "$host_key" > "$tmp"
    /bin/chmod 0644 "$tmp"
    ${pkgs.coreutils}/bin/mv -fT "$tmp" "$known_hosts_path"
  '';

  # Interpolate source paths directly so Nix retains each file in the closure.
  idleWatchdogScript = ./../scripts/guest/idle-watchdog.sh;
  runtimePrepareScript = ./../scripts/guest/prepare-runtime.sh;

  machineBootstrapScript = pkgs.writeShellScript "hexbox-bootstrap-machine" ''
    set -euo pipefail

    container_bin=${escapeShellArg containerCommand}
    machine_name=${escapeShellArg machineName}
    workdir=${escapeShellArg workDir}
    timeout_seconds=${escapeShellArg (toString cfg.idleShutdown.timeoutSeconds)}
    idle_enable=${boolToString cfg.idleShutdown.enable}
    machine_run_timeout_seconds=60
    /bin/mkdir -p "$workdir"
    cd "$workdir"

    if [ ! -f "$workdir/builder_ed25519.pub" ] || [ ! -f "$workdir/ssh_host_ed25519_key" ] || [ ! -f "$workdir/ssh_host_ed25519_key.pub" ]; then
      echo "container-builder keys missing in $workdir; run $workdir/bootstrap-keys.sh first" >&2
      exit 1
    fi

    if ! preflight_output=$({
      /usr/bin/printf '%s\n' \
        'command -v base64 >/dev/null 2>&1 || { echo "base64 is required inside the builder image for HexBox bootstrap" >&2; exit 1; }' \
        'command -v flock >/dev/null 2>&1 || { echo "flock is required inside the builder image for HexBox setup" >&2; exit 1; }' \
        'command -v socat >/dev/null 2>&1 || { echo "socat is required inside the builder image for HexBox SSH proxy" >&2; exit 1; }' \
        '[ -x /sbin/init ] || { echo "/sbin/init is required inside the builder image for HexBox boot" >&2; exit 1; }'
    } | ${pkgs.coreutils}/bin/timeout "$machine_run_timeout_seconds" "$container_bin" machine run --root -i -n "$machine_name" /bin/sh -s 2>&1); then
      echo "hexbox: failed to run bootstrap preflight in builder machine $machine_name" >&2
      echo "hexbox: container machine run output:" >&2
      printf '%s\n' "$preflight_output" >&2
      exit 1
    fi

    auth_key_b64=$(/usr/bin/base64 < "$workdir/builder_ed25519.pub" | /usr/bin/tr -d '\n')
    host_key_pub_b64=$(/usr/bin/base64 < "$workdir/ssh_host_ed25519_key.pub" | /usr/bin/tr -d '\n')
    watchdog_b64=$(/usr/bin/base64 < ${idleWatchdogScript} | /usr/bin/tr -d '\n')
    runtime_prepare_b64=$(/usr/bin/base64 < ${runtimePrepareScript} | /usr/bin/tr -d '\n')
    if ! host_key_output=$({
      /bin/cat <<'HOST_KEY_TRANSFER'
    set -eu
    mkdir -p /nix/var/hexbox
    base64 -d > /nix/var/hexbox/ssh_host_ed25519_key <<'HOST_KEY_PAYLOAD'
    HOST_KEY_TRANSFER
      /usr/bin/base64 < "$workdir/ssh_host_ed25519_key"
      /usr/bin/printf '\nHOST_KEY_PAYLOAD\n'
    } | ${pkgs.coreutils}/bin/timeout "$machine_run_timeout_seconds" "$container_bin" machine run --root -i -n "$machine_name" /bin/sh -s 2>&1); then
      echo "hexbox: failed to transfer builder SSH host key into $machine_name" >&2
      echo "hexbox: container machine run output:" >&2
      printf '%s\n' "$host_key_output" >&2
      exit 1
    fi

    if ! bootstrap_output=$(${pkgs.coreutils}/bin/timeout "$machine_run_timeout_seconds" "$container_bin" machine run --root -i -n "$machine_name" \
      /bin/sh -s "$auth_key_b64" "$host_key_pub_b64" "$watchdog_b64" "$timeout_seconds" "$idle_enable" "$runtime_prepare_b64" \
      ${escapeShellArg cfg.sshUser} ${toString cfg.containerPort} ${escapeShellArg bootstrapVersion} \
      < ${./../scripts/guest/bootstrap.sh} 2>&1
    ); then
      echo "hexbox: failed to apply builder machine bootstrap to $machine_name" >&2
      echo "hexbox: container machine run output:" >&2
      printf '%s\n' "$bootstrap_output" >&2
      exit 1
    fi
  '';

  machineCommands = ''
    container_bin=${escapeShellArg containerCommand}
    machine_name=${escapeShellArg machineName}
    timeout_bin=${pkgs.coreutils}/bin/timeout
  '';
  machineStatusScript = pkgs.writeShellScript "hexbox-machine-status" ''
    set -euo pipefail
    ${machineCommands}
    jq_bin=${pkgs.jq}/bin/jq
    ${builtins.readFile ./../scripts/machine-status.sh}
  '';

  asOwner = ''
    if [ "$(/usr/bin/id -un)" != ${escapeShellArg owner} ]; then
      exec /usr/bin/sudo -n -u ${escapeShellArg owner} -H /usr/bin/env PATH="$PATH" "$0"
    fi
  '';
  # The store path covers all lifecycle settings. A retained CLI must match
  # the activated program even when it acquires the lock after a switch.
  machineScript = pkgs.writeShellScript "hexbox-machine" ''
    set -euo pipefail
    ${machineCommands}
    machine_request=$0
    machine_action=$1
    machine_status=${machineStatusScript}
    flock_bin=${pkgs.flock}/bin/flock
    runtime_dir=${escapeShellArg runtimeDir}
    workdir=${escapeShellArg workDir}
    image_tag=${escapeShellArg image.reference}
    image_containerfile=${escapeShellArg image.containerfile}
    image_context=${escapeShellArg customImageBuildContext}
    bootstrap_machine=${machineBootstrapScript}
    bootstrap_version=${bootstrapVersion}
    machine_generation=${image.generation}
    machine_create_cpus=${toString cfg.cpus}
    machine_create_memory=${escapeShellArg cfg.memory}
    machine_create_home_mount=${escapeShellArg cfg.homeMount}
    ${builtins.readFile ./../scripts/container-machine-lifecycle.sh}
  '';
  mkMachineScript =
    action:
    pkgs.writeShellScript "hexbox-${action}-machine" ''
      set -euo pipefail
      ${asOwner}
      exec ${machineScript} ${action}
    '';
  startScript = mkMachineScript "start";
  resetScript = mkMachineScript "reset";

  stopScript = pkgs.writeShellScript "hexbox-stop-machine" ''
    set -euo pipefail
    ${asOwner}
    exec ${pkgs.coreutils}/bin/timeout 30 ${escapeShellArg containerCommand} machine stop ${escapeShellArg machineName}
  '';

  # Bound the entire polling loop, including a slow last probe or long sleep.
  waitScript = pkgs.writeShellScript "hexbox-wait" (builtins.readFile ./../scripts/wait-for.sh);

  proxyScript = pkgs.writeShellScript "hexbox-machine-proxy" ''
    set -euo pipefail

    owner=${escapeShellArg owner}
    start_container=${escapeShellArg startScript}
    container_bin=${escapeShellArg containerCommand}
    machine_name=${escapeShellArg machineName}
    container_port=${escapeShellArg (toString cfg.containerPort)}

    run_proxy() {
      local instance target="TCP:127.0.0.1:$container_port"
      # machine run can boot a stopped guest. Probe only the running instance.
      if [ "''${1:-}" = --probe ]; then
        instance=$(${machineStatusScript} --instance) || exit 1
        exec "$container_bin" exec --user 0:0 -i "$instance" socat STDIO "$target"
      fi
      if ! "$start_container" >/dev/null; then
        echo "hexbox: failed to start builder machine; run 'hb builder repair' and inspect readiness logs" >&2
        exit 1
      fi
      if ! ${pkgs.coreutils}/bin/timeout -k 1 30 ${waitScript} 1 \
        ${pkgs.coreutils}/bin/timeout --foreground 5 "$container_bin" machine run --root -i -n "$machine_name" \
        socat - "$target,connect-timeout=5" </dev/null >/dev/null 2>&1; then
        echo "hexbox: builder SSH did not become ready; run 'hb builder repair' and inspect readiness logs" >&2
        exit 1
      fi
      exec "$container_bin" machine run --root -i -n "$machine_name" socat STDIO "$target"
    }

    if [ "$(/usr/bin/id -un)" = "$owner" ]; then
      run_proxy "$@"
    fi

    if [ "$(/usr/bin/id -u)" = 0 ]; then
      owner_uid=$(/usr/bin/id -u "$owner")
      exec /bin/launchctl asuser "$owner_uid" /usr/bin/sudo -n -u "$owner" -H /usr/bin/env PATH="$PATH" "$0" "$@"
    fi

    echo "hexbox: proxy must run as $owner or root" >&2
    exit 1
  '';

  readinessScript = pkgs.writeShellScript "hexbox-readiness" ''
    set -euo pipefail

    host_alias=${escapeShellArg cfg.hostAlias}
    timeout_seconds=${escapeShellArg (toString cfg.readiness.timeoutSeconds)}
    interval_seconds=${escapeShellArg (toString cfg.readiness.intervalSeconds)}
    echo "[$(/bin/date)] waiting for SSH readiness on $host_alias" >> ${escapeShellArg readinessLogPath}
    if ${pkgs.coreutils}/bin/timeout -k 1 "$timeout_seconds" ${waitScript} "$interval_seconds" \
      /usr/bin/ssh -F ${probeSshConfig} -o ConnectTimeout=2 "$host_alias" true >/dev/null 2>&1; then
      echo "[$(/bin/date)] SSH is ready on $host_alias" >> ${escapeShellArg readinessLogPath}
      exit 0
    fi
    echo "[$(/bin/date)] timed out waiting for SSH readiness on $host_alias" >> ${escapeShellArg readinessLogPath}
    exit 1
  '';

  mkSshConfig =
    proxyCommand:
    pkgs.writeText "container-builder-ssh-config" ''
      Host nix-builder ${cfg.hostAlias}
        HostName ${machineName}
        User ${cfg.sshUser}
        Port ${toString cfg.containerPort}
        IdentityFile ${sshKeyPath}
        ProxyCommand ${proxyCommand}
        BatchMode yes
        StrictHostKeyChecking yes
        UserKnownHostsFile ${knownHostsPath}
        LogLevel ERROR
        ServerAliveInterval 15
        ServerAliveCountMax 4
    '';
  userSshConfig = mkSshConfig (escapeShellArg "${workDir}/proxy.sh");
  rootSshConfig = userSshConfig;
  probeSshConfig = mkSshConfig "${proxyScript} --probe";

  sshWrapperScript = pkgs.writeShellScript "container-builder-ssh-wrapper" ''
    exec ssh -F ${escapeShellArg "${workDir}/ssh_config"} "$@"
  '';

  helperScript = pkgs.writeShellScript "hb" ''
    set -euo pipefail

    export HB_HOST_ALIAS=${escapeShellArg cfg.hostAlias}
    export HB_SSH_CONFIG=${escapeShellArg "${workDir}/ssh_config_root"}
    export HB_PROBE_SSH_CONFIG=${probeSshConfig}
    export HB_CONTAINER_BIN=${escapeShellArg containerCommand}
    export HB_CONTAINER_TIMEOUT=${escapeShellArg "${pkgs.coreutils}/bin/timeout"}
    export HB_CONTAINER_NAME=${escapeShellArg machineName}
    export HB_RECONCILE_HOST_CONTAINER_INTERNAL=${escapeShellArg "${workDir}/reconcile-host-container-internal.sh"}
    export HB_READINESS_LOG=${escapeShellArg readinessLogPath}

    export HB_REMOTE_STORE=${escapeShellArg remoteStore}
    export HB_START_SCRIPT=${escapeShellArg startScript}
    export HB_MACHINE_STATUS=${machineStatusScript}
    export HB_RESET_SCRIPT=${escapeShellArg resetScript}
    export HB_READINESS_SCRIPT=${escapeShellArg readinessScript}
    export HB_EXPOSE_HOST_CONTAINER_INTERNAL=${boolToString cfg.exposeHostContainerInternal}

    exec ${pkgs.bash}/bin/bash ${./../assets/hb.sh} "$@"
  '';

  completionPackage = pkgs.stdenvNoCC.mkDerivation {
    pname = "hb-completions";
    version = "1";
    dontUnpack = true;
    nativeBuildInputs = [
      pkgs.installShellFiles
    ];
    installPhase = ''
      runHook preInstall
      installShellCompletion \
        --bash --name hb ${./../assets/completions/hb.bash} \
        --zsh --name _hb ${./../assets/completions/hb.zsh} \
        --fish --name hb.fish ${./../assets/completions/hb.fish}
      runHook postInstall
    '';
  };
in
{
  imports = [
    (removedOption [
      "installer"
    ] "HexBox no longer installs Apple container; install it yourself and keep it on PATH.")
    (removedOption [ "socktainer" ] "HexBox no longer manages Socktainer; run it separately.")
  ];

  options.services.container-builder = {
    enable = mkEnableOption "Apple container machine Linux remote builder";

    hostAlias = mkOption {
      type = types.str;
      default = "container-builder";
      description = "SSH host alias used by Nix for the remote builder.";
    };

    sshUser = mkOption {
      type = types.str;
      default = "builder";
      description = "User Nix connects to over SSH inside the container machine.";
    };

    workingDirectory = mkOption {
      type = types.str;
      default = "/Users/${owner}/.local/state/hb";
      description = "Dedicated directory for one machine's state, keys, scripts, image sources and logs. Use a separate directory for each containerName. Activation assigns the whole tree to the runtime owner.";
    };

    user = mkOption {
      type = types.str;
      default =
        if config.system.primaryUser == null then
          throw "Set services.container-builder.user or system.primaryUser to the macOS user who owns Apple container."
        else
          config.system.primaryUser;
      defaultText = literalExpression "config.system.primaryUser";
      description = "Primary macOS user that owns the Apple container runtime and builder state directory.";
    };

    containerBinary = mkOption {
      type = types.str;
      default = "container";
      description = "Apple container CLI command resolved through PATH, or an explicit binary path.";
    };

    containerName = mkOption {
      type = types.str;
      default = "nix-builder";
      description = "Name of the Apple container machine used for Linux builds. Choose a new workingDirectory when changing this name.";
    };

    imageRepository = mkOption {
      type = types.str;
      default = runtimeVersions.builderImage.repository;
      description = "OCI repository or image name used for the Linux builder container machine image.";
    };

    nixVersion = mkOption {
      type = types.str;
      default = runtimeVersions.builderImage.version;
      description = "Published image tag or local image version. Change it when external build context contents change. Applying an image change requires an explicit hb builder reset, which deletes the guest store.";
    };

    imageContainerfile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = "Build a local image keyed by Containerfile contents, context path and image settings. Follow the reference image contract for init, SSH, the Nix daemon and bootstrap utilities. When null, use the published image.";
    };

    imageBuildContext = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Optional absolute host path to the build context for `imageContainerfile`. When null, use an empty generated context. Bump `nixVersion` after changing files in the context.";
    };

    cpus = mkOption {
      type = types.ints.positive;
      default = 4;
      description = "CPU count assigned to the container machine.";
    };

    memory = mkOption {
      type = types.str;
      default = "1G";
      description = "Memory value assigned to the container machine.";
    };

    homeMount = mkOption {
      type = types.enum [
        "none"
        "ro"
        "rw"
      ];
      default = "none";
      description = "Apple container machine home mount mode. The builder defaults to no host home mount.";
    };

    containerPort = mkOption {
      type = types.port;
      default = 22;
      description = "SSH port listened to inside the container machine.";
    };

    exposeHostContainerInternal = mkOption {
      type = types.bool;
      default = true;
      description = "Expose `host.container.internal` to Apple containers by ensuring the `container system dns` entry exists during activation.";
    };

    systems = mkOption {
      type = types.listOf types.str;
      default = [ "aarch64-linux" ];
      description = "Systems this remote builder can execute.";
    };

    supportedFeatures = mkOption {
      type = types.listOf types.str;
      default = [
        "benchmark"
        "big-parallel"
        "kvm"
        "nixos-test"
      ];
      description = "Nix builder features advertised for the container machine builder.";
    };

    mandatoryFeatures = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Nix builder features required for this builder to be selected.";
    };

    maxJobs = mkOption {
      type = types.ints.positive;
      default = 4;
      description = "Maximum concurrent jobs reported for this builder.";
    };

    speedFactor = mkOption {
      type = types.ints.positive;
      default = 1;
      description = "Relative builder speed used by Nix scheduling.";
    };

    protocol = mkOption {
      type = types.str;
      default = "ssh-ng";
      description = "Remote store protocol used by Nix to talk to the builder.";
    };

    readiness.timeoutSeconds = mkOption {
      type = types.ints.positive;
      default = 60;
      description = "Time budget for one SSH login check, including retries and sleeps. Reset runs one check and repair runs up to three. Machine starts and delays between checks are separate.";
    };

    readiness.intervalSeconds = mkOption {
      type = types.ints.positive;
      default = 1;
      description = "How often `hb builder repair` and `hb builder reset` retry the SSH login while waiting.";
    };

    idleShutdown.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Stop the builder machine automatically after a period with no SSH connections.";
    };

    idleShutdown.timeoutSeconds = mkOption {
      type = types.ints.positive;
      default = 300;
      description = "Approximate idle time before shutdown, counted in 30-second checks with no SSH connections.";
    };

    cli.completions.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Install opt-in bash, zsh, and fish completion files for `hb` into the standard Nix-managed shell completion directories.";
    };

  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64;
        message = "`services.container-builder` is currently only supported on aarch64-darwin.";
      }
      {
        assertion = cfg.imageBuildContext == null || cfg.imageContainerfile != null;
        message = "`services.container-builder.imageBuildContext` requires `services.container-builder.imageContainerfile`.";
      }
      {
        assertion = cfg.imageBuildContext == null || lib.hasPrefix "/" cfg.imageBuildContext;
        message = "`services.container-builder.imageBuildContext` must be an absolute host path string.";
      }
    ];

    environment.systemPackages = optional cfg.cli.completions.enable completionPackage;

    # nix-darwin switches /etc after extraActivation. Keep this route stable
    # while the transaction publishes the configuration it reads.
    environment.etc."ssh/ssh_config.d/201-container-builder.conf".text = ''
      Include ${runtimeDir}/ssh_config
    '';

    system.activationScripts.extraActivation.text = mkAfter ''
      /bin/rm -f /etc/ssh/ssh_config.d/201-container-builder-socat.conf
      stale_proxy_agent=${escapeShellArg "/Users/${owner}/Library/LaunchAgents/com.github.robertderose.hexbox-proxy.plist"}
      /bin/launchctl bootout "gui/$(/usr/bin/id -u ${escapeShellArg owner})" "$stale_proxy_agent" >/dev/null 2>&1 || true
      /bin/rm -f "$stale_proxy_agent"
      stale_machine_proxy_agent=${escapeShellArg "/Users/${owner}/Library/LaunchAgents/org.nixos.hexbox-machine-proxy.plist"}
      /bin/launchctl bootout "gui/$(/usr/bin/id -u ${escapeShellArg owner})" "$stale_machine_proxy_agent" >/dev/null 2>&1 || true
      /bin/rm -f "$stale_machine_proxy_agent"
      stale_socktainer_agent=${escapeShellArg "/Users/${owner}/Library/LaunchAgents/org.nixos.hexbox-socktainer.plist"}
      /bin/launchctl bootout "gui/$(/usr/bin/id -u ${escapeShellArg owner})" "$stale_socktainer_agent" >/dev/null 2>&1 || true
      /bin/rm -f "$stale_socktainer_agent"
      /bin/rm -f ${escapeShellArg "${workDir}/socktainer.sh"}

      # The apiserver runs in the owner's launchd session, which root cannot query.
      if ! ${containerCommand} --version >/dev/null; then
        echo "error: Apple container is not installed; skipping ${hostContainerInternalDomain} DNS reconciliation" >&2
      elif /usr/bin/sudo -n -u ${escapeShellArg owner} -H ${escapeShellArg containerCommand} system status >/dev/null 2>&1; then
        ${reconcileHostContainerInternalScript}
      else
        echo "warning: Apple container system is not running; skipping ${hostContainerInternalDomain} DNS reconciliation" >&2
      fi

      (
        set -e
        owner=${escapeShellArg owner}
        workdir=${escapeShellArg workDir}
        runtime_dir=${escapeShellArg runtimeDir}
        tools=${pkgs.coreutils}/bin
        # Keep the lock inode across switches. The runtime opens it read-only.
        if [ -L "$runtime_dir" ] || [ -L "$runtime_dir/lifecycle.lock" ]; then
          echo "hexbox: expected a system directory and regular lock in $runtime_dir" >&2
          exit 1
        fi
        "$tools/install" -d -m 0755 -o root -g wheel "$runtime_dir"
        exec 9>> "$runtime_dir/lifecycle.lock"
        /bin/chmod 0644 "$runtime_dir/lifecycle.lock"
        ${pkgs.flock}/bin/flock -w 600 9

        # Restored keys can belong to root. Keep the installed entry points
        # and active program together if refreshing the owner's state fails.
        "$tools/mkdir" -p "$workdir" /usr/local/bin
        state_path=$("$tools/realpath" "$workdir")
        if [[ "$state_path" == / || "$runtime_dir/" == "$state_path/"* ]]; then
          echo "hexbox: workingDirectory cannot contain $runtime_dir" >&2
          exit 1
        fi
        ${builtins.readFile ./../scripts/publish-builder.sh}
        prepare_state "$state_path" staff
        save_previous "$workdir/known_hosts"
        if ! /usr/bin/sudo -n -u "$owner" -H ${bootstrapKeysScript} >/dev/null; then
          echo "hexbox: could not refresh SSH keys and known_hosts in $workdir" >&2
          exit 1
        fi

        ${optionalString hasCustomImageContainerfile ''
          "$tools/mkdir" -p "$workdir/builder-image/context"
          publish 0644 ${escapeShellArg image.containerfile} "$workdir/builder-image/Containerfile"
        ''}
        publish 0644 /dev/null ${escapeShellArg readinessLogPath}
        publish 0755 ${bootstrapKeysScript} "$workdir/bootstrap-keys.sh"
        publish 0755 ${machineBootstrapScript} "$workdir/bootstrap-machine.sh"
        publish 0755 ${proxyScript} "$workdir/proxy.sh"
        publish 0755 ${startScript} "$workdir/start-container.sh"
        publish 0755 ${stopScript} "$workdir/stop-container.sh"
        publish 0755 ${resetScript} "$workdir/reset-container.sh"
        publish 0755 ${reconcileHostContainerInternalScript} "$workdir/reconcile-host-container-internal.sh"
        publish 0755 ${sshWrapperScript} "$workdir/ssh-wrapper.sh"
        publish 0644 ${userSshConfig} "$workdir/ssh_config"
        publish 0644 ${rootSshConfig} "$workdir/ssh_config_root"
        publish 0644 ${rootSshConfig} "$runtime_dir/ssh_config" root
        publish 0755 ${helperScript} /usr/local/bin/hb root
        publish 0644 ${pkgs.writeText "hexbox-active-machine" "${machineScript}"} "$runtime_dir/active-machine" root
      )
    '';

    nix.distributedBuilds = true;
    nix.settings.builders-use-substitutes = true;
    nix.buildMachines = [
      ({
        hostName = cfg.hostAlias;
        sshUser = cfg.sshUser;
        sshKey = sshKeyPath;
        inherit (cfg)
          mandatoryFeatures
          maxJobs
          protocol
          speedFactor
          supportedFeatures
          systems
          ;
      })
    ];
  };
}
