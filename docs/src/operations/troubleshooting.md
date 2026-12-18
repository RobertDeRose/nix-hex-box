---
description: Fixes for common HexBox problems, starting from what you see.
---

# Troubleshooting

Each section starts with what you see. If yours isn't here, run
`hb builder repair`; it checks each piece in turn and suggests a next step.

## "Apple container is not installed" during a switch

HexBox couldn't find the `container` command. Install it (see
[Installation](../getting-started/installation.md#1-install-apples-container)),
then switch again.

If it is installed and HexBox still can't find it, it's probably somewhere the
Nix daemon doesn't look. HexBox checks your `PATH`, `/opt/homebrew/bin`,
`/usr/local/bin`, and your mise shims. With mise, make sure it's installed
globally (`mise use -g container`). Otherwise, set `containerBinary` to the
command's full path.

## "could not refresh SSH keys and known_hosts" during a switch

Check the directory in the error message. It is the configured
`workingDirectory`, normally `~/.local/state/hb` for the runtime owner.
Check that `services.container-builder.user` names the account that runs
`container` and that this account can read the existing keys and write to
the directory. Correct any access problems, then repeat the switch.

The first switch refreshes the keys before installing `bootstrap-keys.sh`.
If a previous switch already installed that helper in the directory, the
runtime owner can run it there to see more detail.

## Switch reports a directory or lifecycle lock error

Use a dedicated `workingDirectory` outside `/private/var/db/hexbox`. Neither
directory can contain the other. If the switch reports that it expected
a system directory and regular lock, check the system directory and
`lifecycle.lock` for symbolic links. Restore the system-managed paths before
switching again. Keep the same lock file while any lifecycle request is active.

## Builds fail with "platform mismatch" or "local builds are disabled"

Nix couldn't use the builder, so it tried to build the Linux package on your
Mac, which can't. Check the builder:

```bash
hb builder repair
hb builder test
```

If `hb builder test` passes but your own build still fails, check whether you
used `--rebuild` or `--check`. Nix never sends those to a remote builder.

## The builder never becomes reachable

`hb builder repair` stops at "SSH handshake failed", or builds hang and then
fail. Look at what the machine did as it started:

```bash
hb builder logs boot
hb builder logs readiness
```

Look for an image that failed to build or download, a machine that didn't
finish booting, or SSH that never started. If you use a custom image, check
the [custom image requirements](../getting-started/configuration.md#custom-image-requirements).

## Apple's `container` service is stuck

Ordinary builder startup, including a build over SSH, checks service status.
So do `hb doctor runtime` and `hb builder repair`. A failed check requests
`container system start --enable-kernel-install`. A healthy
status skips that request. If the service is still stuck, stop it and start
it again when other workloads can be interrupted.

HexBox never stops the service to recover one builder. Startup retries an
inconclusive inspection once. During reset, HexBox checks whether a failed
removal actually finished and retries once only if the machine is confirmed
stopped.

## Machine creation failed or timed out

A timed-out creation can finish after HexBox has discarded its reservation.
Run `hb builder inspect`. If the machine is confirmed absent, retry
`hb builder repair`. If inspection itself fails, check the runtime first.

If a machine appears without a matching record, HexBox cannot verify it.
Confirm which machine it is and save any data you need. Restore the matching
state directory if available. Only use `hb builder reset` if you intend to
delete that machine and its store.

## Downloads from cache.nixos.org fail

The builder downloads prebuilt packages from `https://cache.nixos.org/`, so
it needs working DNS and internet access. Run:

```bash
hb doctor dns
```

It checks TCP port 443 on Google, GitHub and the Nix cache. If a check fails,
HexBox checks the runtime before retrying once. It requests service startup
only if the runtime check fails. Check the individual results and your Mac's network, VPN or proxy
settings.

## Builds fail because `pasta` can't open `/dev/net/tun`

Sandboxed builds use `pasta` for networking, which needs `/dev/net/tun`. The
builder attempts setup on boot. Repair can reuse a running guest. When no
jobs are running, run `stop-container.sh` from your `workingDirectory`
(`~/.local/state/hb/stop-container.sh` by default). Then run
`hb builder repair` and check from inside the guest.

```bash
hb builder ssh getent group nixbld
hb builder ssh stat -c '%a %U:%G' /dev/net/tun
```

## NixOS VM tests time out, or the builder's Nix daemon crashes

On M1 and M2 Macs, VM tests run in slow software emulation, and several at
once overload the builder. Set `maxJobs` to 1 or 2; see
[Configuration](../getting-started/configuration.md#on-m1-and-m2-macs-keep-maxjobs-low).

## The working directory belongs to another machine

Each builder needs its own state directory. To use the original builder,
restore its `containerName` and `workingDirectory` together and switch again.
For a second builder, choose a separate `workingDirectory` and switch.
Start, stop and reset all reject another machine’s record.

## Stale or missing active configuration

A switch may have completed while the request was waiting. Retry with
`/usr/local/bin/hb builder repair`. If the active marker is missing, repeat
the switch before retrying.

## Guest did not activate the requested bootstrap version

Check `hb builder logs boot` for problems during guest preparation. Correct
the error and run `hb builder repair` to retry setup on the verified disk.

## Startup cannot verify the machine

If initial setup failed, fix the reported error and run `hb builder repair`
with the same image **before stopping the guest**. Until the disk ID is in
place, HexBox can only retry on the original running container if it saved
that container's ID. If creation failed or HexBox could not save either
identifier, inspect the machine with `hb builder inspect`.

Check `containerName` and `workingDirectory`. Restore the original state directory
or its matching `machine-generation` file from backup. If a different machine
already owns the name, choose a new name and a separate directory. Reset only
when you intend to erase the named machine's store.

## Image changed or the builder store is empty

The builder's `/nix` store survives stopping and starting. If the configured
image changes, startup and builds sent to HexBox fail until you restore
the previous settings or run `hb builder reset`. Reset deletes the guest
store. The next builds will download or rebuild what they need.

## Containers can't reach `host.container.internal`

HexBox sets up `host.container.internal` so Apple containers can reach
services on your Mac. Check it, and recreate it if it's missing:

```bash
hb doctor host        # can the name be found?
hb doctor host 8080   # can port 8080 on your Mac be reached?
```

The fix needs administrator rights, so it asks for your password. If you don't
want the name at all, set `exposeHostContainerInternal = false`.
