#!/bin/zsh
# Functions for scripts: tests/scripts.zsh <vmq path> <test folder>. The queue and the target list are made in the test folder.
# Calls the functions as a project script does, after source lib/vmq.zsh, against "Functions for scripts" in README.md:
#   1 README.md and README.ko.md name the same functions and variables, and each exists in lib/
#   2 vmq_proc_id and vmq_procs_alive answer from the processes of now: a process that ended after the first call is gone at the
#     second, in the same shell, in $(…) and after a vmq function read the queue. In 0.5.0 to 0.5.4 it was still alive
#   3 a ps that fails gives 2 and an empty REPLY, not "ended" (skipped on Git Bash, which reads /proc and runs no ps)
#   4 the two functions leave Q_start, the process list the library read with the queue, as it was
#   5 vmq_chain_of prints the value vmq_proc_id gives, and vmq_chain_mark refuses a process that ended
#   6 vmq_owner, vmq_log, vmq_with_role, vmq_has, vmq_ssh_opts and vmq_ssh_retry return as the table says
#   7 under set -e and set -u a caller that takes the exit code goes on after a process that ended
set -u
V=${1:?vmq path}; V=${V:A}; D=${2:?test folder}
R=${V:h:h}
rm -rf $D; mkdir -p $D
print -l "T1	127.0.0.1	server,proj	-" "T2	127.0.0.2	client,proj	-" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv VM_QUEUE_DIR=$D/q VMQ_HOSTS_FILE=$D/hosts.tsv VM_QUEUE_OWNER=A
unset VM_QUEUE_TICKET VM_QUEUE_LABEL VM_QUEUE_INTERNAL VM_QUEUE_HOLD_MAX
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
source $R/lib/vmq.zsh
source $R/lib/peek.zsh

# 1. The names in the first column of the tables in that section: names <README> <heading> <name pattern> → reply
names() {
  local l in=0
  reply=()
  for l in "${(@f)$(<$1)}"; do
    [[ $l == '### '* || $l == '## '* ]] && { [[ $l == "### $2" ]] && in=1 || in=0 }
    (( in )) && [[ $l =~ "^\\| \`($3)" ]] && reply+=($match[1])
  done
}
names $R/README.md "Functions for scripts" '(vmq|peek)_[a-z_]+'; fn=($reply)
names $R/README.ko.md "스크립트용 함수" '(vmq|peek)_[a-z_]+'; fnko=($reply)
names $R/README.md "Functions for scripts" 'VMQ_[A-Z_]+'; vars=($reply)
names $R/README.ko.md "스크립트용 함수" 'VMQ_[A-Z_]+'; varsko=($reply)
check "1. the READMEs name the same ${#fn} functions and ${#vars} variables" '(( ${#fn} && ${#vars} )) && [[ "$fn" == "$fnko" && "$vars" == "$varsko" ]]'
missing=(); for x in $fn; do (( $+functions[$x] )) || missing+=($x); done
check "1. every function in the table exists (missing: ${missing:-none})" '(( ${#missing} == 0 ))'
# VMQ_SSH_ERR exists only while vmq_ssh_retry runs (check 6)
missing=(); for x in $vars; do [[ $x == VMQ_SSH_ERR ]] || (( ${(P)+x} )) || missing+=($x); done
check "1. every variable in the table exists (missing: ${missing:-none})" '(( ${#missing} == 0 ))'

