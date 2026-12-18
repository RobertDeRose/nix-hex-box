---
description: The HexBox settings most people change, from memory and CPUs to the idle timeout and a custom builder image.
---

# Configuration

Every setting lives under `services.container-builder`. Set `enable = true`
and either configure `system.primaryUser` or specify `user` here. This page
covers the settings most people change. [Options](../reference/options.md) lists all of them.

## Machine size

```nix
services.container-builder = {
  enable = true;
  cpus = 4;        # the default
  memory = "8G";   # the default is "1G"
  maxJobs = 4;     # the default
};
```

To apply changes to `cpus`, `memory` or `homeMount`, let the machine shut down
when idle or run `stop-container.sh` from your configured `workingDirectory`
when no builds are running. The default is `~/.local/state/hb/stop-container.sh`.

On the next start, HexBox briefly boots the machine with its **previous**
settings to verify the disk. This includes any writable home mount, even if
you have switched to `none`. HexBox then stops the verified guest, applies
the settings and boots it again.

`cpus` and `memory` size the builder machine. The 1 GB default is enough for
small packages, but compilers and linkers run out of memory quickly, so most
people want 4 to 8 GB or more. The memory is only in use while the machine is
running.

`maxJobs` is how many builds Nix runs on the builder at once. Keep it at or
below `cpus`.

### On M1 and M2 Macs, keep `maxJobs` low

The builder advertises the `kvm` and `nixos-test` features, so Nix sends NixOS
VM tests to it. Macs before the M3 can't run virtual machines inside virtual
machines, so those tests fall back to slow software emulation. Each one needs a
full CPU and about 1 GB of memory, and running several at once makes them time
out or crashes the builder's Nix daemon.

On those Macs, set `maxJobs` to 1 or 2. The builder logs
`/dev/kvm is unavailable` when this applies to you.

## When it shuts down

The builder powers off after roughly five minutes without an SSH connection.
To wait longer, or never shut down:

```nix
services.container-builder.idleShutdown.timeoutSeconds = 1800;  # 30 minutes
# or
services.container-builder.idleShutdown.enable = false;
```

See [how idle time is counted](../architecture/runtime-model.md#starting-and-stopping).

## When the guest restarts

**Wait for active builds to finish before switching.** Changing the SSH user,
port or idle settings restarts the guest on the next start request, which can
come from a build’s SSH connection. Updating HexBox can also trigger a restart
if the revision changes guest setup. A restart interrupts active builds and
preserves the guest store.

## Access to your home folder

By default, the builder can't see any of your files. Nix copies everything a
build needs, so most people never need to change this. If you have a reason to
let the builder read your home folder, or write to it:

```nix
services.container-builder.homeMount = "ro";  # read-only; "rw" allows writes
```

## Using your own builder image

By default, the builder runs an image published by this project:
`ghcr.io/robertderose/nix-hex-box/hexbox-builder:latest`. It's Alpine Linux
with OpenSSH, sudo, and Lix, and it's rebuilt weekly to pick up security
fixes. To pin an image, set `nixVersion` to a published tag. The project
defines its release tag in [runtime-versions.nix](https://github.com/RobertDeRose/nix-hex-box/blob/main/modules/runtime-versions.nix).
Switching from `latest` to a versioned tag changes the image identity, even if
the tags currently point to the same image. See the reset warning below.

To build your own image instead, point HexBox at a Containerfile:

```nix
services.container-builder = {
  imageContainerfile = ./builder.Containerfile;
  imageBuildContext = ./builder-image;  # Directory containing the COPY sources.
};
```

HexBox uses a separate local image tag derived from the Containerfile contents,
build context, `imageRepository` and `nixVersion`. Moving the recipe while keeping
all build inputs unchanged preserves its identity. HexBox reuses a matching local image
or builds it before creating a machine.

By default, local builds receive the companion scripts from HexBox’s
`images/builder` directory, even if you edited or copied the reference
Containerfile. A HexBox update that changes those scripts changes the image
identity, including for recipes that do not copy the scripts.
To keep a specific revision together, copy the recipe and its inputs into
your flake and set `imageBuildContext` as above. For a self-contained recipe,
use `imageBuildContext = "${pkgs.emptyDirectory}";` to opt out of bundled files.

A Nix path snapshots the directory into the Nix store. Include only build
inputs and keep secrets out. You can also supply a Nix store reference.
When upgrading from a quoted host path such as `"/Users/me/builder-image"`,
replace it with a Nix path such as `./builder-image` before switching.
HexBox now tracks the files, so you no longer need to bump `nixVersion`
after editing them. An existing custom build may get a new identity on
upgrade even if its recipe has not changed.

After changing image identity, save any guest data you need and run
`hb builder reset` to apply the change. **Reset deletes the guest store.**
Reverting the settings lets you keep the existing machine. A new registry
image behind the same tag is picked up on creation or reset.
See [the replacement rules](../architecture/runtime-model.md#its-nix-store-is-kept).

### Custom image requirements

Start with the [reference image and its scripts](https://github.com/RobertDeRose/nix-hex-box/tree/main/images/builder).
Bootstrap checks for `getent`, `base64`, `flock`, `socat` and an executable `/sbin/init`.
The guest also needs:

- A shell, a readable Linux `/proc/sys/kernel/random/boot_id`,
  standard Unix utilities and either shadow's `useradd`,
  `groupadd` and `usermod` or BusyBox's `adduser` and `addgroup`. Lix needs
  the build accounts listed as explicit members of `nixbld`.
- An init that starts sshd and the Nix daemon. HexBox saves the original
  `/sbin/init` as `/nix/var/hexbox/image-init` and runs it from a wrapper that
  handles boot preparation and idle shutdown. The watchdog needs `ss` from
  iproute2. Leave watchdog startup to the wrapper.
- OpenSSH, sudo and a working Nix daemon at `/nix/var/nix/profiles/default/bin/nix-daemon`.
  The SSH user needs a `nix-daemon` wrapper on its path that invokes this daemon
  via the bootstrap's sudo rule.

Bootstrap replaces the SSH host key, `/etc/ssh/sshd_config`,
`/etc/nix/nix.conf`, `/etc/sudoers.d/hexbox-builder` and the login user's
`authorized_keys`. Keep image-specific configuration outside those files.

## Shell completions for `hb`

```nix
services.container-builder.cli.completions.enable = true;
```

This installs completions for bash, zsh, and fish where your shell already
looks for them. HexBox doesn't change your shell's startup files.

## Running as a different user

The builder machine belongs to one macOS user, who owns the `container`
runtime. That's your `nix-darwin` primary user unless you set `user`:

```nix
services.container-builder.user = "alex";
```
