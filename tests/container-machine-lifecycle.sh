#!/usr/bin/env bash
# Exercise the full lifecycle against a persistent, file-backed fake machine.
set -Eeuo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
suite=$(mktemp -d)
trap 'rm -rf "$suite"' EXIT

# Include the current scenario for failed commands, including helper calls.
# Arguments:
#   Failure description or the command that triggered ERR.
fail() {
  # The last entry is the script boundary. The preceding call is the scenario.
  local caller=$((${#BASH_LINENO[@]} - 2))
  echo "Lifecycle scenario ${scenario:-setup} failed at line ${BASH_LINENO[caller]}: $*" >&2
  if [ -n "${log:-}" ] && [ -f "$log" ]; then tail -n 8 "$log" >&2; fi
  exit 1
}
trap 'fail "$BASH_COMMAND"' ERR

# Compare expected and actual values with the caller location.
# Arguments:
#   Expected value and actual value.
assert_equal() {
  [ "$1" = "$2" ] || fail "expected <$1>, got <$2>"
}

# Check a file and show its contents when the expected text is missing.
# Arguments:
#   Pattern, file and optional grep mode (default literal match).
assert_contains() {
  if ! grep -q "${3:--F}" -- "$1" "$2"; then
    cat "$2" >&2
    fail "missing <$1> in $2"
  fi
}

# Verify the entire record against the disk attached to this fixture.
# Arguments:
#   Expected phase (ready or pending enrollment).
assert_record() {
  local fields
  fields="$1 $(cat "$tmp/disk-id") $machine_generation $machine_name"
  if [ "$1" = pending ]; then
    # After bootstrap reboots the guest, enrollment still names the first instance.
    fields+=" $(cat "$tmp/created-instance")"
  fi
  assert_equal "$fields" "$(cat "$record")"
}

# Allocate a separate runtime, guest and host state.
# Arguments:
#   Scenario name and initial state (ready or missing).
new_fixture() {
  scenario=$1
  tmp="$suite/$scenario"
  mkdir "$tmp"
  export workdir="$tmp/state" container_bin="$tmp/container" machine_status="$tmp/status"
  export machine_name=nix-builder machine_action=start image_tag=example/builder:latest
  export image_context="$tmp" image_containerfile="" guest_payload="$tmp/payload"
  export runtime_lib="$root/scripts/runtime.sh"
  export guest_sources="$root/scripts/guest" host_key_path="$workdir/ssh_host_ed25519_key"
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
  cat > "$guest_payload" << 'EOF'
#!/bin/sh
echo "$bootstrap_version"
EOF
  cp "$root/tests/fixtures/container.sh" "$container_bin"
  chmod +x "$machine_status" "$guest_payload" "$container_bin"
  echo missing > "$tmp/machine"
  case "$2" in
    ready) lifecycle ;;
    missing) ;;
    *) fail "Unknown initial fixture state <$2>" ;;
  esac
  : > "$log"
}

# A fresh shell keeps errexit active even when asserting failures.
lifecycle() {
  bash -euo pipefail "$root/scripts/container-machine-lifecycle.sh"
}

# Capture the lifecycle diagnostic and require the request to fail.
# Globals:
#   tmp holds the scenario's error output.
# Arguments:
#   None. Override the lifecycle environment at the call site.
expect_failure() {
  if lifecycle > "$tmp/error" 2>&1; then
    fail 'Expected the lifecycle to fail'
  fi
}

# Reject a command prefix in the current runtime log.
# Arguments:
#   Literal command prefix that must be absent.
reject_command() {
  if awk -v prefix="$1" 'index($0, prefix) == 1 {found=1} END {exit !found}' "$log"; then
    fail "Unexpected command matching $1"
  fi
}

# Check that ambiguous state cannot authorize a lifecycle change.
expect_refusal() {
  expect_failure
  reject_command 'machine rm'
  reject_command 'machine create'
  reject_command 'machine set'
  reject_command 'machine stop'
  reject_command 'stop '
  reject_command 'system stop'
}

new_fixture creation missing
# A rejected request cannot justify stopping the owner's other containers.
touch "$tmp/reject-create"
machine_create_memory=invalid expect_failure
assert_contains 'invalid memory size' "$tmp/error"
reject_command 'system stop'
reject_command 'system start'
assert_equal 1 "$(grep -c '^machine create ' "$log")"
[ ! -e "$record" ] || fail "Unexpected file $record"

