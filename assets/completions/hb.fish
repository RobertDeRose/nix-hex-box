# Keep this completion in sync with the commands in scripts/hb.sh.
complete -c hb -f

set -l groups 'builder doctor'
set -l targets 'idle readiness boot'
set -l builder 'status logs test repair reset gc inspect ssh'
set -l doctor 'runtime dns host'

# Match the entire command prefix, so an SSH argument like "help" is ignored.
function __hb_at
    set -l words (commandline -opc)
    test (count $words) -eq (math (count $argv) + 1); and test "$words[2..]" = "$argv"
end

complete -c hb -n __hb_at -a "$groups help"
complete -c hb -n __hb_at -l help -s h
complete -c hb -n __hb_at -l version -s V
complete -c hb -n '__hb_at builder' -a "$builder help"
complete -c hb -n '__hb_at doctor' -a "$doctor help"
complete -c hb -n '__hb_at help' -a "$groups"
complete -c hb -n '__hb_at builder help' -a "$builder"
complete -c hb -n '__hb_at doctor help' -a "$doctor"

# Match the command position so remote SSH arguments cannot enable log flags.
function __hb_builder_logs
    set -l words (commandline -opc)
    test "$words[2]" = builder; and test "$words[3]" = logs
end

complete -c hb -n "__hb_builder_logs; and not __fish_seen_subcommand_from $targets" -a "$targets"
complete -c hb -n __hb_builder_logs -l help -s h
complete -c hb -n __hb_builder_logs -l follow -s f
complete -c hb -n __hb_builder_logs -l lines -s n -x
