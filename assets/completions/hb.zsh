#compdef hb
# Keep this completion in sync with the commands in scripts/hb.sh.

local -a top_commands builder_commands builder_help_commands builder_log_targets builder_log_options
local -a doctor_commands doctor_help_commands

top_commands=('builder' 'doctor' 'help' '--help' '-h')
builder_commands=('status' 'logs' 'test' 'repair' 'reset' 'gc' 'inspect' 'ssh' 'help')
builder_help_commands=('status' 'logs' 'test' 'repair' 'reset' 'gc' 'inspect' 'ssh')
builder_log_targets=('idle' 'readiness' 'boot')
builder_log_options=('-f' '--follow' '-n' '--lines' '-h' '--help')
doctor_commands=('runtime' 'dns' 'host' 'help')
doctor_help_commands=('runtime' 'dns' 'host')

if ((CURRENT == 2)); then
  _describe 'command' top_commands
  return
fi

case "$words[2]" in
  builder)
    if ((CURRENT == 3)); then
      _describe 'builder command' builder_commands
      return
    fi

    case "$words[3]" in
      logs)
        case "$words[CURRENT-1]" in
          -n | --lines) return 0 ;;
        esac
        local word
        for word in "${words[@]:3:$((CURRENT - 4))}"; do
          if [[ " ${builder_log_targets[*]} " == *" $word "* ]]; then
            builder_log_targets=()
            break
          fi
        done
        if ((${#builder_log_targets})) && [[ "$words[CURRENT]" != -* ]]; then
          _describe 'log target' builder_log_targets
          return
        fi
        _describe 'option' builder_log_options
        ;;
      help)
        _describe 'builder command' builder_help_commands
        ;;
      ssh)
        return
        ;;
    esac
    ;;
  doctor)
    if ((CURRENT == 3)); then
      _describe 'doctor command' doctor_commands
      return
    fi

    if [[ "$words[3]" == help ]]; then
      _describe 'doctor command' doctor_help_commands
    fi
    ;;
  help)
    local -a help_topics=(builder doctor)
    _describe 'command' help_topics
    ;;
esac