# 2
sleep 60 & p=$!
sleep 60 & p2=$!
vmq_proc_id $p; rc=$? id=$REPLY
vmq_proc_id $p2; id2=$REPLY
check "2. vmq_proc_id of a live process: 0 (got $rc), <PID>@<start> ($id)" '(( rc == 0 )) && [[ $id == $p@?* ]]'
sub=$(vmq_proc_id $p && print -r -- $REPLY); rc=$?
check "2. the same in \$(…) with print: 0 (got $rc), the same value" '(( rc == 0 )) && [[ $sub == $id ]]'
out=$(vmq_proc_id $p; vmq_procs_alive $id)
check "2. neither function prints" '[[ -z $out ]]'
kill $p; wait $p 2>/dev/null
vmq_procs_alive "$id $id2"; rc=$?
check "2. vmq_procs_alive after one of two ended: 0 (got $rc), only the live one" '(( rc == 0 )) && [[ $REPLY == $id2 ]]'
vmq_procs_alive $id $id2; rc=$?
check "2. the same with one value per argument (got $rc)" '(( rc == 0 )) && [[ $REPLY == $id2 ]]'
vmq_procs_alive "$id"; rc=$?
check "2. vmq_procs_alive of the ended one: 1 (got $rc), REPLY empty" '(( rc == 1 )) && [[ -z $REPLY ]]'
sub=$(vmq_procs_alive "$id" && print -r -- $REPLY); rc=$?
check "2. the same in \$(…): 1 (got $rc), empty" '(( rc == 1 )) && [[ -z $sub ]]'
vmq_proc_id $p; rc=$?
check "2. vmq_proc_id of the ended one: 1 (got $rc), REPLY empty" '(( rc == 1 )) && [[ -z $REPLY ]]'
vmq_procs_alive "$p2@another-start"; rc=$?
check "2. a live PID with another start: 1 (got $rc)" '(( rc == 1 )) && [[ -z $REPLY ]]'
vmq_procs_alive ""; rc=$?
check "2. no value: 1 (got $rc)" '(( rc == 1 )) && [[ -z $REPLY ]]'
$V acquire -w 5 T1 >/dev/null
vmq_chain_mark $p2 T1; vmq_require T1
kill $p2; wait $p2 2>/dev/null
vmq_procs_alive "$id2"; rc=$?
check "2. a process the library read with the queue and that then ended: 1 (got $rc)" '(( rc == 1 )) && [[ -z $REPLY ]]'

# 3
sleep 60 & p=$!
vmq_proc_id $p; id=$REPLY
if [[ $OSTYPE == (cygwin|msys)* ]]; then
  print "skipped: 3. Git Bash reads /proc and runs no ps"
