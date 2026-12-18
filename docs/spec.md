# HexBox Specification

## Scope

`nix-hex-box` provides a `nix-darwin` module that turns Apple `container` into a
local `aarch64-linux` remote builder for Nix.

The module declares and manages:

- `nix.buildMachines`
- SSH config for `nix-builder` and `container-builder`
- helper scripts in `/Users/<username>/.local/state/hb`
- an optional custom builder-image Containerfile
- a persistent Apple `container machine`
- readiness checks before considering startup successful
- guest-side idle shutdown based on active SSH connections

The default image is pulled from this repository's GitHub Container Registry
package as
`ghcr.io/robertderose/nix-hex-box/hexbox-builder:latest`.

Publication requires the commit referenced by the Lix tag to be at least
seven days old. Scheduled runs update only `latest`. Eligible image-definition
pushes and manual runs also publish `builderImage.releaseTag` from
`modules/runtime-versions.nix`.

Custom images use `localhost/hexbox-builder:<generation>`. The generation
includes the repository, version, Containerfile content hash and
[build context](src/getting-started/configuration.md#using-your-own-builder-image).

## Runtime Model

- The default state directory is `/Users/<username>/.local/state/hb`.
- The builder is a persistent Apple `container machine` named by
  `services.container-builder.containerName`.
- Each machine name needs a separate `workingDirectory`. Startup and reset
  reject a record naming another machine, even if the requested machine
  does not exist.
- Machine creation uses Apple's normal boot path for first-time user setup;
  startup then proves liveness with a bounded `container machine run ... true`
  probe. Recovery verifies the disk before stopping a running guest. An
  inconclusive inspection gets one retry. Machine errors never trigger
  a service restart. Creation runs once. Reset retries a failed removal
  once only if inspection confirms the machine is stopped.
- The guest `/nix` store lives in the machine's persistent storage and survives
  stop/start cycles.
- Activation, startup, stop and reset use a root-managed lock and active marker in
  `/private/var/db/hexbox`. Moving the state directory preserves both.
  On a failed key refresh or publication, activation attempts to restore
  the previous entry points and state directory access. A failed file
  restoration leaves a backup at the reported location.
  System SSH includes the configuration
  published at `/private/var/db/hexbox/ssh_config` with the active marker.
- Startup rejects an image mismatch. Only `hb builder reset` can replace
  the machine and delete its guest store. The replacement image must be
  available before removal.
- Guest setup changes restart the same disk after bootstrap to reload init
  and the watchdog. The host records an in-place update as pending before
  bootstrap. It marks the disk ready only after the final boot reports
  its boot ID and the requested policy version.
  A pending record reserves the disk ID before creation. Startup verifies
  a unique local creation tag and the running instance in one inspection.
  A saved instance ID permits retrying enrollment on the original boot.
  Otherwise, including after a restart, recovery requires the matching
  disk ID and image. Legacy migration verifies the image, host public key
  and name.
- SSH access uses `proxy.sh` in the configured state directory. The proxy
  and the start program it calls come from the same configuration.
- The proxy uses `container machine run --root -i ... socat STDIO TCP:127.0.0.1:<containerPort>`,
  so it starts the machine on demand, closes cleanly when SSH finishes, and does
  not depend on a stable machine IP.
- When invoked by macOS root, the proxy sudoes back to the runtime-owning user
  before running Apple `container`.
- The guest SSH user is `builder`.
- The remote `nix-daemon` is reached through a narrow passwordless sudo wrapper
  inside the guest.
- Boot-time guest preparation ensures explicit `nixbld` membership and
  makes `/dev/net/tun` available to Lix sandbox networking.
- When idle shutdown is enabled, a guest watchdog checks for established SSH
  connections every 30 seconds. An active connection or failed check resets the
  timer. Each empty check adds 30 seconds, including the first after a
  disconnect. When the count reaches or exceeds the configured timeout, the
  watchdog signals the guest's init (PID 1), which powers the machine off.
- The SSH proxy waits up to 30 seconds for guest `sshd` to accept connections.
  The full SSH-login readiness check, bounded by `readiness.timeoutSeconds`,
  runs up to three times during repair and once during reset. Machine starts
  and inter-check delays have separate budgets. Login and store checks in
  status, repair and reset use `container exec` on a running instance.
  Status cannot boot the guest or apply pending changes. Its login and store
  probes each allow three attempts. A five-second timeout stops retries for
  that probe. Repair's final store check has one five-second attempt.
- `hb builder test` targets the configured store directly with `ssh-ng`.
  With `ssh` it checks the store and builds on the selected guest over SSH.
  Both paths bypass host scheduling and build a fresh derivation without substitution.

## Helper Commands

The `hb` helper exposes:

- `hb builder status`
- `hb builder repair`
- `hb builder test`
- `hb builder reset`
- `hb builder ssh`
- `hb builder inspect`
- `hb builder gc`
- `hb builder logs readiness`
- `hb builder logs boot`
- `hb builder logs idle`
- `hb doctor`
- `hb doctor runtime`
- `hb doctor dns`
- `hb doctor host [PORT]`

## Known Constraints

- Apple `container` is still an external mutable runtime and can require
  operational recovery.
- The default builder image depends on GHCR availability. Custom local image
  builds depend on the configured Containerfile inputs.
- Removing the builder machine removes guest-local build outputs.
- macOS virtualization only offers partial memory ballooning, so reclaimed guest
  memory is returned reliably when the builder powers off rather than
  continuously while it stays running.
