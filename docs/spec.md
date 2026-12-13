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
includes the repository, version, Containerfile content hash and context path.
Context file changes require a version bump.

## Runtime Model

- The default state directory is `/Users/<username>/.local/state/hb`.
- The builder is a persistent Apple `container machine` named by
  `services.container-builder.containerName`.
- Machine creation uses Apple's normal boot path for first-time user setup;
  startup then proves liveness with a bounded `container machine run ... true`
  probe and retries stale machine state after stopping it.
- The guest `/nix` store lives in the machine's persistent storage and survives
  stop/start cycles.
- Activation, startup and reset share an owner lock and active marker in
  `~/.local/state/hexbox-runtime`. Moving the state directory preserves both.
  A failed key refresh leaves the previous CLI and startup scripts installed.
  Automatic replacement requires a ready record and a matching disk ID.
  Only explicit reset can discard an unverified machine. The replacement
  image must be available before removal. Both operations delete guest-local
  store contents.
- Guest setup changes restart the same disk after bootstrap to reload init
  and the watchdog. A pending record reserves the disk ID before creation.
  The original boot can retry enrollment. Later boots need the matching
  disk ID and image. Legacy migration verifies the image, host public key
  and name.
- SSH access uses `ProxyCommand ~/.local/state/hb/proxy.sh`.
- The proxy uses `container machine run --root -i ... socat STDIO TCP:127.0.0.1:<containerPort>`,
  so it starts the machine on demand, closes cleanly when SSH finishes, and does
  not depend on a stable machine IP.
- When invoked by macOS root, the proxy sudoes back to the runtime-owning user
  before running Apple `container`.
- The guest SSH user is `builder`.
- The remote `nix-daemon` is reached through a narrow passwordless sudo wrapper
  inside the guest.
- Boot-time guest preparation provisions the standard `nixbld` build users and
  makes `/dev/net/tun` available to Lix sandbox networking.
- When idle shutdown is enabled, a guest watchdog checks for established SSH
  connections every 30 seconds. Once none have existed for the configured
  timeout, it signals the guest's init (PID 1), which powers the machine off.
- The SSH proxy waits up to 30 seconds for guest `sshd` to accept connections.
  The full SSH-login readiness check, bounded by `readiness.timeoutSeconds`,
  runs up to three times during repair and once during reset. Machine starts
  and inter-check delays have separate budgets.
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