else
  mkdir -p $D/badps; print -l '#!/bin/sh' 'exit 2' > $D/badps/ps; chmod +x $D/badps/ps
  path=($D/badps $path); rehash
  vmq_proc_id $p 2>$D/err; rc=$?
  check "3. vmq_proc_id with ps failing: 2 (got $rc), REPLY empty, the reason on stderr" '(( rc == 2 )) && [[ -z $REPLY ]] && grep -q "ps could not list" $D/err'
  vmq_procs_alive "$id" 2>/dev/null; rc=$?
  check "3. vmq_procs_alive with ps failing: 2 (got $rc), REPLY empty" '(( rc == 2 )) && [[ -z $REPLY ]]'
  sub=$(vmq_procs_alive "$id" 2>/dev/null && print -r -- $REPLY); rc=$?
  check "3. the same in \$(…): 2 (got $rc)" '(( rc == 2 )) && [[ -z $sub ]]'
  zsh -c 'set -e; source "$1/lib/vmq.zsh"; vmq_proc_id $2; print on' zsh $R $p >$D/out 2>$D/err; rc=$?
  check "3. a script under set -e that takes no exit code ends (got $rc) with the reason on stderr" '(( rc )) && [[ ! -s $D/out ]] && grep -q "ps could not list" $D/err'
  path=(${path:#$D/badps}); rehash
fi

# 4
Q_start=($p kept)
vmq_proc_id $p; now=$REPLY; vmq_procs_alive "$id"
check "4. both read the processes themselves and Q_start keeps what it held" '[[ $now == $id && $REPLY == $id && ${#Q_start} == 1 && ${Q_start[$p]} == kept ]]'
Q_start=()

# 5. The turn of check 2 names an ended chain, so it is released first
$V release >/dev/null; $V acquire -w 5 T1 >/dev/null
out=$(vmq_chain_of T1); rc=$?
check "5. vmq_chain_of without a chain: 0 (got $rc), empty" '(( rc == 0 )) && [[ -z $out ]]'
vmq_chain_mark $p T1; rc=$?
out=$(vmq_chain_of T1)
check "5. vmq_chain_mark: 0 (got $rc), and vmq_chain_of prints the value of vmq_proc_id" '(( rc == 0 )) && [[ $out == $id ]]'
out=$(vmq_chain_of T2 2>$D/err); rc=$?
check "5. vmq_chain_of of a target not held: 1 (got $rc), nothing printed" '(( rc == 1 )) && [[ -z $out && ! -s $D/err ]]'
# vmq_require reads the queue again, whose turn now names $p
vmq_require T1
kill $p; wait $p 2>/dev/null
vmq_chain_mark $p T1 2>$D/err; rc=$?
check "5. vmq_chain_mark of a process the library read and that then ended: 1 (got $rc) with the reason" '(( rc == 1 )) && grep -q "no chain process $p" $D/err'
$V release >/dev/null

# 6
out=$(vmq_owner); rc=$?
check "6. vmq_owner prints the owner: 0 (got $rc)" '(( rc == 0 )) && [[ $out == A ]]'
out=$(unset CLAUDE_CODE_SESSION_ID DOGHOODIE_TERMINAL; VM_QUEUE_OWNER= vmq_owner 2>$D/err); rc=$?
check "6. vmq_owner without an owner: 1 (got $rc) with the reason" '(( rc == 1 )) && [[ -z $out && -s $D/err ]]'
vmq_log 'restored T1 \u0041'; rc=$?
check "6. vmq_log writes the text as given: 0 (got $rc)" '(( rc == 0 )) && [[ $(tail -1 $VM_QUEUE_DIR/log) == *" restored T1 \\u0041" ]]'
before=$(cksum < $VM_QUEUE_DIR/log)
vmq_log $'x\n2026-01-01 00:00:00 released A T1' 2>$D/err; rc=$?
check "6. vmq_log with a line break: 1 (got $rc), the reason on stderr, the log unchanged" '(( rc == 1 )) && [[ -s $D/err && $(cksum < $VM_QUEUE_DIR/log) == $before ]]'
out=$(vmq_with_role proj); check "6. vmq_with_role prints one target per line" '[[ $out == $'"'T1\nT2'"' ]]'
out=$(vmq_with_role none); rc=$?
check "6. vmq_with_role of no target: 0 (got $rc), nothing printed" '(( rc == 0 )) && [[ -z $out ]]'
check "6. VMQ_HOST and VMQ_ROLES, read with vmq_has" '[[ ${VMQ_HOST[T2]} == 127.0.0.2 ]] && vmq_has "${VMQ_ROLES[T2]}" client && ! vmq_has "${VMQ_ROLES[T2]}" server'
vmq_ssh_opts 127.0.0.1; rc=$?
check "6. vmq_ssh_opts without hosts.tsv: 0 (got $rc), reply is VMQ_SSH_BASE" '(( rc == 0 && ${#reply} )) && [[ "$reply" == "$VMQ_SSH_BASE" ]]'
vmq_port_open() { return 1 }
print "127.0.0.1	192.0.2.1" > $VMQ_HOSTS_FILE
vmq_ssh_opts 127.0.0.1; rc=$?
check "6. vmq_ssh_opts when no address answers: 1 (got $rc), reply is still VMQ_SSH_BASE" '(( rc == 1 )) && [[ "$reply" == "$VMQ_SSH_BASE" ]]'
# The first attempt ends as ssh does in the banner exchange, the second prints and exits 7
prep() { reply=(sh -c 'echo x >> "$1"; if [ $(wc -l < "$1") -eq 1 ]; then echo "Connection timed out during banner exchange" > "$VMQ_SSH_ERR"; exit 255; fi; echo "$2"; exit 7' sh $D/tries "$1") }
out=$(vmq_ssh_retry "ssh T1" prep "a b" 2>/dev/null); rc=$?
check "6. vmq_ssh_retry tries again after a banner exchange end and gives the command's stdout and exit code 7 (got $rc)" '(( rc == 7 )) && [[ $out == "a b" && $(wc -l < $D/tries) -eq 2 ]]'
check "6. VMQ_SSH_ERR is not left set" '(( ! ${+VMQ_SSH_ERR} ))'
check "6. peek_allowed: 0 for a read, 1 for a command not listed" 'peek_allowed "cat /etc/hosts" && ! peek_allowed "rm x" 2>/dev/null'

# 7
cat > $D/e.zsh <<'SCRIPT'
set -eu
source $1/lib/vmq.zsh
sleep 60 & a=$!
sleep 60 & b=$!
vmq_proc_id $a; ia=$REPLY
vmq_proc_id $b; ib=$REPLY
kill $a; wait $a 2>/dev/null || true
vmq_procs_alive $ia $ib
[[ $REPLY == $ib ]] && print "live b"
vmq_proc_id $a && rc=0 || rc=$?
print -r -- "rc $rc"
kill $b
SCRIPT
out=$(zsh $D/e.zsh $R 2>&1)
check "7. a script under set -eu runs to its end (${out//$'\n'/, })" '[[ $out == $'"'live b\nrc 1'"' ]]'

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
