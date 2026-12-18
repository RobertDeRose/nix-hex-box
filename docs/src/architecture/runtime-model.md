---
description: "The builder is a persistent Apple container machine: it keeps its disk when it stops, so it can sleep when idle without losing work."
---

# The builder machine

The builder is an Apple `container` machine named `nix-builder` by default. Unlike an
ordinary container, a machine is a persistent virtual machine: it keeps its
disk when it stops, and boots back into the same state. That's what lets the
builder shut down when idle without losing its work.

## What's inside

The machine runs the builder image (Alpine Linux with OpenSSH and Lix, unless
you [use your own](../getting-started/configuration.md#using-your-own-builder-image)).
On creation and whenever guest settings change, HexBox runs a setup script
with the following responsibilities.

- Install the host key and grant SSH access to the configured `sshUser`
  (`builder` by default).
- Configure the Nix cache and allow the SSH user to run the Nix daemon
  through sudo.
- Wrap the original image init so boot preparation starts the idle watchdog
  when enabled, then hands control to the original init.

On every boot, the machine also creates the `nixbld` build users and makes
`/dev/net/tun` available, which sandboxed builds need for networking.

## Its `/nix` store is kept

Startup, SSH probes and `hb builder repair` preserve the disk. When the
[image identity](../getting-started/configuration.md#using-your-own-builder-image)
changes, startup stops and reports the mismatch. Restore the previous image
settings to keep using the machine, or save any data you need and run
`hb builder reset`. **Reset deletes the named machine and its guest store.**
Outputs already copied back to your Mac are unaffected.

Activation, startup, stop and reset share a system-wide lock. If a switch
finishes before an older request gets the lock, HexBox rejects that request,
even after a change of `workingDirectory`. Retry with the installed `hb`.

Each machine name needs its own state directory. Changing `containerName`
doesn't change the default `workingDirectory`. Set both together when
creating a second builder. If the disk record names another machine,
HexBox refuses to start, stop or reset the machine. The record stays intact.
To switch back, restore the original name and directory together.

Reset pulls or builds the replacement before removing the existing machine.
A failed pull or build leaves the disk intact. Apple's runtime removes machines
by name, so avoid reusing that name while reset is running.

Ordinary startup compares the disk ID against `machine-generation` on your
Mac. Inspecting the disk can boot a stopped machine. If the check fails,
HexBox leaves the machine running because another client could have started
it during inspection. Check the machine name and disk before stopping it.

HexBox reserves a disk ID and creates the machine from a unique local tag
of the selected image. It checks the tag and running container ID in one
inspection before writing the disk ID to that container. The temporary tag
is removed on exit. `hb builder inspect` still shows the creation reference.
If the disk ID write fails, `hb builder repair` can retry it on the same boot
only if the Mac saved the running instance ID. Otherwise, and after a
restart, repair requires the matching disk ID on the guest. A pending record
allows setup to resume only for the original image. Each start reapplies the
[resource settings](../getting-started/configuration.md#machine-size). They
take effect at the next boot.

If the machine is missing and the record is absent or valid for this builder,
startup creates a new machine and replaces the record.
An existing machine requires a record. Startup refuses a malformed, unreadable
or unrelated record even when the machine is missing. Restore the
matching state directory or return to the original `workingDirectory`.
Migration of an older record requires a matching image hash, the original
guest host public key and the original `<machine>-host` key comment.
Only records containing a single generation hash use this migration.
An older custom image can require an explicit reset because the new identity
uses file contents. Confirm the name and save anything you need before resetting.

For [changes that restart the guest](../getting-started/configuration.md#when-the-guest-restarts),
HexBox first marks the disk as `pending` on your Mac.
Bootstrap starts the guest with its previous init program. That
program can read the new settings, so HexBox stops the guest again and
boots it with the updated program. The store survives.

Boot preparation and bootstrap share a guest lock to keep the idle flag,
timeout and version consistent. HexBox marks the disk `ready` only after
the final boot reports the requested version and its Linux boot ID together.
If setup is interrupted, the next start repeats setup on the verified disk,
even if you rolled back the settings or the earlier boot reported that version.

## Starting and stopping

The [first SSH connection](./networking.md) normally boots the machine and
the idle watchdog shuts it down. To apply [resource changes](../getting-started/configuration.md#machine-size)
sooner, run `stop-container.sh` when no builds are running.

The watchdog checks for established SSH connections every 30 seconds.
An active connection or a failed check resets the timer. Each empty check
counts as 30 seconds, even the first one after a disconnect. With the
default timeout, the machine stops after about five idle minutes, sometimes
up to 30 seconds sooner. Read `/var/log/hexbox-idle.log` inside the machine
with `hb builder logs idle`.

HexBox runs a short command to check that a running guest responds. If that
fails, it verifies the disk ID before stopping the backing container and
trying another boot. If the ID is missing or unreadable, recovery stops
and leaves the running guest alone.

## Memory

macOS gives memory back from a running virtual machine only partly. The
memory you give the builder is reliably returned to your Mac when the machine
shuts down, which is one more reason the idle shutdown is on by default.
