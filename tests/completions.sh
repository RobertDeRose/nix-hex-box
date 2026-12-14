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
cp assets/completions/hb.zsh "$tmp/_hb"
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
if grep -Eq '^(boot|idle|readiness)$' <<< "$(fish_candidates builder status '')"; then exit 1; fi
if grep -Eq '^(builder|doctor|logs)$' <<< "$(fish_candidates builder ssh help '')"; then exit 1; fi

for shell in bash zsh fish; do
  top=$("${shell}_candidates" '')
  builder=$("${shell}_candidates" builder '')
  logs=$("${shell}_candidates" builder logs '')
  after_lines=$("${shell}_candidates" builder logs -n 5 '')
  after_flags=$("${shell}_candidates" builder logs --follow --lines 5 '')
  after_target=$("${shell}_candidates" builder logs boot -n 5 '')
  [ -z "$("${shell}_candidates" builder logs -n '')" ]
  if grep -Eq '^(-V|--version)$' <<< "$top"; then exit 1; fi
  for name in builder doctor; do grep -Fxq "$name" <<< "$top"; done
  [ "$("${shell}_candidates" help '' | sort)" = "$(printf 'builder\ndoctor')" ]
  grep -Fxq doctor <<< "$("${shell}_candidates" docto)"
  grep -Fxq logs <<< "$("${shell}_candidates" builder help '')"
  grep -Fxq dns <<< "$("${shell}_candidates" doctor help '')"
  for name in status logs test repair reset gc inspect ssh; do grep -Fxq "$name" <<< "$builder"; done
  for name in boot idle readiness; do
    grep -Fxq "$name" <<< "$logs"
    grep -Fxq "$name" <<< "$after_lines"
    grep -Fxq "$name" <<< "$after_flags"
    if grep -Fxq "$name" <<< "$after_target"; then exit 1; fi
    if grep -Fxq "$name" <<< "$builder"; then exit 1; fi
  done
done
echo 'hb completion tests passed'
