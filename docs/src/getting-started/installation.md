---
description: Go from nothing to a working Linux build with HexBox in about ten minutes, most of it waiting for the first image download.
---

# Installation

This page takes you from nothing to a working Linux build. Plan on about ten
minutes, most of it waiting for the first image download.

## Before you start

You need:

- an Apple silicon Mac running [macOS 26 or later](https://github.com/apple/container#requirements),
- a `nix-darwin` configuration managed with flakes, and
- Apple's `container` tool, installed and running (covered in step 1).

## 1. Install Apple's `container`

HexBox doesn't install `container` for you, so you can use whichever
installer you prefer. Pick one:

```bash
# Homebrew
brew install container

# mise (install it globally; see the note below)
mise use -g container

# Apple's signed package, from https://github.com/apple/container/releases
gh release download --repo apple/container --pattern 'container-*-installer-signed.pkg'
sudo installer -pkg container-*-installer-signed.pkg -target /
```

Then start it:

```bash
container system start
```

HexBox looks for `container` on your `PATH`. Background processes such as the
Nix daemon have a much shorter `PATH`, so HexBox also checks
`/opt/homebrew/bin`, `/usr/local/bin`, and your mise shims.

If you use mise, install `container` globally, as above. A version that's only
set for one project directory is invisible to the Nix daemon. If you really
want a per-project version, set
[`containerBinary`](../reference/options.md) to the full path that
`mise which container` prints.

## 2. Add HexBox to your flake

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

Use the macOS account that runs `container`. Set `user` if you haven't set
`system.primaryUser` or the runtime belongs to another user. See the
[example module](https://github.com/RobertDeRose/nix-hex-box/blob/main/examples/darwin-module.nix).

The machine gets 4 CPUs and only 1 GB of memory unless you say otherwise.
8 GB is a sensible starting point; see
[Configuration](./configuration.md) for sizing advice.

## 3. Switch

Replace `my-host` with the name of your configuration.

```bash
sudo darwin-rebuild switch --flake .#my-host
```

The first switch also creates the builder's SSH keys: the key Nix logs in
with, the builder's own host key, and a `known_hosts` file so your Mac can
check it's talking to the right machine.

If `container` can't be found, the switch still finishes, but prints
`error: Apple container is not installed`. Fix that before going on.

## 4. Start the builder and try a build

```bash
hb builder repair
hb builder test
```

`hb builder repair` creates the machine. The first time, it downloads the
builder image, so give it a few minutes. When it finishes, it prints
`Run hb builder test to verify remote builds.`

With the default `ssh-ng` protocol, `hb builder test` builds a fresh derivation
directly in the configured remote store. With [legacy SSH](../operations/verification.md#is-it-working),
it pings the store and builds on the same guest over SSH. The test prints
the store URI and exits successfully when the build completes.

For ordinary builds, Nix can choose HexBox for eligible `aarch64-linux` jobs.
Cached results, requested features and other builders can affect that choice.
