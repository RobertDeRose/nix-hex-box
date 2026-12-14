#!/usr/bin/env bash
# Exercise the full lifecycle against a persistent, file-backed fake machine.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export workdir="$tmp/state" container_bin="$tmp/container" machine_status="$tmp/status"
export machine_name=nix-builder machine_action=start image_tag=example/builder:latest
export image_context="$tmp" image_containerfile="" bootstrap_machine="$tmp/bootstrap"
export machine_create_cpus=4 machine_create_memory=8G machine_create_home_mount=none
export machine_boot_retry_delay_seconds=0 bootstrap_version=enabled-300
export machine_inspection_retry_delay_seconds=0
export machine_generation
machine_generation=$(printf '%064d' 1)
export timeout_bin=timeout jq_bin=jq flock_bin=flock
export fixture="$tmp" status_source="$root/scripts/machine-status.sh"
log="$tmp/log"
record="$workdir/machine-generation"
export machine_request=active-wrapper
export runtime_dir="$tmp/runtime"
mkdir -p "$workdir" "$runtime_dir"
touch "$runtime_dir/lifecycle.lock"
chmod 0444 "$runtime_dir/lifecycle.lock"
echo "$machine_request" > "$runtime_dir/active-machine"

cat > "$machine_status" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck disable=SC1090
source "$status_source"
EOF
cat > "$bootstrap_machine" << 'EOF'
#!/bin/sh
set -eu
# The bootstrap preflight boots the guest using its previous settings.
"$container_bin" machine run --root -i -n "$machine_name" preflight
echo bootstrap >> "$fixture/log"
echo "$bootstrap_version" > "$fixture/version"
# A delayed init may publish on the interim boot, just before it stops.
if [ -f "$fixture/delayed" ]; then echo "$bootstrap_version $(cat "$fixture/boot-id")" > "$fixture/live"; fi
[ ! -f "$fixture/interrupt" ]
EOF
cat > "$container_bin" << 'EOF'
#!/bin/sh
set -eu
cd "$fixture"
echo "$*" >> log
start_instance() {
  echo running > machine
  echo "$machine_name-$$" > instance
  echo "boot-$$" > boot-id
}
case "$1 $2" in
  "system status") [ ! -f service-down ] ;;
  "system start") rm -f service-down ;;
  "machine set") ;;
  "image pull") [ ! -f pull-failure ] ;;
  "image tag") [ ! -f tag-failure ] && echo "$4" > tag ;;
  "image delete") [ "$3" = "$(cat tag)" ] && rm tag ;;
  "image inspect") [ "$3" = example/builder:latest ] || [ -f cached ] ;;
  "build --pull") [ ! -f build-failure ] ;;
  "machine inspect")
    if [ -f slow ]; then rm slow; exit 124; fi
    case "$(cat machine)" in
      missing) echo "Error: notFound: container machine with ID $3 not found" >&2; exit 1 ;;
      unavailable) echo "service not found" >&2; exit 1 ;;
      unknown) echo 'bad JSON' ;;
      ambiguous) printf '%s\n' '{"status":"running"}' '{"status":"stopped"}' ;;
      timeout) exit 124 ;;
      starting) echo '{"status":"starting"}' ;;
      *) printf '[{"id":"%s","status":"%s","containerId":"%s","image":{"reference":"%s"}}]\n' "$3" "$(cat machine)" "$(cat instance)" "$(cat image-ref)" ;;
    esac ;;
  "machine create")
    [ "$(cat machine)" = missing ] || exit 2
    if [ -f reject-create ]; then echo 'invalid memory size' >&2; exit 2; fi
    if [ -f hold ]; then
      touch creating
      while [ -f hold ]; do sleep 0.05; done
    fi
    start_instance
    echo "$3" > image-ref
    if [ -f replaced ]; then
      echo example/builder:latest > image-ref
      echo "$machine_name-other" > instance
    fi
    rm -f disk-id
    echo initial > version
    if [ -f late-success ]; then exit 1; fi ;;
  "machine stop")
    echo stopped > machine
    rm -f stale ;;
  "stop "*)
    [ "$2" = "$(cat instance)" ] || exit 1
    echo stopped > machine
    rm -f stale ;;
  "exec --user")
    shift 3
    if [ "$1" = -i ]; then
      [ "$2" = "$(cat instance)" ] && [ ! -f fail-enroll ] || exit 1
      shift 5
      exec /bin/sh -s "$fixture/disk-id" "$@"
    fi
    [ "$1" = "$(cat instance)" ] || exit 1
    if [ -f swap-on-read ]; then echo "$machine_name-replacement" > instance; fi
    case "$3" in
      *ssh_host_ed25519_key.pub) cat guest-key ;;
      *machine-id) cat disk-id ;;
      *boot_id) cat boot-id ;;
      *) exit 3 ;;
    esac ;;
  "machine rm")
    if [ -f uncertain-removal ]; then touch slow; exit 1; fi
    if [ -f busy ]; then rm busy; exit 1; fi
    if [ -f cannot-remove ]; then exit 2; fi
    echo missing > machine
    if [ -f late-remove ]; then exit 9; fi ;;
  "machine run")
    [ ! -f stale ] || exit 1
    if [ "$(cat machine)" = stopped ]; then
      start_instance
      if [ -f delayed ] && [ "$7" = true ]; then
        rm delayed
        (sleep 0.4; echo "$(cat version) $(cat boot-id)" > live) </dev/null >/dev/null 2>&1 &
      else
        echo "$(cat version) $(cat boot-id)" > live
      fi
    fi
    case "$*" in
      *bootstrap-version*)
        [ ! -f transport-failure ] || exit 8
        shift 10
        exec /bin/sh -s live boot-id "$@" ;;
      */bin/sh\ -s)
        if [ -f swap-after-boot ]; then
          echo "$machine_name-replacement" > instance
          echo replacement-boot > boot-id
        fi ;;
      *true | *preflight) ;;
      *) exit 3 ;;
    esac ;;
  *) echo "Unexpected fake command: $*" >&2; exit 4 ;;
