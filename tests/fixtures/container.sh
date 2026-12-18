#!/bin/sh
# Model Apple machine commands against one isolated fixture directory.
set -eu
: "${machine_name:?}"
# shellcheck source=/dev/null
. "${guest_sources:?}/layout.sh"
cd "${fixture:?}"
echo "$*" >> log
start_instance() {
  echo running > machine
  echo "$machine_name-$$" > instance
  echo "boot-$$" > boot-id
}

# Execute the production stdin script, mapping named guest paths to the
# fixture. Preserve policy arguments without assuming their positions.
guest_shell() {
  [ "$1" = /bin/sh ] && [ "$2" = -s ] || exit 3
  shift 2
  for argument; do
    shift
    case "$argument" in
      "${disk_marker:?}") argument=$fixture/disk-id ;;
      "${active_marker:?}") argument=$fixture/live ;;
      /proc/sys/kernel/random/boot_id) argument=$fixture/boot-id ;;
      /*)
        echo "Unexpected guest path $argument" >&2
        exit 3
        ;;
    esac
    set -- "$@" "$argument"
  done
  exec /bin/sh -s "$@"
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
    if [ -f slow ]; then
      rm slow
      exit 124
    fi
    case "$(cat machine)" in
      missing)
        echo "Error: notFound: container machine with ID $3 not found" >&2
        exit 1
        ;;
      unavailable)
        echo "service not found" >&2
        exit 1
        ;;
      unknown) echo 'bad JSON' ;;
      ambiguous) printf '%s\n' '{"status":"running"}' '{"status":"stopped"}' ;;
      timeout) exit 124 ;;
      starting) echo '{"status":"starting"}' ;;
      *) printf '[{"id":"%s","status":"%s","containerId":"%s","image":{"reference":"%s"}}]\n' "$3" "$(cat machine)" "$(cat instance)" "$(cat image-ref)" ;;
    esac
    ;;
  "machine create")
    [ "$(cat machine)" = missing ] || exit 2
    if [ -f reject-create ]; then
      echo 'invalid memory size' >&2
      exit 2
    fi
    if [ -f hold ]; then
      touch creating
      while [ -f hold ]; do sleep 0.05; done
    fi
    start_instance
    cp instance created-instance
    echo "$3" > image-ref
    if [ -f replaced ]; then
      echo example/builder:latest > image-ref
      echo "$machine_name-other" > instance
    fi
    rm -f disk-id
    echo initial > version
    if [ -f late-success ]; then exit 1; fi
    ;;
  "machine stop")
    echo stopped > machine
    rm -f stale
    ;;
  "stop "*)
    [ "$2" = "$(cat instance)" ] || exit 1
    echo stopped > machine
    rm -f stale
    ;;
  "exec "*)
    shift
    user=
    interactive=
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --user)
          user=$2
          shift 2
          ;;
        -i)
          interactive=1
          shift
          ;;
        *) break ;;
      esac
    done
    [ "$user" = 0:0 ] && [ "$1" = "$(cat instance)" ] || exit 1
    shift
    if [ "$1" = /bin/sh ]; then
      [ -n "$interactive" ] && [ ! -f fail-enroll ] || exit 1
      guest_shell "$@"
    fi
    if [ -f swap-on-read ]; then echo "$machine_name-replacement" > instance; fi
    [ "$1" = /bin/cat ] || exit 3
    case "$2" in
      "${legacy_host_public_key:?}") cat guest-key ;;
      "${disk_marker:?}") cat disk-id ;;
      *) exit 3 ;;
    esac
    ;;
  "machine rm")
    if [ -f uncertain-removal ]; then
      touch slow
      exit 1
    fi
    if [ -f busy ]; then
      rm busy
      exit 1
    fi
    if [ -f cannot-remove ]; then exit 2; fi
    echo missing > machine
    if [ -f late-remove ]; then exit 9; fi
    ;;
  "machine run")
    [ ! -f stale ] || exit 1
    shift 2
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --root | -i) shift ;;
        -n)
          [ "$2" = "$machine_name" ] || exit 1
          shift 2
          ;;
        *) break ;;
      esac
    done
    if [ "$(cat machine)" = stopped ]; then
      start_instance
      if [ -f delayed ] && [ "$1" = true ]; then
        rm delayed
        (
          sleep 0.4
          echo "$(cat version) $(cat boot-id)" > live
        ) < /dev/null > /dev/null 2>&1 &
      else
        echo "$(cat version) $(cat boot-id)" > live
      fi
    fi
    case "$*" in
      *" ${active_marker:?} "*)
        [ ! -f transport-failure ] || exit 8
        guest_shell "$@"
        ;;
      */bin/sh\ -s)
        if read -r policy; then
          echo bootstrap >> log
          echo "$policy" > version
          if [ -f delayed ]; then echo "$policy $(cat boot-id)" > live; fi
          [ ! -f interrupt ]
        elif [ -f swap-after-boot ]; then
          echo "$machine_name-replacement" > instance
          echo replacement-boot > boot-id
        fi
        ;;
      *true) ;;
      *) exit 3 ;;
    esac
    ;;
  *)
    echo "Unexpected fake command: $*" >&2
    exit 4
    ;;
esac
