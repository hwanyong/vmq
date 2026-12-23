#!/bin/zsh
# Version check of the calling tool: tests/tool-version.zsh <vmq path> <test folder>. Makes a git repository in the test folder.
# main has a fix and .vmq-required names it. "new" has the commit, "old" was branched before it, "same" is old with that path
# checked out from main, "own" has the commit and its own change to that path. git is a function here that fails for the subcommand in FAIL, the first FAILS times.
#   1 the answers without a failure, also outside a repository, in .git, without main and without the list
#   2 git fails once: the same answers. In 0.5.5 a failed merge-base refused new, and a failed read of the list let old pass
#   3 git keeps failing: refused, with git's stderr and without "missing commit"
#   4 a broken repository (not a made-up exit code) is refused, not taken as no repository
#   5 vmq_require refuses a tool that could not be checked before it reads the queue
#   6 the check does not end a script under set -e and set -u
#   7 text after a NUL byte in the list is not read as git's exit code (zsh arithmetic runs a $(…) in it)
set -u
V=${1:?vmq path}; V=${V:A}; D=${2:?test folder}
R=${V:h:h}
rm -rf $D; mkdir -p $D; D=${D:A}
print -l "T1	127.0.0.1	server,proj	-" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv VM_QUEUE_DIR=$D/q VM_QUEUE_OWNER=A
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset VM_QUEUE_TICKET VM_QUEUE_LABEL VM_QUEUE_INTERNAL VM_QUEUE_HOLD_MAX VMQ_REQUIRED_REF GIT_DIR GIT_WORK_TREE
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
source $R/lib/vmq.zsh
VMQ_TOOL_GIT_WAIT=1

g() { command git -C $D/$1 -c user.name=t -c user.email=t@example.com -c core.autocrlf=false "${@[2,-1]}" >/dev/null 2>&1 || { print -u2 -r -- "setup failed: git $*"; exit 2 } }
mkdir $D/new $D/plain
g new init; g new symbolic-ref HEAD refs/heads/main
mkdir $D/new/tools; print old > $D/new/tools/vm.sh; g new add .; g new commit -m base
g new worktree add -b old $D/old; g new worktree add -b same $D/same
print fixed > $D/new/tools/vm.sh; g new commit -am fix
fix=$(command git -C $D/new rev-parse HEAD)
print -r -- "# commit, paths, note"$'\n\n'"$fix	tools	the fix" > $D/new/.vmq-required
g new add .; g new commit -m list
g same checkout main -- tools
g new worktree add -b own $D/own; print own >> $D/own/tools/vm.sh; g own commit -am own

git() {
  local a
  for a in "$@"; do
    [[ $a == ${FAIL:-} ]] && (( $(wc -l < $D/failed) < FAILS )) && { print x >> $D/failed; print -u2 "fatal: made-up read error"; return 128 }
  done
  command git "$@"
}
# tool <folder> [subcommand that fails] [times] → rc, $D/err
tool() { VMQ_CALLER=$1/tools/vm.sh VMQ_CALLER_DIR=$1 FAIL=${2:-} FAILS=${3:-0}; : > $D/failed; vmq_tool_current >$D/out 2>$D/err && rc=0 || rc=$? }
passed='(( rc == 0 )) && [[ ! -s $D/err && ! -s $D/out ]]'
lacks='(( rc == 1 )) && grep -q "missing commit: $fix the fix" $D/err'
unread='(( rc == 1 )) && grep -q "git could not read" $D/err && grep -q "git: fatal: made-up read error" $D/err && ! grep -q "missing commit" $D/err'