new_fixture start-service missing
touch "$tmp/service-down" "$tmp/delayed"
lifecycle
assert_contains 'system start --enable-kernel-install' "$log" -Fx
reject_command 'system stop'
assert_contains "machine create localhost/hexbox-machine:$(cat "$tmp/disk-id") --name nix-builder --cpus 4 --memory 8G --home-mount none" "$log" -Fx
[ ! -e "$tmp/tag" ] || fail "Unexpected file $tmp/tag"
assert_record ready
assert_equal "$bootstrap_version $(cat "$tmp/boot-id")" "$(cat "$tmp/live")"

new_fixture directory ready
# A new machine name does not free the original builder's state directory.
mkdir "$tmp/other" "$tmp/other-state"
echo missing > "$tmp/other/machine"
: > "$tmp/other/log"
cp "$record" "$tmp/original"
for phase in ready pending enrolling; do
  case "$phase" in
    ready) cp "$tmp/original" "$record" ;;
    pending) sed 's/^ready /pending /' "$tmp/original" > "$record" ;;
    enrolling) echo "pending $(cat "$tmp/disk-id") $machine_generation $machine_name $(cat "$tmp/instance")" > "$record" ;;
  esac
  cp "$record" "$tmp/before"
  for action in start reset; do
    fixture="$tmp/other" machine_name=second machine_action="$action" expect_failure
    assert_contains 'workingDirectory' "$tmp/error"
    assert_equal "$(cat "$tmp/before")" "$(cat "$record")"
  done
done
if grep -Eq '^(image |machine (create|rm|stop) )' "$tmp/other/log"; then fail 'modified another machine'; fi
cp "$tmp/original" "$record"
fixture="$tmp/other" machine_name=second workdir="$tmp/other-state" lifecycle
assert_equal "ready $(cat "$tmp/other/disk-id") $machine_generation second" "$(cat "$tmp/other-state/machine-generation")"
fixture="$tmp/other" machine_name=second machine_action=reset expect_failure
assert_contains 'workingDirectory' "$tmp/error"
if grep -q '^machine rm ' "$tmp/other/log"; then fail 'removed another machine'; fi
lifecycle
assert_equal "$(cat "$tmp/original")" "$(cat "$record")"

new_fixture inspection ready
# One transient inspection timeout does not justify stopping the whole service.
touch "$tmp/slow"
lifecycle
reject_command 'system stop'

new_fixture instance-id ready
# An instance lookup must never fall back to the reusable machine name.
for identity in '' "$machine_name" unrelated-container; do
  echo "$identity" > "$tmp/instance"
  if "$machine_status" --instance; then fail "accepted invalid identity <$identity>"; fi
done

new_fixture stale-wrapper ready
# Old CLI invocations cannot undo a newly activated configuration.
machine_request=previous-wrapper machine_generation=$(printf '%064d' 3) expect_failure
machine_request=previous-wrapper machine_action=reset expect_failure
# The previous state directory can still contain a matching obsolete marker.
mkdir "$tmp/retired"
echo previous-wrapper > "$tmp/retired/active-machine"
workdir="$tmp/retired" machine_request=previous-wrapper machine_action=reset expect_failure
assert_contains 'stale or missing active configuration' "$tmp/error"
[ ! -s "$log" ] || fail "Stale request reached the runtime"

new_fixture missing-record ready
rm "$record"
expect_refusal

new_fixture unreadable-record ready
rm "$record"
mkdir "$record"
expect_refusal
assert_contains 'cannot read' "$tmp/error"

new_fixture malformed-record ready
for malformed in "garbage" "$(cat "$record") spare" "pending $(cat "$tmp/disk-id") $machine_generation $machine_name first second"; do
  echo "$malformed" > "$record"
  expect_refusal
  assert_contains 'cannot verify' "$tmp/error"
done

new_fixture legacy-image-change ready
printf '%064d\n' 2 > "$record"
expect_refusal
assert_contains 'image changed' "$tmp/error"

