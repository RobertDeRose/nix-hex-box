#!/bin/sh
# Model Apple machine commands against one isolated fixture directory.
set -eu
: "${machine_name:?}"
cd "${fixture:?}"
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
      *bootstrap-version*)
        [ ! -f transport-failure ] || exit 8
        shift 4
        exec /bin/sh -s live boot-id "$1" "$2" incomplete
        ;;
      */bin/sh\ -s)
        if [ -f swap-after-boot ]; then
          echo "$machine_name-replacement" > instance
          echo replacement-boot > boot-id
        fi
        ;;
      *bootstrap)
        read -r policy
        echo bootstrap >> log
        echo "$policy" > version
        if [ -f delayed ]; then echo "$policy $(cat boot-id)" > live; fi
        [ ! -f interrupt ]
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
