# Default folders of vmq, per host operating system, and the hand-over to the installed vmq (vmq_installed). bin/vmq,
# bin/vmq-main and lib/vmq.zsh source this file, and the mod reads the folders through `vmq paths --json`, so the defaults are
# written here only.
#   VMQ_DATA   target list, hosts.tsv, queue, reservations.tsv, the vmq-main lock
#   VMQ_CACHE  the mod's shared read cache (status.json) and the installed vmq folder (installed-path, vmq_installed)
# macOS: ~/Library/Application Support/vmq and ~/Library/Caches/vmq.
# Windows (Git Bash, OSTYPE cygwin or msys): %LOCALAPPDATA%\vmq and %LOCALAPPDATA%\vmq\cache, written as MSYS paths (/c/Users/…).
# Linux and others: $XDG_DATA_HOME/vmq (default ~/.local/share/vmq) and $XDG_CACHE_HOME/vmq (default ~/.cache/vmq), the XDG Base
# Directory locations. A value already in the environment is kept.
if [[ $OSTYPE == darwin* ]]; then
  VMQ_DATA=${VMQ_DATA:-$HOME/Library/Application Support/vmq}
  VMQ_CACHE=${VMQ_CACHE:-$HOME/Library/Caches/vmq}
elif [[ $OSTYPE == (cygwin|msys)* && -n ${LOCALAPPDATA:-} ]]; then
  VMQ_DATA=${VMQ_DATA:-$(cygpath -u "$LOCALAPPDATA")/vmq}
  VMQ_CACHE=${VMQ_CACHE:-$VMQ_DATA/cache}
else
  VMQ_DATA=${VMQ_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/vmq}
  VMQ_CACHE=${VMQ_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/vmq}
fi

# The installed vmq: vmq_installed <plugin folder of the running code> → 0 with the installed plugin folder in REPLY when the
# running code must hand over to it, else 1. bin/vmq and bin/vmq-main exec the same file there, and lib/vmq.zsh sources it.
# Why: a Claude Code session keeps the plugin version it started with, and `claude --bg` sessions inherit the PATH of the shell
# that opened them with the session's own plugin bin/ after it, so the first vmq on PATH could be any version still in the
# plugin cache (on 2026-12-16 a `vmq run` ran from 0.4.0 while 0.4.6 was installed). Handing over makes every vmq process that
# starts after `claude plugin update` run the installed code, whatever session started it.
# The installed folder is the installPath of the user-scope entry of vmq@vmq in <Claude config folder>/plugins/installed_plugins.json
# (config folder: CLAUDE_CONFIG_DIR, default ~/.claude). jq reads it only when that file's modification time differs from the one
# kept in $VMQ_CACHE/installed-path (one line, tab-separated: modification time, that file, the folder), so a command does not
# start jq each time. The modification time counts whole seconds, so a second write within the same second keeps it: a file
# written less than 2 s ago is read with jq each time and not kept, so a kept line always names the last write.
# No hand-over (1) when:
# - VMQ_HOME is set: the user chose that copy (README "Using it from a project's tools").
# - VMQ_INSTALLED is set: this process is the hand-over itself. It is unset here, so commands this process starts check again.
# - The running folder is not under <config folder>/plugins/cache/: a development checkout or a test copy.
# - There is no installed entry, jq is missing, or the installed folder has no bin/ or is the running folder.
vmq_installed() {
  local self=${1:A} conf json cache line rest root
  local -a st
  REPLY=
  [[ -z ${VMQ_HOME:-} ]] || return 1
  [[ -z ${VMQ_INSTALLED:-} ]] || { unset VMQ_INSTALLED; return 1 }
  conf=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
  [[ $OSTYPE == (cygwin|msys)* && $conf == [A-Za-z]:* ]] && conf=$(cygpath -u -- "$conf")
  [[ $self == ${conf:A}/plugins/cache/* ]] || return 1
  zmodload -F zsh/stat b:zstat && zmodload -F zsh/datetime p:EPOCHSECONDS || return 1
  json=${conf:A}/plugins/installed_plugins.json
  zstat -A st +mtime -- $json 2>/dev/null || return 1
  cache=$VMQ_CACHE/installed-path
  [[ -r $cache ]] && line=$(<$cache) 2>/dev/null && rest=${line#*$'\t'} || line=
  if [[ -n $line && ${line%%$'\t'*} == ${st[1]} && ${rest%%$'\t'*} == $json ]]; then
    root=${rest#*$'\t'}
  else
    root=$(jq -r '[.plugins["vmq@vmq"][]? | select(.scope == "user") | .installPath][0] // empty' "$json" 2>/dev/null) || return 1
    [[ $OSTYPE == (cygwin|msys)* && -n $root ]] && root=$(cygpath -u -- "$root")
    if (( st[1] < EPOCHSECONDS - 1 )); then
      [[ -d $VMQ_CACHE ]] || mkdir -p -- $VMQ_CACHE 2>/dev/null
      print -r -- "${st[1]}"$'\t'"$json"$'\t'"$root" >| $cache 2>/dev/null
    fi
  fi
  [[ -n $root && -d $root/bin && ${root:A} != $self ]] || return 1
  REPLY=${root:A}
}