new_fixture rename ready
machine_name=renamed expect_refusal
assert_contains 'workingDirectory' "$tmp/error"

for state in timeout unknown ambiguous starting unavailable; do
  new_fixture "inspection-$state" ready
  echo "$state" > "$tmp/machine"
  expect_refusal
  assert_contains 'cannot inspect' "$tmp/error"
done

new_fixture migration ready
# A legacy record is tied to the old machine by the installed host public key.
echo "$machine_generation" > "$record"
rm "$tmp/disk-id"
echo 'ssh-ed25519 original nix-builder-host' > "$workdir/ssh_host_ed25519_key.pub"
echo 'ssh-ed25519 unrelated nix-builder-host' > "$tmp/guest-key"
expect_failure
cp "$workdir/ssh_host_ed25519_key.pub" "$tmp/guest-key"
machine_name=other expect_failure
reject_command 'machine set'
reject_command 'machine rm'
reject_command 'bootstrap'
[ ! -e "$tmp/disk-id" ] || fail "Unexpected file $tmp/disk-id"
lifecycle
assert_record ready

new_fixture stale-foreign-disk ready
# A failed probe must never stop a running guest with an unrelated disk.
touch "$tmp/stale"
echo foreign > "$tmp/disk-id"
expect_refusal

new_fixture stale-owned-disk ready
touch "$tmp/stale"
lifecycle
assert_record ready
assert_equal 2 "$(grep -c '^machine run --root -i -n nix-builder true$' "$log")"
assert_equal 1 "$(grep -c '^stop nix-builder-' "$log")"
reject_command 'machine rm'
if grep -Fq /sbin/init "$log"; then fail "unexpected init"; fi

new_fixture policy ready
for policy in disabled enabled-300 enabled-600; do
  : > "$log"
  bootstrap_version="$policy" lifecycle
  assert_equal "$policy $(cat "$tmp/boot-id")" "$(cat "$tmp/live")"
  assert_equal 2 "$(grep -c '^stop nix-builder-' "$log")"
  reject_command 'machine rm'
done

# The old init can publish the new policy on the interim boot. Neither a
# retry nor a rollback may accept that boot as a completed update.
for target in "$bootstrap_version" updated; do
  new_fixture "interrupted-policy-$target" ready
  disk=$(cat "$tmp/disk-id")
  touch "$tmp/delayed" "$tmp/interrupt"
  bootstrap_version=updated expect_failure
  interim=$(cat "$tmp/boot-id")
  assert_equal "updated $interim" "$(cat "$tmp/live")"
  assert_equal "pending $disk $machine_generation $machine_name" "$(cat "$record")"
  rm "$tmp/interrupt" "$tmp/delayed"
  bootstrap_version="$target" lifecycle
  [ "$(cat "$tmp/boot-id")" != "$interim" ] || fail "Reused interrupted boot $interim"
  assert_equal "$target $(cat "$tmp/boot-id")" "$(cat "$tmp/live")"
  assert_equal "ready $disk $machine_generation $machine_name" "$(cat "$record")"
  assert_equal "$disk" "$(cat "$tmp/disk-id")"
  reject_command 'machine create'
  reject_command 'machine rm'
done

new_fixture missing-active-marker ready
rm "$tmp/live"
lifecycle
assert_contains bootstrap "$log" -Fx
assert_equal "$bootstrap_version $(cat "$tmp/boot-id")" "$(cat "$tmp/live")"
reject_command 'machine rm'

new_fixture marker-transport-failure ready
touch "$tmp/transport-failure"
expect_failure
reject_command 'bootstrap'
reject_command 'machine rm'

new_fixture missing-disk-id ready
rm "$tmp/disk-id"
expect_refusal
assert_contains 'cannot verify disk identity' "$tmp/error"

# Reusing a name cannot authorize changes to another disk, even with the same
# image. A client can also replace a stopped guest during inspection.
for state in running stopped swap-after-boot swap-on-read; do
  new_fixture "foreign-disk-$state" ready
  echo 00000000000000000000000000000000 > "$tmp/disk-id"
  if [ "$state" != running ]; then echo stopped > "$tmp/machine"; fi
  if [[ $state == swap-* ]]; then touch "$tmp/$state"; fi
  expect_refusal
  assert_contains 'cannot verify disk identity' "$tmp/error"
  assert_equal running "$(cat "$tmp/machine")"