esac
EOF
chmod +x "$machine_status" "$bootstrap_machine" "$container_bin"

# A fresh shell keeps errexit active even when asserting failures.
lifecycle() {
  bash -euo pipefail "$root/scripts/container-machine-lifecycle.sh"
}

expect_failure() {
  if lifecycle > "$tmp/error" 2>&1; then
    cat "$log" >&2
    echo 'Expected the lifecycle to fail' >&2
    exit 1
  fi
}

reject_command() {
  if grep -F -- "$1" "$log"; then
    echo "Unexpected command matching $1" >&2
    exit 1
  fi
}

# A rejected request cannot justify stopping the owner's other containers.
echo missing > "$tmp/machine"
touch "$tmp/reject-create"
machine_create_memory=invalid expect_failure
grep -q 'invalid memory size' "$tmp/error"
reject_command 'system stop'
reject_command 'system start'
[ "$(grep -c '^machine create ' "$log")" -eq 1 ]
[ ! -e "$record" ]
rm "$tmp/reject-create"

: > "$log"
touch "$tmp/service-down" "$tmp/delayed"
lifecycle
grep -Fxq 'system start --enable-kernel-install' "$log"
reject_command 'system stop'
grep -Fxq "machine create localhost/hexbox-machine:$(cat "$tmp/disk-id") --name nix-builder --cpus 4 --memory 8G --home-mount none" "$log"
[ ! -e "$tmp/tag" ]
[ "$(cat "$record")" = "ready $(cat "$tmp/disk-id") $machine_generation $machine_name" ]
[ "$(cat "$tmp/live")" = "$bootstrap_version $(cat "$tmp/boot-id")" ]

# A new machine name does not free the original builder's state directory.
mkdir "$tmp/other" "$tmp/other-state"
echo missing > "$tmp/other/machine"
: > "$tmp/other/log"
cp "$record" "$tmp/original"
for phase in ready pending "pending:$(cat "$tmp/instance")"; do
  sed "s/^ready /$phase /" "$tmp/original" > "$record"
  cp "$record" "$tmp/before"
  for action in start reset; do
    fixture="$tmp/other" machine_name=second machine_action="$action" expect_failure
    grep -q 'workingDirectory' "$tmp/error"
    cmp "$record" "$tmp/before"
  done
done
echo "$machine_generation $machine_name" > "$record"
fixture="$tmp/other" machine_name=second expect_failure
if grep -Eq '^(image |machine (create|rm|stop) )' "$tmp/other/log"; then exit 1; fi
cp "$tmp/original" "$record"
fixture="$tmp/other" machine_name=second workdir="$tmp/other-state" lifecycle
grep -q ' second$' "$tmp/other-state/machine-generation"
fixture="$tmp/other" machine_name=second machine_action=reset expect_failure
grep -q 'workingDirectory' "$tmp/error"
if grep -q '^machine rm ' "$tmp/other/log"; then exit 1; fi
lifecycle
cmp "$record" "$tmp/original"

