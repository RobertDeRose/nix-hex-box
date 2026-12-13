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
if bash_candidates builder logs boot '' | grep -Fq '<LINES>'; then exit 1; fi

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

zsh_candidates docto | grep -Fx doctor

fish_candidates() {
  # shellcheck disable=SC2016
  fish -N -c 'source assets/completions/hb.fish; complete -C "hb $argv"' "$*"
}
if fish_candidates builder status '' | grep -Eq '^(boot|idle|readiness)$'; then exit 1; fi
if fish_candidates builder ssh help '' | grep -Eq '^(builder|doctor|logs)$'; then exit 1; fi

for shell in bash zsh fish; do
  top=$("${shell}_candidates" '')
  builder=$("${shell}_candidates" builder '')
  logs=$("${shell}_candidates" builder logs '')
  for name in builder doctor; do grep -Fxq "$name" <<< "$top"; done
  [ "$("${shell}_candidates" help '' | sort)" = "$(printf 'builder\ndoctor')" ]
  "${shell}_candidates" builder help '' | grep -Fxq logs
  "${shell}_candidates" doctor help '' | grep -Fxq dns
  for name in status logs test repair reset gc inspect ssh; do grep -Fxq "$name" <<< "$builder"; done
  for name in boot idle readiness; do
    grep -Fxq "$name" <<< "$logs"
    if grep -Fxq "$name" <<< "$builder"; then exit 1; fi
  done
done
echo 'hb completion tests passed'