done

# Select a local recipe after creating the fixture with its registry image.
# Globals:
#   Sets image_tag and image_containerfile for the current machine_generation.
use_local_recipe() {
  image_tag=localhost/hexbox-builder:$machine_generation
  image_containerfile=recipe
}

# A changed image requires an explicit reset before any pull or build.
new_fixture registry-image-change ready
machine_generation=$(printf '%064d' 2) expect_refusal
assert_contains 'hb builder reset' "$tmp/error"
reject_command 'image pull'

new_fixture local-image-change ready
machine_generation=$(printf '%064d' 2)
use_local_recipe
expect_refusal
assert_contains 'hb builder reset' "$tmp/error"
reject_command 'build --pull'

# A reset must prepare the replacement image before touching the current disk.
new_fixture reset-pull-failure ready
touch "$tmp/pull-failure"
machine_action=reset expect_refusal
assert_contains "image pull $image_tag" "$log" -Fx
assert_record ready

new_fixture reset-build-failure ready
touch "$tmp/build-failure"
use_local_recipe
machine_action=reset expect_refusal
assert_contains 'build --pull' "$log"
assert_record ready

new_fixture reset-tag-failure ready
touch "$tmp/tag-failure"
machine_action=reset expect_refusal
assert_contains "image tag $image_tag localhost/hexbox-machine:" "$log"
assert_record ready

new_fixture image-build ready
use_local_recipe
machine_action=reset lifecycle
assert_contains "build --pull --progress plain -f recipe -t localhost/hexbox-builder:$machine_generation" "$log"
assert_contains "image tag localhost/hexbox-builder:$machine_generation localhost/hexbox-machine:" "$log"

new_fixture image-cache ready
touch "$tmp/cached"
use_local_recipe
machine_action=reset lifecycle
assert_contains "image tag localhost/hexbox-builder:$machine_generation localhost/hexbox-machine:" "$log"
assert_contains "machine create localhost/hexbox-machine:$(cat "$tmp/disk-id") " "$log"
reject_command 'build --pull'
reject_command 'image pull'

new_fixture reset-late-removal ready
touch "$tmp/busy" "$tmp/late-remove"
machine_action=reset lifecycle
assert_equal 2 "$(grep -c '^machine rm ' "$log")"
assert_equal running "$(cat "$tmp/machine")"
reject_command 'system stop'

new_fixture reset-uncertain-removal ready
touch "$tmp/uncertain-removal"
machine_action=reset expect_failure
assert_equal 1 "$(grep -c '^machine rm ' "$log")"
reject_command 'system stop'
reject_command 'machine create'

new_fixture reset-failed-removal ready
touch "$tmp/cannot-remove"
machine_action=reset expect_failure
assert_equal 2 "$(grep -c '^machine rm ' "$log")"
reject_command 'system stop'
reject_command 'machine create'

new_fixture reset-late-create ready
# If creation reports failure, a guest that appeared cannot prove ownership.
rm "$record"
touch "$tmp/late-success"
machine_action=reset expect_failure
reject_command 'system stop'
assert_equal 1 "$(grep -c '^machine create ' "$log")"
reject_command bootstrap
[ ! -e "$record" ] || fail "Unexpected file $record"

new_fixture reset-replaced ready
# The same name and source image do not prove which machine we created.
touch "$tmp/replaced"
machine_action=reset expect_failure
reject_command 'exec --user 0:0 -i'
reject_command bootstrap
[ ! -e "$tmp/tag" ] || fail "Unexpected file $tmp/tag"

new_fixture resume missing
# An interruption after creation can resume only on the original disk.
touch "$tmp/interrupt"
machine_create_memory=1G expect_failure
rm "$tmp/interrupt"
assert_record pending
: > "$log"
machine_generation=$(printf '%064d' 9) expect_failure
mv "$tmp/disk-id" "$tmp/original-id"
expect_failure
reject_command 'machine rm'
reject_command 'bootstrap'
mv "$tmp/original-id" "$tmp/disk-id"
lifecycle
assert_contains 'machine set -n nix-builder cpus=4 memory=8G home-mount=none' "$log" -Fx
reject_command 'machine create'
reject_command 'machine rm'
assert_contains bootstrap "$log" -Fx
assert_record ready

