---
description: The scripts, SSH configuration, and keys HexBox keeps in ~/.local/state/hb, and which ones each switch rewrites.
---

# Files HexBox manages

The default `workingDirectory` is `~/.local/state/hb`. Every switch rewrites the
scripts and SSH configuration there from your Nix configuration, so don't edit
them by hand; change your configuration instead.

## Keys

The first switch creates two key pairs. Later switches keep the private keys,
restore ownership of the state files, rebuild missing public halves and
replace `known_hosts` atomically. Activation keeps a backup of each generated
file while it installs the new configuration. If publication fails, it
tries to restore the previous CLI, SSH configuration and startup scripts
before releasing the lock. If a file cannot be restored, the error names
the destination and the backup directory. Correct the reported filesystem
problem and move the directory's `previous` file back to that destination
before retrying the switch.

Rollback also restores the directory mode and each existing entry's original
owner and group, including separately restored keys. Keep this directory
dedicated to HexBox because a successful activation assigns the whole tree
to the configured runtime owner and group.

| File | What it is |
|---|---|
| `builder_ed25519`, `builder_ed25519.pub` | The key Nix logs in to the builder with |
| `ssh_host_ed25519_key`, `ssh_host_ed25519_key.pub` | The builder's own host key |
| `known_hosts` | Lets SSH check it's talking to your builder |

Keep a backup of the state directory when moving it. If you lose a private
key, restore your backup. If you choose to replace the key instead, switch
again and run `hb builder reset`. A reset deletes the guest store.

## Scripts

| File | What it does |
|---|---|
| `bootstrap-keys.sh` | Creates any missing keys above; each switch runs it |
| `start-container.sh` | Starts the builder, creating or updating it as needed |
| `stop-container.sh` | Stops only the verified running builder under the lifecycle lock |
| `reset-container.sh` | Deletes the builder and creates a fresh one |
| `bootstrap-machine.sh` | Installs or updates guest configuration during startup |
| `proxy.sh` | The SSH `ProxyCommand` described in [How Nix reaches the builder](./networking.md) |
| `ssh-wrapper.sh` | Runs SSH with HexBox's configuration |
| `reconcile-host-container-internal.sh` | Creates or removes the `host.container.internal` name |

## Configuration and state

| File | What it is |
|---|---|
| `ssh_config`, `ssh_config_root` | SSH settings for the two builder host names |
| `machine-generation` | Setup phase, disk ID, image identity and machine name. A pending record can also identify the first boot |
| `hexbox-readiness.log` | Start and outcome of each SSH wait. Each switch clears this log |
| `builder-image/Containerfile` | A copy for inspection. Builds use the immutable recipe from the Nix store |

## Elsewhere

- `/private/var/db/hexbox` is managed by root. The runtime opens
  `lifecycle.lock` read-only to serialize activation, startup, stop and reset.
  Only activation writes `active-machine`, which identifies the active
  lifecycle program. The system SSH configuration here is published with
  that marker. These paths stay fixed when `workingDirectory` changes.
- `/usr/local/bin/hb` is the `hb` helper.
- `/etc/ssh/ssh_config.d/201-container-builder.conf` includes
  `/private/var/db/hexbox/ssh_config`. Once installed, the include follows
  state directory changes even if a later nix-darwin step fails to update
  `/etc`.