# One transient inspection timeout does not justify stopping the whole service.
: > "$log"
touch "$tmp/slow"
lifecycle
reject_command 'system stop'

# An instance lookup must never fall back to the reusable machine name.
mv "$tmp/instance" "$tmp/boot"
for identity in '' "$machine_name" unrelated-container; do
  echo "$identity" > "$tmp/instance"
  if "$machine_status" --instance; then exit 1; fi
done
mv "$tmp/boot" "$tmp/instance"

# Old CLI invocations cannot undo a newly activated configuration.
: > "$log"
machine_request=previous-wrapper machine_generation=$(printf '%064d' 3) expect_failure
machine_request=previous-wrapper machine_action=reset expect_failure
# The previous state directory can still contain a matching obsolete marker.
mkdir "$tmp/retired"
echo previous-wrapper > "$tmp/retired/active-machine"
workdir="$tmp/retired" machine_request=previous-wrapper machine_action=reset expect_failure
grep -q 'stale or missing active configuration' "$tmp/error"
[ ! -s "$log" ]

# Existing disks survive interrupted metadata, malformed inspections and renames.
: > "$log"
mv "$record" "$tmp/saved"
expect_failure
mkdir "$record"
expect_failure
rmdir "$record"
echo malformed > "$record"
expect_failure
printf '%064d\n' 2 > "$record"
expect_failure
mv "$tmp/saved" "$record"
machine_name=renamed expect_failure
for state in timeout unknown ambiguous starting unavailable; do
  echo "$state" > "$tmp/machine"
  expect_failure
done
reject_command 'machine rm'
reject_command 'machine create'
reject_command 'machine stop'
reject_command 'system stop'

# A legacy record is tied to the old machine by the installed host public key.
echo running > "$tmp/machine"
echo "$machine_generation" > "$record"
rm "$tmp/disk-id"
echo 'ssh-ed25519 original nix-builder-host' > "$workdir/ssh_host_ed25519_key.pub"
echo 'ssh-ed25519 unrelated nix-builder-host' > "$tmp/guest-key"
: > "$log"
expect_failure
cp "$workdir/ssh_host_ed25519_key.pub" "$tmp/guest-key"
machine_name=other expect_failure
reject_command 'machine set'
reject_command 'machine rm'
reject_command 'bootstrap'
[ ! -e "$tmp/disk-id" ]
lifecycle
[ "$(cat "$record")" = "ready $(cat "$tmp/disk-id") $machine_generation $machine_name" ]

# A failed probe must never stop a running guest with an unrelated disk.
touch "$tmp/stale"
mv "$tmp/disk-id" "$tmp/saved-id"
echo foreign > "$tmp/disk-id"
: > "$log"
expect_failure
reject_command 'stop '
mv "$tmp/saved-id" "$tmp/disk-id"

# A verified guest can recover from a stale running state.
: > "$log"
lifecycle
[ "$(cat "$record")" = "ready $(cat "$tmp/disk-id") $machine_generation $machine_name" ]
[ "$(grep -c '^machine run --root -i -n nix-builder true$' "$log")" -eq 2 ]
[ "$(grep -c '^stop nix-builder-' "$log")" -eq 1 ]
reject_command 'machine rm'
reject_command '/sbin/init'

for policy in disabled enabled-300 enabled-600; do
  : > "$log"
  bootstrap_version="$policy" lifecycle
  [ "$(cat "$tmp/live")" = "$policy $(cat "$tmp/boot-id")" ]
  [ "$(grep -c '^stop nix-builder-' "$log")" -eq 2 ]
  reject_command 'machine rm'
done

# The old init can publish the new policy on the interim boot. Neither a
# retry nor a rollback may accept that boot as a completed update.
lifecycle
disk=$(cat "$tmp/disk-id")
for target in "$bootstrap_version" updated; do
  : > "$log"
  touch "$tmp/delayed" "$tmp/interrupt"
  bootstrap_version=updated expect_failure
  interim=$(cat "$tmp/boot-id")
  [ "$(cat "$tmp/live")" = "updated $interim" ]
  [ "$(cat "$record")" = "pending $disk $machine_generation $machine_name" ]
  rm "$tmp/interrupt" "$tmp/delayed"
  bootstrap_version="$target" lifecycle
  [ "$(cat "$tmp/boot-id")" != "$interim" ]
  [ "$(cat "$tmp/live")" = "$target $(cat "$tmp/boot-id")" ]
  [ "$(cat "$record")" = "ready $disk $machine_generation $machine_name" ]
  [ "$(cat "$tmp/disk-id")" = "$disk" ]
  reject_command 'machine create'
  reject_command 'machine rm'
