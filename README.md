# HexBox

<p align="center">
  <img src="assets/logo.png" alt="Hex the platypus, in devil horns, packing source files into Git and Helix packages inside a glass display case." width="240" />
</p>

HexBox gives Nix on your Mac a way to build Linux packages. It's a
`nix-darwin` module that runs a small `aarch64-linux` machine using Apple's
`container` tool, and tells Nix to send Linux builds there. The machine boots
when a build needs it and keeps its `/nix` store between boots. By default it
shuts down after roughly five minutes without an SSH connection. An open
interactive shell keeps it running.

It doesn't build `x86_64-linux`, and it doesn't work on Intel Macs.

- Website: <https://robertderose.github.io/nix-hex-box/>
- Documentation: <https://robertderose.github.io/nix-hex-box/docs/>

## Quick start

You need an Apple silicon Mac running macOS 26 or later, a flake-based
`nix-darwin` configuration, and Apple's `container`, installed however you like (`brew install container`,
`mise use -g container`, or Apple's package) and started with
`container system start`. If you use mise, install `container` globally: a
version set for one project directory is invisible to the Nix daemon.

Add this input to your existing `flake.nix`:

```nix
inputs.hexbox.url = "github:RobertDeRose/nix-hex-box";
```

Append both entries below to the `modules` list of your existing
`darwinSystem`. Keep your own nix-darwin input name. This example assumes
that your outputs function binds the flake inputs as `inputs`.

```nix
inputs.hexbox.darwinModules.default
{
  services.container-builder = {
    enable = true;
    memory = "8G";
    # user = "alex";  # Required if system.primaryUser is unset.
  };
}
```

See the [example module](examples/darwin-module.nix). Use the macOS account
that owns the running `container` service.

The machine gets 4 CPUs and only 1 GB of memory unless you say otherwise, so
8 GB is a sensible starting point.

Replace `my-host` with your configuration name, then switch and try a build.

```bash
sudo darwin-rebuild switch --flake .#my-host
hb builder repair
hb builder test
```

The first `hb builder repair` downloads the builder image, so it takes a few
minutes. The [installation guide](https://robertderose.github.io/nix-hex-box/docs/getting-started/installation)
explains each step.

## Status

HexBox works, but it's young. A smaller,
systemd-based builder image is planned once Apple's `container` runs larger
systemd images reliably.

## The builder image

By default, the builder runs `ghcr.io/robertderose/nix-hex-box/hexbox-builder:latest`:
Alpine 3.22 with OpenSSH, sudo, and Lix. GitHub Actions rebuilds `latest`
weekly so new and recreated machines pick up Alpine updates. Publishing
waits until the commit referenced by the Lix tag is at least seven days old.
Scheduled runs update only `latest`. An eligible image-definition push or
manual run also publishes the versioned tag from `modules/runtime-versions.nix`.
If a push falls inside the waiting period, a later qualifying push or manual
run is needed to publish that tag.

If you change the configured image, startup pauses until you restore the
previous settings or run `hb builder reset`. **Reset deletes the guest store.**
Save any guest data you need first.

## Working on HexBox

- The module is `modules/container-builder.nix`. The flake exports it as both
  `darwinModules.default` and `darwinModules.container-builder`.
- The `hb` helper's source is `scripts/hb.sh`. `assets/hb.sh` is built from it
  with `mise run hb:build`. Check it with `mise exec -- bash scripts/build-hb.sh --check`.
- The website is plain HTML in `site/`. The documentation is a Docusaurus site
  in `docs/`, with its pages in `docs/src`. `mise run pages:build` assembles
  both into `_site/` the way GitHub Pages publishes them, and
  `mise run pages:serve` previews the result.
- `docs/spec.md` describes the design in more detail.
