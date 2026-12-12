---
slug: /
description: HexBox is a nix-darwin module that keeps an aarch64-linux Nix builder in an Apple container machine on your Mac.
---

# Introduction

![Hex the platypus, in devil horns, packing source files into Git and Helix packages inside a glass display case.](/img/icon.png)

HexBox gives Nix on your Mac a way to build Linux packages. It's a
`nix-darwin` module that runs a small `aarch64-linux` machine using Apple's
`container` tool, and tells Nix to send Linux builds there.

You don't manage the machine yourself. The first time Nix needs it, it boots.
After roughly five minutes without an SSH connection, it shuts down. An open
shell keeps it awake. Its `/nix` store survives the next boot.

## Who it's for

HexBox is a good fit if you:

- manage an Apple silicon Mac running macOS 26 or later with `nix-darwin`,
- need to build `aarch64-linux` packages, for example NixOS systems or
  container images, and
- would rather not run a separate Linux server or a hand-managed VM.

It doesn't build `x86_64-linux`, and it doesn't work on Intel Macs.

## How it works, briefly

Nix already knows how to use a remote builder over SSH. HexBox sets one up and
makes the far end of that connection a machine that can wake on demand:

1. A build needs `aarch64-linux`, so Nix connects to the `container-builder`
   SSH host.
2. That SSH host is a small script, not a real network address. It starts the
   builder machine if it's off, then relays the connection into it.
3. The build runs in the machine, and the results are copied back to your Mac.

[How Nix reaches the builder](./architecture/networking.md) covers this in
more detail.

## Next steps

- [Install HexBox](./getting-started/installation.md) and run your first build.
- [Configure it](./getting-started/configuration.md): give the machine more
  memory, change when it shuts down, or use your own image.
- If something isn't working, start with
  [Checking and repairing the builder](./operations/verification.md).
