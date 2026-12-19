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

## Getting started

Use an Apple silicon Mac with macOS 26 or later, a flake-based `nix-darwin`
configuration and Apple’s `container`. The [installation guide](docs/src/getting-started/installation.md)
walks through enabling the module and verifying your first build. See the
[example module](examples/darwin-module.nix) for a starting configuration.

## Changing the builder

Before switching, check [which changes restart the guest](docs/src/getting-started/configuration.md#when-the-guest-restarts)
and [when an image change requires a reset](docs/src/getting-started/configuration.md#using-your-own-builder-image).
**Reset deletes the guest store.**

## Working on HexBox

- The flake wraps `modules/container-builder.nix` with its own `hb` parser.
  Both `darwinModules.default` and `darwinModules.container-builder` export
  that wrapper.
- [Development and testing](docs/src/reference/design-notes.md#working-on-hexbox)
  covers the generated CLI, completions, image and host tests.
- The website is plain HTML in `site/`. The documentation is a Docusaurus site
  in `docs/`, with its pages in `docs/src`. `mise run pages:build` assembles
  both into `_site/` the way GitHub Pages publishes them, and
  `mise run pages:serve` previews the result.
- [The specification](docs/spec.md) summarizes the module’s contracts.