done

# A reachable guest can repair a missing marker. Transport errors are fatal.
: > "$log"
rm "$tmp/live"
lifecycle
grep -Fxq bootstrap "$log"
[ "$(cat "$tmp/live")" = "$bootstrap_version $(cat "$tmp/boot-id")" ]
reject_command 'machine rm'
: > "$log"
touch "$tmp/transport-failure"
expect_failure
rm "$tmp/transport-failure"
if grep -Fxq bootstrap "$log"; then exit 1; fi
reject_command 'machine rm'

# Reusing a machine name cannot authorize changes to another disk.
mv "$tmp/disk-id" "$tmp/original-id"
: > "$log"
expect_failure
echo 00000000000000000000000000000000 > "$tmp/disk-id"
machine_generation=$(printf '%064d' 2) expect_failure
reject_command 'machine set'
reject_command 'machine stop'
reject_command 'machine rm'
reject_command 'stop nix-builder-'
# A concurrent client might have started the stopped guest before inspection.
echo stopped > "$tmp/machine"
expect_failure
[ "$(cat "$tmp/machine")" = running ]
reject_command 'stop '
for swap in swap-after-boot swap-on-read; do
  : > "$log"
  echo stopped > "$tmp/machine"
  touch "$tmp/$swap"
  expect_failure
  [ "$(cat "$tmp/machine")" = running ]
  reject_command 'stop '
  rm "$tmp/$swap"
done
mv "$tmp/original-id" "$tmp/disk-id"

# An image change alone cannot authorize replacing even a verified disk.
machine_generation=$(printf '%064d' 2)
: > "$log"
expect_failure
grep -Fq 'hb builder reset' "$tmp/error"
image_tag=localhost/hexbox-builder:$machine_generation image_containerfile=recipe expect_failure
reject_command 'image pull'
reject_command 'build --pull'
reject_command 'machine rm'
reject_command 'stop '
reject_command 'machine create'

# Even an explicit reset must prepare the image before removing a disk.
machine_action=reset
touch "$tmp/pull-failure" "$tmp/build-failure"
expect_failure
image_tag=localhost/hexbox-builder:$machine_generation image_containerfile=recipe expect_failure
grep -Fq 'image pull' "$log"
grep -Fq 'build --pull' "$log"
reject_command 'machine rm'
reject_command 'machine stop'
rm "$tmp/pull-failure" "$tmp/build-failure"
touch "$tmp/tag-failure"
expect_failure
reject_command 'machine rm'
rm "$tmp/tag-failure"
: > "$log"
image_tag=localhost/hexbox-builder:$machine_generation image_containerfile=recipe lifecycle
grep -Fq "build --pull --progress plain -f recipe -t localhost/hexbox-builder:$machine_generation" "$log"
grep -Fq "image tag localhost/hexbox-builder:$machine_generation localhost/hexbox-machine:" "$log"
touch "$tmp/cached"
: > "$log"
machine_action=reset image_tag=localhost/hexbox-builder:$machine_generation image_containerfile=recipe lifecycle
grep -Fq "image tag localhost/hexbox-builder:$machine_generation localhost/hexbox-machine:" "$log"
grep -Fq "machine create localhost/hexbox-machine:$(cat "$tmp/disk-id") " "$log"
reject_command 'build --pull'
reject_command 'image pull'
rm "$tmp/cached"

# Reset tolerates late removal but propagates genuine failures.
: > "$log"
touch "$tmp/busy" "$tmp/late-remove"
lifecycle
[ "$(grep -c '^machine rm ' "$log")" -eq 2 ]
[ "$(cat "$tmp/machine")" = running ]
reject_command 'system stop'
rm "$tmp/late-remove"
touch "$tmp/uncertain-removal"
: > "$log"
expect_failure
[ "$(grep -c '^machine rm ' "$log")" -eq 1 ]
reject_command 'system stop'
reject_command 'machine create'
rm "$tmp/uncertain-removal"
touch "$tmp/cannot-remove"
: > "$log"
expect_failure
[ "$(grep -c '^machine rm ' "$log")" -eq 2 ]
reject_command 'system stop'
reject_command 'machine create'
rm "$tmp/cannot-remove"
rm "$record"
# If creation reports failure, a guest that appeared cannot prove ownership.
touch "$tmp/late-success"
: > "$log"
expect_failure
reject_command 'system stop'
[ "$(grep -c '^machine create ' "$log")" -eq 1 ]
reject_command bootstrap
[ ! -f "$record" ]
rm "$tmp/late-success"

