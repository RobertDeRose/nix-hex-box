# Keep this completion in sync with the commands in scripts/hb.sh.
complete -c hb -f

set -l builder 'status logs test repair reset gc inspect ssh'
set -l doctor 'runtime dns host'
complete -c hb -n 'not __fish_seen_subcommand_from builder doctor help' -a 'builder doctor help'
complete -c hb -n "__fish_seen_subcommand_from builder; and not __fish_seen_subcommand_from $builder help" -a "$builder help"
complete -c hb -n "__fish_seen_subcommand_from doctor; and not __fish_seen_subcommand_from $doctor help" -a "$doctor help"

# Match the command position so remote SSH arguments cannot enable log flags.
function __hb_builder_logs
    set -l words (commandline -opc)
    test "$words[2]" = builder; and test "$words[3]" = logs
end

complete -c hb -n '__hb_builder_logs; and not __fish_seen_subcommand_from idle readiness boot' -a 'idle readiness boot'
complete -c hb -n __hb_builder_logs -l follow -s f
complete -c hb -n __hb_builder_logs -l lines -s n -r
