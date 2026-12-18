# Design notes

Why HexBox works the way it does, and what it can't do.

## Decisions

**A persistent machine, not a container.** An ordinary container starts fresh
each time, which would throw away the builder's `/nix` store. An Apple
`container` machine keeps its disk, so the builder can shut down when idle and
still have everything it built when it comes back.

**SSH through `container`, not over the network.** The machine's IP address
changes on every boot. Connecting through `container machine run` instead
means Nix never needs to know the address, and no port is opened on your Mac.

**Your user owns the runtime, even for root.** Apple's `container` runs per
user, and the Nix daemon runs as root. Rather than run a second runtime as
root, the SSH proxy switches to your user before calling `container`.

**A narrow sudo rule inside the guest.** Nix logs in as an ordinary `builder`
user, which can run one command as root: the Nix daemon. That's the least
access a remote builder needs.

**The idle watchdog lives in the guest.** The machine decides for itself when
nobody is using it, by watching its own SSH connections. Your Mac doesn't need
a background service to stop it.

**Bring your own `container`.** HexBox doesn't install Apple's `container`, so
you can use Homebrew, mise, or Apple's installer, and keep it up to date
however you like.

## Limits

- The builder only builds `aarch64-linux`.
- Starting the builder requests service startup if Apple's `container`
  service fails its status check. Only the operator should restart that
  service because a restart affects other workloads.
- On M1 and M2 Macs, NixOS VM tests run in software emulation, because those
  chips can't run virtual machines inside virtual machines.
- The default image comes from GitHub's container registry, so the first start
  needs to reach it.
- Only `hb builder reset` replaces a machine. It deletes the guest store.
  Automatic removal would risk deleting a different machine under a reused name.
- macOS only partly reclaims memory from a running machine. The memory is
  returned in full when the builder shuts down.

## Publishing the builder image

The build workflow reads the image repository, version, release tag and Lix
version from `modules/runtime-versions.nix`. Publication waits until the
commit referenced by the Lix tag is at least seven days old. The weekly
schedule updates only `latest`. Eligible image-definition pushes and manual
runs also publish the release tag. If a push falls inside the waiting
period, a later qualifying push or a manual run is needed for that tag.

## Working on HexBox

Edit `scripts/hb.sh`. Nix uses `argc` at build time to produce a standalone
Bash script. `hb --version` identifies the CLI source by the first 12 digits of
its SHA-256 hash. The HexBox revision in your flake lock identifies the full
module and its dependencies.

Update the three completions in `assets/completions/` when changing commands.
Tests build the CLI with the version of `argc` in `mise.lock` and compare the
completions with its help, including log arguments.

Install Nix, Python 3, Bash, Zsh, Fish, GNU coreutils, flock and jq. Use
`mise install` for the linters and `argc`, then run these checks from the
repository root.

```bash
mise exec -- hk check -a
mise exec -- bash tests/completions.sh
bash tests/host-scripts.sh
bash tests/publish-builder.sh
bash tests/container-machine-lifecycle.sh
mise exec -- bash tests/hb.sh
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
