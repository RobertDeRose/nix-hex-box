# Design notes

Why HexBox works the way it does, and what it can't do.

## Decisions

**A persistent machine.** Apple’s `container` machine keeps its disk across
shutdowns, so the builder can reuse its `/nix` store.

**SSH through the Apple runtime.** The machine’s IP address changes on
every boot. Using `container machine run` avoids opening a port on your Mac.

**Your user owns the runtime.** The Nix daemon runs as root. The SSH proxy
switches to the configured macOS account to use its Apple runtime.

**Guest login.** SSH uses the configured `sshUser` (`builder` by default).
The guest sudo rule lets this user invoke the Nix daemon as root.

**The idle watchdog lives in the guest.** The machine decides for itself when
nobody is using it, by watching its own SSH connections. Your Mac doesn't need
a background service to stop it.

**Bring your own `container`.** HexBox doesn't install Apple's `container`, so
you can use Homebrew, mise, or Apple's installer, and keep it up to date
however you like.

## Limits

- The builder only builds `aarch64-linux`.
- Every lifecycle request (start, stop or reset) checks Apple’s service and
  can start it. A build’s SSH connection is a start request. See
  [service recovery](../operations/troubleshooting.md#apples-container-service-is-stuck).
- On M1 and M2 Macs, NixOS VM tests run in software emulation, because those
  chips can't run virtual machines inside virtual machines.
- The default image comes from GitHub's container registry, so the first start
  needs to reach it.
- Only `hb builder reset` replaces a machine. It deletes the guest store.
  Automatic removal would risk deleting a different machine under a reused name.
- macOS only partly reclaims memory from a running machine. The memory is
  returned in full when the builder shuts down.

## Publishing the builder image

Pull requests that change the builder image files, runtime versions or image
workflow build the reference image for `linux/amd64`. This check uses the
Containerfile defaults and runs without registry login or publication.

The publishing job builds for `linux/arm64` and `linux/amd64`. It reads the
image repository, version, release tag and Lix version from
`modules/runtime-versions.nix`. Publication waits until the
commit referenced by the Lix tag is at least seven days old. The weekly
schedule updates only `latest`. Eligible image-definition pushes and manual
runs also publish the release tag. If a push falls inside the waiting
period, a later qualifying push or a manual run is needed for that tag.

## Working on HexBox

Edit `scripts/hb.sh`. The exported Darwin module and the test suites use
the same `hb-parser` derivation. Nix supplies `argc` from the HexBox flake’s
nixpkgs input. Direct imports of the module outside the flake use the host’s
nixpkgs with the same recipe. Activation provides the builder settings.

`hb --version` prints `source-<hash>` using the first 12 hexadecimal characters
of the CLI source’s SHA-256 hash. The HexBox revision in your flake lock
identifies the full module and its dependencies.

Update the three completions in `assets/completions/` when changing commands.
Tests build the parser with Nix and compare completions with its help,
including command groups, flags and log arguments.

Install Nix, Python 3, Bash, Zsh, Fish, GNU coreutils, flock and jq. Use
`mise install` for the linters and run these checks from the repository root.

```bash
mise exec -- hk check -a
bash tests/completions.sh
bash tests/host-scripts.sh
bash tests/publish-builder.sh
bash tests/container-machine-lifecycle.sh
bash tests/hb.sh
python3 tests/patch-lix-plan.py
nix flake check --no-build --all-systems
```

The flake evaluates the image contract and an enabled nix-darwin example
without activating it. On a Mac with Apple `container` running, use
`bash tests/guest-bootstrap.sh` to exercise interruption and rollback in a
disposable container. Pass a local image tag to test a custom build.

## Where changes belong

- The Nix module binds options, paths and version hashes. Activation uses
  `scripts/publish-builder.sh` to roll back failed updates.
- `scripts/container-machine-lifecycle.sh` owns disk and boot decisions.
  It shares Apple commands in `scripts/runtime.sh` and the inspection
  parser in `scripts/machine-status.sh` with the CLI.
- `scripts/guest/layout.sh` defines the paths used on both sides of bootstrap.
  `scripts/guest-payload.sh` sends named inputs and the installer on stdin.
  Bootstrap and boot preparation share account setup and atomic file writes.
  Under the setup lock, bootstrap clears the active version before changing
  files. Boot preparation publishes a version only after setup completes.
  It starts the idle watchdog before handing control to the
  image init in `images/builder/`. Older host modules rely on the image's
  fallback for watchdog startup.
