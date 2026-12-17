#!/bin/zsh
# Hand-over test: tests/handoff.zsh <vmq path> <test folder>. A Claude Code config folder is made in the test folder
# (CLAUDE_CONFIG_DIR) with two copies of this vmq in its plugin cache, versions 0.4.9 and 0.5.0, and installed_plugins.json
# naming one of them. Sees which code runs (vmq paths prints root and version; vmq_installed in lib/paths.zsh):
#   1 bin/vmq of the copy not installed runs the installed one; the installed one runs itself
#   2 no hand-over with VMQ_HOME set, or from a folder outside the plugin cache (this checkout)
#   3 lib/vmq.zsh of the copy not installed reads the installed lib; VMQ_INSTALLED does not reach the commands it starts
#   4 a command that the handed-over vmq run starts checks again
#   5 jq reads installed_plugins.json once; later calls read $VMQ_CACHE/installed-path until that file changes. A file written
#     less than 2 s ago is read each time (its modification time counts whole seconds)
#   6 bin/vmq-main of the copy not installed runs the installed one
#   7 Git Bash: a Windows CLAUDE_CONFIG_DIR and a Windows installPath (as Claude Code writes them there) work too
set -u
V=${1:?vmq path}; V=${V:A}; D=${2:?test folder}
R=${V:h:h}
rm -rf $D; mkdir -p $D
D=${D:A}
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
native() { if [[ $OSTYPE == (cygwin|msys)* ]]; then cygpath -w -- "$1"; else print -r -- "$1"; fi }
git_bash=0; [[ $OSTYPE == (cygwin|msys)* ]] && git_bash=1

conf=$D/conf
old=$conf/plugins/cache/vmq/vmq/0.4.9 new=$conf/plugins/cache/vmq/vmq/0.5.0
for c in $old $new; do
  mkdir -p $c
  cp -R $R/bin $R/lib $R/examples $R/.claude-plugin $c/
  jq --arg v ${c:t} '.version = $v' $R/.claude-plugin/plugin.json > $c/.claude-plugin/plugin.json
