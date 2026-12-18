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
    owner=${escapeShellArg owner}
    container_bin=${escapeShellArg cfg.containerBinary}
    ${builtins.readFile ../scripts/container-command.sh}
  '';
  hostContainerInternalDomain = "host.container.internal";
  hostContainerInternalLoopback = "203.0.113.113";
  sshKeyPath = "${workDir}/builder_ed25519";
  hostKeyPath = "${workDir}/ssh_host_ed25519_key";
  knownHostsPath = "${workDir}/known_hosts";
  knownHostsAliases = concatStringsSep "," [
    machineName
    "[${machineName}]:${toString cfg.containerPort}"
  ];
  readinessLogPath = "${workDir}/hexbox-readiness.log";
  machineName = cfg.containerName;
  # Guest setup changes restart the same disk. Include the scripts themselves
  # so changes to their behavior cannot leave an old watchdog installed.
  bootstrapVersion = builtins.hashString "sha256" (
    builtins.toJSON {
      inherit (cfg) sshUser containerPort idleShutdown;
      inherit idleLog;
      payload = builtins.hashFile "sha256" guestPayload;
      scripts = builtins.path {
        path = guestSources;
        name = "hexbox-guest";
      };
    }
  );
  image = import ./builder-image.nix cfg;
  customImageBuildContext = if image.context != null then image.context else pkgs.emptyDirectory;
  remoteStore = "${cfg.protocol}://${cfg.hostAlias}";

  reconcileHostContainerInternalScript = pkgs.writeShellScript "hexbox-reconcile-host-container-internal" ''
    set -euo pipefail
    container_bin=${containerCommand}
    domain=${escapeShellArg hostContainerInternalDomain}
    loopback=${escapeShellArg hostContainerInternalLoopback}
    expose=${boolToString cfg.exposeHostContainerInternal}
    ${builtins.readFile ../scripts/host-dns.sh}
  '';

  bootstrapKeysScript = pkgs.writeShellScript "hexbox-bootstrap-keys" ''
    set -euo pipefail
    workdir=${escapeShellArg workDir}
    ssh_key_path=${escapeShellArg sshKeyPath}
    host_key_path=${escapeShellArg hostKeyPath}
    host_alias=${escapeShellArg cfg.hostAlias}
    machine_name=${escapeShellArg machineName}
    known_hosts_path=${escapeShellArg knownHostsPath}
    known_hosts_aliases=${escapeShellArg knownHostsAliases}
    tools=${pkgs.coreutils}/bin
    ${builtins.readFile ../scripts/bootstrap-keys.sh}
  '';

  idleLog = "/var/log/hexbox-idle.log";
  guestSources = ../scripts/guest;
  guestPayload = ../scripts/guest-payload.sh;
  payloadScript = pkgs.writeShellScript "hexbox-guest-payload" ''
    set -euo pipefail
    idle_log=${idleLog}
    guest_sources=${guestSources}
    ssh_key_path=${escapeShellArg sshKeyPath}
    host_key_path=${escapeShellArg hostKeyPath}
    ssh_user=${escapeShellArg cfg.sshUser}
    ssh_port=${toString cfg.containerPort}
    timeout_seconds=${toString cfg.idleShutdown.timeoutSeconds}
    idle_enable=${boolToString cfg.idleShutdown.enable}
    bootstrap_version=${bootstrapVersion}
    ${builtins.readFile guestPayload}
  '';

  machineCommands = ''
    runtime_lib=${../scripts/runtime.sh}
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
    guest_payload=${payloadScript}
    guest_sources=${guestSources}
    host_key_path=${escapeShellArg hostKeyPath}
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

  stopScript = mkMachineScript "stop";

  # Bound the entire polling loop, including a slow last probe or long sleep.
  waitScript = pkgs.writeShellScript "hexbox-wait" (builtins.readFile ./../scripts/wait-for.sh);

  proxyScript = pkgs.writeShellScript "hexbox-machine-proxy" ''
    set -euo pipefail
    ${machineCommands}
    owner=${escapeShellArg owner}
    start_container=${startScript}
    container_port=${toString cfg.containerPort}
    machine_status=${machineStatusScript}
    wait_script=${waitScript}
    ${builtins.readFile ../scripts/machine-proxy.sh}
  '';

  readinessScript = pkgs.writeShellScript "hexbox-readiness" ''
    set -euo pipefail
    host_alias=${escapeShellArg cfg.hostAlias}
    timeout_seconds=${toString cfg.readiness.timeoutSeconds}
    interval_seconds=${toString cfg.readiness.intervalSeconds}
    readiness_log=${escapeShellArg readinessLogPath}
    timeout_bin=${pkgs.coreutils}/bin/timeout
    wait_script=${waitScript}
    login_probe=${loginProbe}
    ${builtins.readFile ../scripts/readiness.sh}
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
  userSshConfig = mkSshConfig "${proxyScript}";
  probeSshConfig = mkSshConfig "${proxyScript} --probe";
  loginProbe = pkgs.writeShellScript "hexbox-login" ''
    set -euo pipefail
    probe_config=${probeSshConfig}
    host_alias=${escapeShellArg cfg.hostAlias}
    ${builtins.readFile ../scripts/login-probe.sh}
  '';

  # argc is a build dependency. The installed CLI needs only Bash.
  hb = pkgs.runCommand "hb.sh" { nativeBuildInputs = [ pkgs.argc ]; } ''
    bash ${../scripts/build-hb.sh} ${../scripts/hb.sh} "$out"
  '';

  helperScript = pkgs.writeShellScript "hb" ''
    set -euo pipefail

    export HB_HOST_ALIAS=${escapeShellArg cfg.hostAlias}
    export HB_SSH_CONFIG=${userSshConfig}
    export HB_PROBE_SSH_CONFIG=${probeSshConfig}
    export HB_CONTAINER_BIN=${escapeShellArg containerCommand}
    export HB_RUNTIME_LIB=${../scripts/runtime.sh}
    export HB_LOGIN_PROBE=${loginProbe}
    export HB_SSH_BIN=/usr/bin/ssh
    export HB_IDLE_LOG=${idleLog}
    export HB_TIMEOUT_BIN=${escapeShellArg "${pkgs.coreutils}/bin/timeout"}
    export HB_CONTAINER_NAME=${escapeShellArg machineName}
    export HB_RECONCILE_HOST_CONTAINER_INTERNAL=${reconcileHostContainerInternalScript}
    export HB_READINESS_LOG=${escapeShellArg readinessLogPath}

    export HB_REMOTE_STORE=${escapeShellArg remoteStore}
    export HB_START_SCRIPT=${escapeShellArg startScript}
    export HB_MACHINE_STATUS=${machineStatusScript}
    export HB_RESET_SCRIPT=${escapeShellArg resetScript}
    export HB_READINESS_SCRIPT=${escapeShellArg readinessScript}
    export HB_EXPOSE_HOST_CONTAINER_INTERNAL=${boolToString cfg.exposeHostContainerInternal}

    exec ${pkgs.bash}/bin/bash ${hb} "$@"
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
      type = types.nullOr types.path;
      default = null;
      description = "Build context for imageContainerfile. Nix directory paths track contents. For absolute host strings, bump nixVersion after edits. The reference recipe includes its scripts by default. Other recipes default to an empty context.";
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
      description = "Time budget for SSH login after repair or reset starts the machine. Includes retries and sleeps.";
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
    ];

    environment.systemPackages = optional cfg.cli.completions.enable completionPackage;

    # nix-darwin switches /etc after extraActivation. Keep this route stable
    # while the transaction publishes the configuration it reads.
    environment.etc."ssh/ssh_config.d/201-container-builder.conf".text = ''
      Include ${runtimeDir}/ssh_config
    '';

    system.activationScripts.extraActivation.text = mkAfter ''
      (
        set -euo pipefail
        owner=${escapeShellArg owner}
        workdir=${escapeShellArg workDir}
        runtime_dir=${escapeShellArg runtimeDir}
        tools=${pkgs.coreutils}/bin
        flock_bin=${pkgs.flock}/bin/flock
        container_bin=${containerCommand}
        reconcile_host=${reconcileHostContainerInternalScript}
        ${builtins.readFile ../scripts/activate-builder.sh}
        ${builtins.readFile ../scripts/publish-builder.sh}
        begin_publication staff /usr/bin/sudo -n -u "$owner" -H ${bootstrapKeysScript}
        "$tools/mkdir" -p /usr/local/bin
        ${optionalString image.isLocal ''
          "$tools/mkdir" -p "$workdir/builder-image"
          publish 0644 ${escapeShellArg image.containerfile} "$workdir/builder-image/Containerfile"
        ''}
        publish 0644 /dev/null ${escapeShellArg readinessLogPath}
        publish 0755 ${bootstrapKeysScript} "$workdir/bootstrap-keys.sh"
        publish 0755 ${startScript} "$workdir/start-container.sh"
        publish 0755 ${stopScript} "$workdir/stop-container.sh"
        publish 0755 ${resetScript} "$workdir/reset-container.sh"
        publish 0644 ${userSshConfig} "$runtime_dir/ssh_config" root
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
