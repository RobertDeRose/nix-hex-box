---
description: Where to find the HexBox logs, and what each one tells you when hb builder repair isn't enough.
---

# Logs

When something goes wrong, `hb builder repair` usually says where. These logs
tell you more.

```bash
hb builder logs boot        # the machine's boot output
hb builder logs readiness   # waiting for SSH during repair or reset
hb builder logs idle        # the idle watchdog
```

Each shows the last 100 lines. Add `-n 500` for more, or `-f` to keep
watching as new lines arrive.

## Which log to read

**`boot`** is the machine's console output as it starts. Read it when the
machine won't start, or starts but never becomes reachable. It shows the
guest setup too, including the `/dev/kvm is unavailable` line on Macs without
nested virtualization.

**`readiness`** records the start and outcome of each SSH wait during repair
or reset. Each wait can include several login attempts. The log lives at
`~/.local/state/hb/hexbox-readiness.log` on your Mac. Switching clears it.

**`idle`** is the watchdog that shuts the builder down. Every 30 seconds it
writes whether anyone is connected and how long it has been idle. Read it if
the builder shuts down too soon, or never does. It lives inside the machine,
so reading it starts the machine. Following it holds an SSH connection open
and can prevent idle shutdown. With `idleShutdown.enable = false`, the watchdog
does not run. The log may be missing or left over from an earlier boot.

## The builder's Nix daemon

The Nix daemon inside the builder writes to `/var/log/nix-daemon.log`. There's
no shortcut for it, but you can read it over SSH:

```bash
hb builder ssh tail -n 100 /var/log/nix-daemon.log
```