done
# The installed copy's vmq-main says which copy ran in its usage line
f=$new/bin/vmq-main; c=$(<$f); print -r -- "${c/usage: vmq-main/usage (copy 0.5.0): vmq-main}" > $f
# installed_plugins.json naming a copy: install <copy folder>
install() { jq -n --arg p "$(native $1)" --arg v ${1:t} '{version: 2, plugins: {"vmq@vmq": [{scope: "user", installPath: $p, version: $v}]}}' > $conf/plugins/installed_plugins.json }
install $new
export CLAUDE_CONFIG_DIR=$conf VMQ_CACHE=$D/cache VMQ_DATA=$D/data VMQ_REGISTRY=$D/resources.tsv VM_QUEUE_DIR=$D/q VM_QUEUE_OWNER=T
unset VMQ_HOME VMQ_INSTALLED
print -l "S1	127.0.0.1	build" > $VMQ_REGISTRY
# The root and version vmq paths prints: ran <vmq…> → REPLY "<root> <version>"
ran() {
  local out root version
  local -a l
  out=$("$@" paths 2>/dev/null); l=(${(f)out})
  root=${(M)l:#root$'\t'*} version=${(M)l:#version$'\t'*}
  REPLY="${root#root$'\t'} ${version#version$'\t'}"
}
# jq on PATH writes each call to a log
mkdir -p $D/countbin
print -l '#!/bin/sh' "echo jq >> $D/jq.log" "exec $(command -v jq) \"\$@\"" > $D/countbin/jq; chmod +x $D/countbin/jq
export PATH=$D/countbin:$PATH

# 1
ran $old/bin/vmq
check "1. bin/vmq of 0.4.9 (not installed) runs 0.5.0 (got $REPLY)" '[[ $REPLY == "$new 0.5.0" ]]'
ran $new/bin/vmq
check "1. bin/vmq of 0.5.0 (installed) runs itself (got $REPLY)" '[[ $REPLY == "$new 0.5.0" ]]'

# 2
VMQ_HOME=$old ran $old/bin/vmq
check "2. with VMQ_HOME set, bin/vmq of 0.4.9 runs itself (got $REPLY)" '[[ $REPLY == "$old 0.4.9" ]]'
ran $R/bin/vmq
check "2. this checkout (outside the plugin cache) runs itself (got ${REPLY%% *})" '[[ ${REPLY%% *} == $R ]]'

# 3
out=$(zsh -c "source ${(q)old}/lib/vmq.zsh; print -r -- \$VMQ_ROOT \$VMQ_VERSION; zsh -c 'print -r -- \${VMQ_INSTALLED:-unset}'")
want="$new 0.5.0"$'\n'unset
check "3. sourcing lib/vmq.zsh of 0.4.9 reads 0.5.0's, and a command started after it does not get VMQ_INSTALLED (got ${out//$'\n'/ | })" '[[ $out == $want ]]'

# 4. The command of a run started from 0.4.9 calls bin/vmq of 0.4.9 again; it too runs 0.5.0
out=$($old/bin/vmq run S1 -- zsh -c "print -r -- \${VMQ_INSTALLED:-unset}; $old/bin/vmq paths" 2>/dev/null)
check "4. a run's command does not get VMQ_INSTALLED, and its own bin/vmq of 0.4.9 runs 0.5.0" '[[ ${${(f)out}[1]} == unset ]] && print -r -- $out | grep -qx "version	0.5.0"'

# 5. installed_plugins.json is set 10 s back, as an install some time ago
age10() { touch -t $(zsh -c 'zmodload zsh/datetime; strftime "%Y%m%d%H%M.%S" $(( EPOCHSECONDS - 10 ))') -- $conf/plugins/installed_plugins.json }
age10
rm -f $D/jq.log $VMQ_CACHE/installed-path
ran $old/bin/vmq; ran $old/bin/vmq; ran $new/bin/vmq
jqn=$(grep -c . $D/jq.log 2>/dev/null)
check "5. three calls read installed_plugins.json with jq once (got ${jqn:-0})" '(( jqn == 1 ))'
IFS=$'\t' read -r cm cj cr < $VMQ_CACHE/installed-path
check "5. installed-path holds the file's modification time, the file and the installed folder" '[[ $cm == <-> && $cj == $conf/plugins/installed_plugins.json && ${cr:A} == $new ]]'
# A plugin update writes installed_plugins.json again: here it names 0.4.9, then 0.5.0 again within the same second
install $old
rm -f $D/jq.log
ran $new/bin/vmq
jqn=$(grep -c . $D/jq.log 2>/dev/null)
check "5. after installed_plugins.json changed, jq reads it (got ${jqn:-0}) and bin/vmq of 0.5.0 runs 0.4.9 (got $REPLY)" '(( jqn == 1 )) && [[ $REPLY == "$old 0.4.9" ]]'
install $new
ran $old/bin/vmq
check "5. written again within the same second, bin/vmq of 0.4.9 runs 0.5.0 (got $REPLY)" '[[ $REPLY == "$new 0.5.0" ]]'

# 6
$old/bin/vmq-main --no-such-option 2>$D/err6 >/dev/null; rc=$?
check "6. bin/vmq-main of 0.4.9 runs 0.5.0's (exit code 2, got $rc, with 0.5.0's usage line)" '(( rc == 2 )) && grep -q "usage (copy 0.5.0)" $D/err6'

# 7
if (( git_bash )); then
  CLAUDE_CONFIG_DIR=$(cygpath -w $conf) ran $old/bin/vmq
  check "7. Git Bash: a Windows CLAUDE_CONFIG_DIR, bin/vmq of 0.4.9 runs 0.5.0 (got $REPLY)" '[[ $REPLY == "$new 0.5.0" ]]'
else
  print "skipped: 7. Windows paths are for Git Bash"
fi

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