# Install a replacement for mv that fails one kind of record write.
# Globals:
#   tmp holds the fake. fail_phase selects pending, enrollment or ready.
# Arguments:
#   None. The phase is selected when the lifecycle runs.
inject_record_failure() {
  mkdir "$tmp/bin"
  cat > "$tmp/bin/mv" << 'EOF'
#!/bin/sh
for arg do
  case "$arg" in
    -*) ;;
    machine-generation)
      # Only the second pending write includes the creation boot ID.
      read -r phase disk generation name enrollment < "$source_file"
      if [ -n "$enrollment" ]; then phase=enrollment; fi
      if [ "$phase" = "${fail_phase:-ready}" ]; then exit 1; fi
      ;;
    *) source_file=$arg ;;
  esac
done
exec /bin/mv "$@"
EOF
  chmod +x "$tmp/bin/mv"
}

new_fixture record ready
inject_record_failure
PATH="$tmp/bin:$PATH" fail_phase=pending bootstrap_version=changed expect_failure
assert_record ready
reject_command 'bootstrap'
reject_command 'stop '

new_fixture final-record ready
inject_record_failure
PATH="$tmp/bin:$PATH" machine_action=reset expect_failure
assert_record pending
: > "$log"
lifecycle
assert_record ready
reject_command 'machine rm'
reject_command 'machine create'

new_fixture reservation missing
inject_record_failure
# A failed reservation must prevent creation.
PATH="$tmp/bin:$PATH" fail_phase=pending expect_failure
reject_command 'machine create'

new_fixture lost-boot-proof missing
inject_record_failure
# If only the boot proof write fails, successful enrollment still proves ownership.
PATH="$tmp/bin:$PATH" fail_phase=enrollment lifecycle 2> "$tmp/error"
assert_contains 'could not save boot identity' "$tmp/error"
assert_record ready

new_fixture enrollment missing
touch "$tmp/fail-enroll"
expect_failure
rm "$tmp/fail-enroll"
assert_equal "$(cat "$tmp/instance")" "$(awk '$1 == "pending" && NF == 5 {print $5}' "$record")"
mv "$tmp/instance" "$tmp/first-boot"
echo nix-builder-other > "$tmp/instance"
: > "$log"
expect_failure
reject_command 'exec --user 0:0 -i'
reject_command 'bootstrap'
reject_command 'machine rm'
mv "$tmp/first-boot" "$tmp/instance"
lifecycle
assert_record ready
reject_command 'machine create'

# A delayed first creation must hold the lock across the entire transition.
for other in start stop reset; do
  new_fixture "lock-$other" missing
  touch "$tmp/hold"
  lifecycle &
  first=$!
  for ((i = 0; i < 100; i++)); do
    if [ -f "$tmp/creating" ]; then break; fi
    sleep 0.05
  done
  [ -f "$tmp/creating" ] || fail "First request never entered creation"
  if "$flock_bin" -n -E 42 8 8< "$runtime_dir/lifecycle.lock"; then
    fail 'Creation released the lifecycle lock early'
  else
    assert_equal 42 "$?"
  fi
  machine_action="$other" lifecycle &
  second=$!
  rm "$tmp/hold" "$tmp/creating"
  wait "$first"
  wait "$second"
  if [ "$other" = stop ]; then assert_equal stopped "$(cat "$tmp/machine")"; fi
  if [ "$other" != reset ]; then
    assert_equal 1 "$(grep -c '^machine create ' "$log")"
  else
    assert_equal 2 "$(grep -c '^machine create ' "$log")"
  fi
done

new_fixture stop-stale ready
machine_request=obsolete machine_action=stop expect_failure
[ ! -s "$log" ] || fail "Stale request reached the runtime"

new_fixture stop-unverified ready
rm "$tmp/disk-id"
machine_action=stop expect_refusal

new_fixture stop ready
machine_action=stop lifecycle
assert_equal stopped "$(cat "$tmp/machine")"
: > "$log"
machine_action=stop lifecycle
reject_command 'machine run'
reject_command 'machine create'
echo 'container machine lifecycle tests passed'
