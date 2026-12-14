# Keep this completion in sync with the commands in scripts/hb.sh.
# shellcheck shell=bash disable=SC2207
# Complete hb commands, subcommands, and options for bash.
_hb() {
  local cur prev cmd subcmd

  COMPREPLY=()
  cur="${COMP_WORDS[COMP_CWORD]}"
  if [ "$COMP_CWORD" -gt 0 ]; then
    prev="${COMP_WORDS[COMP_CWORD - 1]}"
  else
    prev=""
  fi
  cmd="${COMP_WORDS[1]:-}"
  subcmd="${COMP_WORDS[2]:-}"

  if [ "$COMP_CWORD" -eq 1 ]; then
    COMPREPLY=($(compgen -W "builder doctor help --help -h" -- "$cur"))
    return 0
  fi

  case "$cmd" in
    builder)
      if [ "$COMP_CWORD" -eq 2 ]; then
        COMPREPLY=($(compgen -W "status logs test repair reset gc inspect ssh help" -- "$cur"))
        return 0
      fi

      case "$subcmd" in
        logs)
          case "$prev" in
            -n | --lines)
              return 0
              ;;
          esac

          local targets='idle readiness boot' word
          for word in "${COMP_WORDS[@]:3:COMP_CWORD-3}"; do
            if [[ " $targets " == *" $word "* ]]; then
              targets=''
              break
            fi
          done
          if [ -n "$targets" ] && [ "${cur#-}" = "$cur" ]; then
            COMPREPLY=($(compgen -W "$targets" -- "$cur"))
            return 0
          fi

          COMPREPLY=($(compgen -W "-f --follow -n --lines -h --help" -- "$cur"))
          return 0
          ;;
        help)
          COMPREPLY=($(compgen -W "status logs test repair reset gc inspect ssh" -- "$cur"))
          return 0
          ;;
        ssh)
          return 0
          ;;
      esac

      return 0
      ;;
    doctor)
      if [ "$COMP_CWORD" -eq 2 ]; then
        COMPREPLY=($(compgen -W "runtime dns host help" -- "$cur"))
        return 0
      fi

      if [ "$subcmd" = help ]; then
        COMPREPLY=($(compgen -W "runtime dns host" -- "$cur"))
        return 0
      fi

      return 0
      ;;
    help)
      COMPREPLY=($(compgen -W "builder doctor" -- "$cur"))
      return 0
      ;;
  esac
}

complete -F _hb hb
