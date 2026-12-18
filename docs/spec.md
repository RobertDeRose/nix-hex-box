# HexBox specification

## Scope

HexBox is a nix-darwin module that registers a persistent Apple `container`
machine as an `aarch64-linux` Nix builder on an Apple silicon Mac. The runtime
belongs to a macOS user. The module configures the host and guest. The operator
installs and maintains Apple `container`.

## Contracts

- **Activation.** Each machine name has its own state directory. Activation,
  start, stop and reset serialize on a system-wide lock. A queued request
  must still match the active configuration. A failed publication attempts
  to restore the previous files and ownership before releasing the lock.
  See [managed files and recovery](src/architecture/generated-files.md).
- **Disk identity.** A name identifies a machine in the runtime. It cannot
  prove disk identity. Reuse requires a matching image and disk record or
  verified legacy migration. A pending record reserves a new disk or marks
  an interrupted update. Only the requested policy on the final Linux boot
  completes setup. See [machine lifecycle](src/architecture/runtime-model.md).
- **Replacement.** Ordinary startup preserves the guest store. Reset obtains
  the replacement image before removing a machine and deletes its store.
  [Image selection](src/getting-started/configuration.md#using-your-own-builder-image)
  defines which changes require replacement.
- **Transport.** Normal SSH connections can start the machine or apply a
  pending update. Diagnostic probes can only use an already running
  instance. See [SSH routing](src/architecture/networking.md).
- **Verification.** Status is informational. Repair and reset check login
  after startup. The build test targets the selected guest and bypasses
  host scheduling. See [command behavior and deadlines](src/operations/verification.md).
- **Recovery.** A machine failure never authorizes restarting the shared
  Apple service. See [troubleshooting](src/operations/troubleshooting.md).

## Reference

- [Module options and host Nix settings](src/reference/options.md)
- [Design decisions, limits and development](src/reference/design-notes.md)
- [Guest image requirements](src/getting-started/configuration.md#custom-image-requirements)
