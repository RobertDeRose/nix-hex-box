---
description: How Nix reaches the builder over SSH, when container-builder is a script that wakes the machine rather than a network address.
---

# How Nix reaches the builder

Nix talks to the builder the way it talks to any remote builder: over SSH,
using `ssh-ng://builder@container-builder`. The trick is that
`container-builder` isn't a network address.

## The SSH host is a script

HexBox installs `/etc/ssh/ssh_config.d/201-container-builder.conf`, which
includes `/private/var/db/hexbox/ssh_config`. The included file defines
`nix-builder` and the configured `hostAlias` (default `container-builder`).
Both use the same `ProxyCommand` in the Nix store.

The proxy follows three steps.

1. Runs the start program from the proxy's own configuration. A stale
   program exits if a switch activated a different configuration.
2. After startup, gives the SSH server 30 seconds to accept connections,
   including retries and pauses. A caller can impose a shorter deadline.
3. Runs `container machine run … socat`, which connects SSH straight to the
   SSH server inside the machine.

Status, repair and reset use a separate SSH configuration for login and
store checks. Its proxy looks up the running instance and connects with
`container exec`. If the guest stops, the check fails without booting it.
Repair and reset start the machine explicitly before checking it.

Because the connection goes through `container`, your Mac never needs to know
the machine's IP address, which changes every time it boots, and no port is
opened on your Mac.

The host key is checked against `~/.local/state/hb/known_hosts`, so SSH knows
it's talking to your builder and not something else.

You can use the same path yourself:

```bash
ssh nix-builder
```

## When root connects

Nix builds are started by the Nix daemon, which runs as root. Apple's
`container` runtime belongs to your user, and root can't use it directly. So
when root runs the proxy, the proxy switches to your user before calling
`container`.

## Inside the machine

SSH logs in as the `builder` user. Nix then starts the machine's own Nix
daemon through a sudo rule that allows only that one command, and the build
runs there. When it finishes, Nix copies the results back to your Mac's store
over the same connection.
