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

## Working on HexBox

Edit `scripts/hb.sh` and run `mise run hb:build`. This runs `argc --argc-build`
and `shfmt` with the repository’s EditorConfig settings. Verify with `mise exec -- bash scripts/build-hb.sh --check`.
The generated help comes from the command annotations. The CLI ships with
the module and has no separate release number, so `hb --version` reports
`hb unversioned`. Use the HexBox revision in your flake lock to identify it.
Maintain the three completions in `assets/completions/` by hand and run
`bash tests/completions.sh` with Bash, Zsh and Fish installed.

The Nix module supplies paths, options and version hashes. Keep guest paths
in `scripts/guest/layout.sh`. The host sends a single script on stdin using
`scripts/guest-payload.sh`. Its named inputs precede the guest bootstrap.
Boot preparation reads the installed policy and starts the watchdog before
the image init takes over. The activation
script uses `scripts/publish-builder.sh` to roll back failed updates.
Lifecycle decisions live in `scripts/container-machine-lifecycle.sh`. The host and CLI share the
JSON reader in `scripts/machine-status.sh`. Guest configuration lives under
`scripts/guest/` and image startup under `images/builder/`. Run
`bash tests/host-scripts.sh`, `bash tests/publish-builder.sh`, `bash tests/container-machine-lifecycle.sh`
and `bash tests/hb.sh` with GNU coreutils, flock and jq available. On a Mac
with Apple `container` running,
`bash tests/guest-bootstrap.sh` exercises interrupted setup and rollback in
a disposable container. `nix flake check --no-build --all-systems`
evaluates the enabled example without activating it.
