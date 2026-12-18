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

## Changing the builder

Wait for active builds to finish before changing the SSH user, port or idle
policy. The next connection can restart the guest.

Read [image versions and build contexts](docs/src/getting-started/configuration.md#using-your-own-builder-image)
before changing the image. A different image identity blocks startup until
you restore the previous settings or reset. **Reset deletes the guest store.**

## Working on HexBox

- The module is `modules/container-builder.nix`. The flake exports it as both
  `darwinModules.default` and `darwinModules.container-builder`.
- [Development and testing](docs/src/reference/design-notes.md#working-on-hexbox)
  covers the generated CLI, completions, image and host tests.
- The website is plain HTML in `site/`. The documentation is a Docusaurus site
  in `docs/`, with its pages in `docs/src`. `mise run pages:build` assembles
  both into `_site/` the way GitHub Pages publishes them, and
  `mise run pages:serve` previews the result.
- [The specification](docs/spec.md) summarizes the module’s contracts.
