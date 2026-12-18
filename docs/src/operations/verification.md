---
description: Use the hb command to check the builder, repair it, and run a real build through it.
---

# Checking and repairing the builder

The `hb` command is how you look after the builder. Most days you won't need
it; this page is for when you do.

## Is it working?

```bash
hb builder status
```

`hb builder` on its own does the same. You'll see four lines:

```text
🔨 Builder status
container system   ✅ running
builder machine    ✅ running
ssh handshake      ✅ ready
remote store       ✅ reachable
```

- **container system** is Apple's `container` service on your Mac.
- **builder machine** is the Linux machine. `stopped` is normal when nothing
  has been built for a while. The next build starts it. `missing` means the
  machine does not exist. Run `hb builder repair` to create it. `unknown` indicates
  that inspection failed or returned an unexpected or transitional state.
- **ssh handshake** and **remote store** are only checked while the machine is
  running. They confirm your Mac can log in and that Nix can talk to the
  builder. `not checked` means the machine was not reported as running.
  `starting` means a quick failure, often while the guest is booting.

Status never starts the machine or applies pending configuration changes.
If the guest stops during a check, it stays stopped. Read the rows to judge
health. The command can exit successfully even when the machine is `unknown`.

Status tries each login and store probe up to three times, one second apart.
Each attempt has five seconds to respond, with one more second to terminate.
A timeout ends retries for that probe and appears as `timed out` in its row.

To test the configured store directly, run:

```bash
hb builder test
```

With the default `ssh-ng` protocol, Nix builds a fresh derivation directly in
the configured store. With legacy `ssh`, HexBox pings that store and runs the
build on the same guest over SSH. Both paths disable other builders and
substitution and share a 60-second limit for the entire test. Normal host
scheduling and copying the result back to your Mac are separate steps.

## Fixing problems

```bash
hb builder repair
```

1. Check Apple's service and request `system start --enable-kernel-install`
   if the status check fails.
2. Create a missing builder or start the existing one. Repair stops if the
   configured image has changed.
3. Wait for SSH login. Repair and reset each use a single
   `readiness.timeoutSeconds` budget for all attempts and pauses after
   startup. If login fails, inspect the [logs](./logs.md) before retrying.
4. Probe `google.com`, `github.com` and `cache.nixos.org` on TCP port 443.
   Failures are reported as diagnostics and do not prevent the store check.
5. Check the remote store once with the same five-second limit as status.
   Repair fails if the store is unreachable or times out.

When it succeeds, run `hb builder test`.

### Starting over

```bash
hb builder reset
```

This deletes the builder machine and creates a new one. It also deletes the
builder's `/nix` store, so everything it built or downloaded is gone, and the
next builds start from scratch. Use reset to apply an image change after
confirming the machine name and saving any guest data you need. After the
login check succeeds, reset prints the same informational summary as status.

## Other commands

| Command | What it does |
|---|---|
| `hb builder ssh` | Opens a shell on the builder. Add a command to run just that, for example `hb builder ssh df -h`. |
| `hb builder gc` | Deletes everything unused from the builder's `/nix` store (`nix-collect-garbage -d`). |
| `hb builder inspect` | Shows Apple `container`'s raw details about the machine. |
| `hb builder logs boot` | Shows boot output. Use `idle` or `readiness` instead of `boot` for the other [logs](./logs.md). |
| `hb doctor` | Runs the checks below in order and stops at the first failure. Skips the host check when exposure is disabled. |
| `hb doctor runtime` | Checks the runtime and requests a start if unhealthy. |
| `hb doctor dns` | Checks the three TCP targets above. On failure it requests a runtime start and retries once if that request succeeds. |
| `hb doctor host` | Checks `host.container.internal` and can request administrator access to restore it. Explicit checks report an error if exposure is disabled. |
| `hb doctor host 8080` | The same, and also checks the builder can connect to port 8080 on your Mac. |

`hb builder ssh`, `hb builder gc`, `hb builder test` and `hb builder logs idle`
connect to the guest. They can start it and apply pending configuration
changes. Repair also starts the guest and reset replaces it. The same
startup path is used by
`hb doctor dns` and, when exposure is enabled, `hb doctor host`. Running
`hb doctor` includes these checks. Use `hb builder status` to observe the
builder without starting it.

## Without `hb`

The builder is an ordinary Nix remote builder, so the usual tools work too:

```bash
ssh nix-builder true
nix store ping --store ssh-ng://container-builder
```

To exercise normal scheduling with local jobs disabled:

```bash
nix build --max-jobs 0 nixpkgs#legacyPackages.aarch64-linux.hello
```

Nix may use another eligible builder or a cached package. Check the build log
for the selected machine. Use `hb builder test` for a fresh build on HexBox.