# The same name and source image do not prove which machine we created.
: > "$log"
touch "$tmp/replaced"
expect_failure
reject_command 'exec --user 0:0 -i'
reject_command bootstrap
[ ! -e "$tmp/tag" ]
rm "$tmp/replaced"

# An interruption after creation can resume only on the original disk.
touch "$tmp/interrupt"
machine_create_memory=1G expect_failure
rm "$tmp/interrupt"
grep -Fq " $(cat "$tmp/disk-id") $machine_generation $machine_name" "$record"
grep -q '^pending:' "$record"
machine_action=start
: > "$log"
machine_generation=$(printf '%064d' 9) expect_failure
mv "$tmp/disk-id" "$tmp/original-id"
expect_failure
reject_command 'machine rm'
reject_command 'bootstrap'
mv "$tmp/original-id" "$tmp/disk-id"
lifecycle
grep -Fxq 'machine set -n nix-builder cpus=4 memory=8G home-mount=none' "$log"
reject_command 'machine create'
reject_command 'machine rm'
grep -Fxq bootstrap "$log"
[ "$(cat "$record")" = "ready $(cat "$tmp/disk-id") $machine_generation $machine_name" ]

# Failure to publish the final record must leave a resumable pending setup.
mkdir "$tmp/bin"
cat > "$tmp/bin/mv" << 'EOF'
#!/bin/sh
if [ "$3" = machine-generation ] && grep -q "^${fail_phase:-ready} " "$2"; then exit 1; fi
exec /bin/mv "$@"
EOF
chmod +x "$tmp/bin/mv"
: > "$log"
PATH="$tmp/bin:$PATH" fail_phase=pending bootstrap_version=changed expect_failure
grep -q '^ready ' "$record"
if grep -Fxq bootstrap "$log"; then exit 1; fi
reject_command 'stop '

PATH="$tmp/bin:$PATH" machine_action=reset expect_failure
grep -q '^pending:' "$record"
: > "$log"
lifecycle
grep -q '^ready ' "$record"
reject_command 'machine rm'
reject_command 'machine create'

# Reserve a disk ID before creation, then retry enrollment on that boot alone.
echo missing > "$tmp/machine"
: > "$log"
PATH="$tmp/bin:$PATH" fail_phase=pending expect_failure
reject_command 'machine create'
PATH="$tmp/bin:$PATH" fail_phase='pending:.*' lifecycle
grep -q '^ready ' "$record"
echo missing > "$tmp/machine"
touch "$tmp/fail-enroll"
expect_failure
rm "$tmp/fail-enroll"
grep -q "^pending:$(cat "$tmp/instance") " "$record"
mv "$tmp/instance" "$tmp/first-boot"
echo nix-builder-other > "$tmp/instance"
: > "$log"
expect_failure
reject_command 'exec --user 0:0 -i'
reject_command 'bootstrap'
reject_command 'machine rm'
mv "$tmp/first-boot" "$tmp/instance"
lifecycle
grep -q '^ready ' "$record"
reject_command 'machine create'

# A delayed first creation must hold the lock across the entire transition.
for other in start reset; do
  : > "$log"
  echo missing > "$tmp/machine"
  touch "$tmp/hold"
  machine_action=start lifecycle &
  first=$!
  for ((i = 0; i < 100; i++)); do
    if [ -f "$tmp/creating" ]; then break; fi
    sleep 0.05
  done
  [ -f "$tmp/creating" ]
  if "$flock_bin" -n -E 42 8 8< "$runtime_dir/lifecycle.lock"; then
    echo 'Creation released the lifecycle lock early' >&2
    exit 1
  else
    [ "$?" -eq 42 ]
  fi
  machine_action="$other" lifecycle &
  second=$!
  rm "$tmp/hold" "$tmp/creating"
  wait "$first"
  wait "$second"
  if [ "$other" = start ]; then
    [ "$(grep -c '^machine create ' "$log")" -eq 1 ]
  else
    [ "$(grep -c '^machine create ' "$log")" -eq 2 ]
  fi
done
echo 'container machine lifecycle tests passed'