# 1
tool $D/new/tools; check "1. a tool with the commit passes (got $rc)" $passed
tool $D/old/tools; check "1. a tool without it is refused with the commit (got $rc)" $lacks
tool $D/same/tools; check "1. a tool without it whose paths equal main passes (got $rc)" $passed
tool $D/plain; check "1. a folder outside a repository passes (got $rc)" $passed
tool $D/new/.git/hooks; check "1. a hook in .git passes (got $rc)" $passed
VMQ_REQUIRED_REF=none; tool $D/old/tools; check "1. a repository without that branch passes (got $rc)" $passed
VMQ_REQUIRED_REF=old; tool $D/old/tools; check "1. a branch without the list passes (got $rc)" $passed
unset VMQ_REQUIRED_REF
g new checkout -b nopath; print -r -- "$fix		no paths" > $D/new/.vmq-required; g new commit -am nopath; g new checkout main
VMQ_REQUIRED_REF=nopath; tool $D/old/tools; check "1. a line without paths is judged by its commit alone (got $rc)" '(( rc == 1 )) && grep -q "missing commit: $fix no paths" $D/err'
unset VMQ_REQUIRED_REF

# 2 and 3
for sub in rev-parse for-each-ref ls-tree cat-file merge-base diff; do
  tool $D/old/tools $sub 1; check "2. $sub fails once, tool without the commit: refused with the commit (got $rc)" "$lacks && [[ -s \$D/failed ]]"
  tool $D/old/tools $sub 9; check "3. $sub keeps failing, tool without the commit: refused as unread (got $rc)" $unread
done
for sub in rev-parse for-each-ref ls-tree cat-file merge-base; do
  tool $D/new/tools $sub 1; check "2. $sub fails once, tool with the commit: passes (got $rc)" "$passed && [[ -s \$D/failed ]]"
done
tool $D/own/tools; check "1. a tool with the commit and its own change passes (got $rc)" $passed
tool $D/own/tools merge-base 1; check "2. merge-base fails once, the same tool: passes (got $rc)" "$passed && [[ -s \$D/failed ]]"
tool $D/own/tools merge-base 9; check "3. merge-base keeps failing, the same tool: refused as unread (got $rc)" $unread
tool $D/new/tools merge-base 9; check "3. merge-base keeps failing and the paths equal main: passes (got $rc)" $passed
tool $D/same/tools diff 1; check "2. diff fails once, paths equal to main: passes (got $rc)" "$passed && [[ -s \$D/failed ]]"

# 4
mv $D/new/.git/HEAD $D/HEAD; tool $D/new/tools; mv $D/HEAD $D/new/.git/HEAD
check "4. a repository without HEAD is refused as unread (got $rc)" '(( rc == 1 )) && grep -q "git could not read" $D/err && grep -q "git: fatal: not a git repository" $D/err'

# 5
$V acquire T1 >/dev/null 2>&1
VMQ_CALLER=$D/old/tools/vm.sh VMQ_CALLER_DIR=$D/old/tools FAIL=ls-tree FAILS=9; : > $D/failed
vmq_require T1 2>$D/err && rc=0 || rc=$?
check "5. vmq_require with a turn and git failing: 1 (got $rc)" $unread
VMQ_CALLER_DIR=$D/new/tools FAILS=0; vmq_require T1 2>$D/err && rc=0 || rc=$?
check "5. the same with git answering and the commit there: 0 (got $rc)" '(( rc == 0 ))'
$V release T1 >/dev/null 2>&1

# 7
g new checkout -b nulbyte; printf '#\0path[$(touch %s/ran)1]\0x\n%s\ttools\tthe fix\n' $D $fix > $D/new/.vmq-required; g new commit -am nulbyte; g new checkout main
VMQ_REQUIRED_REF=nulbyte; tool $D/old/tools; check "7. a list with a NUL byte: nothing in it runs and its lines are judged (got $rc)" "[[ ! -e \$D/ran ]] && $lacks"
unset VMQ_REQUIRED_REF

# 6
zsh -c 'set -eu; source "$1/lib/vmq.zsh"; VMQ_CALLER_DIR=$2; vmq_tool_current; print end' zsh $R $D/same/tools >$D/out 2>$D/err; rc=$?
check "6. a script under set -eu goes on when merge-base and diff answer 1 and 0 (got $rc)" '(( rc == 0 )) && [[ $(<$D/out) == end && ! -s $D/err ]]'

print "right $ok, wrong $bad"
(( bad == 0 ))
