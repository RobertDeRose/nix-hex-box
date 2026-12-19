# Keep this completion in sync with the commands in scripts/hb.sh.
# shellcheck shell=bash disable=SC2207
# Complete hb commands, subcommands, and options for bash.
_hb() {
  local cur prev cmd subcmd
  local groups="builder doctor" builder="status logs test repair reset gc inspect ssh" doctor="runtime dns host"

  COMPREPLY=()
  cur="${COMP_WORDS[COMP_CWORD]}"
  prev="${COMP_WORDS[COMP_CWORD - 1]:-}"
  cmd="${COMP_WORDS[1]:-}"
  subcmd="${COMP_WORDS[2]:-}"

  if [ "$COMP_CWORD" -eq 1 ]; then
    COMPREPLY=($(compgen -W "$groups help --help -h --version -V" -- "$cur"))
    return 0
  fi

  case "$cmd" in
    builder)
      if [ "$COMP_CWORD" -eq 2 ]; then
        COMPREPLY=($(compgen -W "$builder help" -- "$cur"))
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
          COMPREPLY=($(compgen -W "$builder" -- "$cur"))
          return 0
          ;;
      esac

      return 0
      ;;
    doctor)
      if [ "$COMP_CWORD" -eq 2 ]; then
        COMPREPLY=($(compgen -W "$doctor help" -- "$cur"))
        return 0
      fi

      if [ "$subcmd" = help ]; then
        COMPREPLY=($(compgen -W "$doctor" -- "$cur"))
        return 0
      fi

      return 0
      ;;
    help)
      COMPREPLY=($(compgen -W "$groups" -- "$cur"))
      return 0
      ;;
  esac
}

complete -F _hb hb
