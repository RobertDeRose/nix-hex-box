#!/usr/bin/env bash
# Check completion contexts and prefixes, including invalid suggestions.
set -eo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck disable=SC1091
source assets/completions/hb.bash
complete -p hb > /dev/null

bash_candidates() {
  COMP_WORDS=(hb "$@")
  COMP_CWORD=$#
  _hb
  printf '%s\n' "${COMPREPLY[@]}"
}

[ "$(bash_candidates doc)" = doctor ]
[ "$(bash_candidates build)" = builder ]
if grep -Fq '<LINES>' <<< "$(bash_candidates builder logs boot '')"; then exit 1; fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix build --out-link "$tmp/hb" .#hb-parser
cp assets/completions/hb.zsh "$tmp/_hb"
# The zsh _describe stub returns the whole array without filtering prefixes.
zsh_candidates() {
  COMPLETION_DIR="$tmp" zsh -fc '
    fpath=("$COMPLETION_DIR" $fpath)
    autoload -U _hb
    _describe() { print -l -- "${(@P)2}"; }
    words=(hb "$@")
    CURRENT=${#words}
    _hb
  ' zsh "$@"
}

fish_candidates() {
  # shellcheck disable=SC2016
  fish -N -c 'source assets/completions/hb.fish; complete -C "hb $argv"' "$*"
}
# Compare every choice with the shipped parser, including both command groups.
commands() {
  bash "$tmp/hb" "$@" --help | awk '/^COMMANDS:/{list=1;next} list && NF {print $1}'
}

# Derive the short and long forms of each flag from the installed parser.
flags() {
  bash "$tmp/hb" "$@" --help | awk '/^  -/ { sub(/,/, "", $1); print $1; print $2 }'
}

targets=$(bash "$tmp/hb" builder logs --help | sed -n 's/.*possible values: \([^]]*\)].*/\1/p' | tr -d ' ' | tr , '\n')
log_flags=$(flags builder logs)
top_flags=$(flags | sort)
groups=$(commands)
[ -n "$groups" ] && [ -n "$targets" ] && [ -n "$log_flags" ] && [ -n "$top_flags" ] || exit 1

# Compare complete lists, so adding or removing a command requires matching completions.
check_choices() {
  local expected=$1 actual
  shift
  actual=$("${shell}_candidates" "$@")
  if ! diff -u <(printf '%s\n' "$expected" | sort) <(printf '%s\n' "$actual" | sort); then
    echo "$shell completion mismatch at hb $*" >&2
    exit 1
  fi
}

for shell in bash zsh fish; do
  top=$("${shell}_candidates" '')
  top_commands=$(grep -v '^-' <<< "$top")
  diff -u <(printf '%s\n' "$groups" help | sort) <(sort <<< "$top_commands")
  # Fish lists options only after a dash. The zsh stub also lists commands.
  options=$("${shell}_candidates" - | grep '^-' | sort)
  diff -u <(echo "$top_flags") <(echo "$options")
  check_choices "$groups" help ''
  for group in $groups; do
    names=$(commands "$group")
    check_choices "$(printf '%s\n' "$names" help)" "$group" ''
    check_choices "$names" "$group" help ''
  done
  check_choices "$targets" builder logs ''
  check_choices "$targets" builder logs -n 5 ''
  check_choices "$targets" builder logs --follow --lines 5 ''
  check_choices "$log_flags" builder logs -
  check_choices '' builder logs -n ''
  check_choices '' builder ssh help ''
  check_choices '' builder status ''
  for target in $targets; do
    after=$("${shell}_candidates" builder logs "$target" -n 5 '')
    if grep -Fxf <(printf '%s\n' "$targets") <<< "$after"; then exit 1; fi
  done
done
echo 'hb completion tests passed'
