#!/bin/zsh
# Same-owner test: tests/same-owner.zsh <vmq path> <test folder>. The queue and the target list are made in the test folder,
# with two fake targets A and B. An owner has one request, and it belongs to one command at a time (its maker line). X holds A
# where F must wait (seq 6711 and 6713, 2026-12-15).
#   1 while F's `run A` waits, F's `run B` exits 1 and F's request stays A (B is not taken)
#   2 once X releases, that run gets A, not B
#   3 after the waiting acquire ended (75), the same owner's acquire with other groups still changes the request
#   4 a run that registers again for a request whose maker ended becomes its maker, so a later change is refused too
#   5 while F's `run A` waits and while it runs, F's second `run A` exits 1; A is held until the first run ends, then free
#   6 an acquire and a run that the run's command starts use its turn; the turn is released when that run ends
#   7 a run after F's `acquire A` uses that turn and does not release it
#   8 a run that changed the request an ended acquire left releases it when it ends
#   9 a run that took over the turn an ended acquire left (taken after it ended) releases it when it ends
set -u
zmodload zsh/datetime
V=${1:A}; D=${2:?test folder}
rm -rf $D; mkdir -p $D
print -l "A	127.0.0.1	x" "B	127.0.0.1	x" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
# The need of F's request, or nothing
need_f() { $V status --json 2>/dev/null | jq -r '[.requests[] | select(.owner == "F") | .need | join(" ")] | first // empty' }
# Whether F holds A: held_f_a && …
held_f_a() { $V status A 2>/dev/null | grep -q '^A .*held by F' }
# A run of owner F in its own process group, so the test can end it with its command: start <out file> <groups and command…>
start() { perl -e 'setpgrp(0,0); exec @ARGV' env VM_QUEUE_OWNER=F VM_QUEUE_DIR=$VM_QUEUE_DIR $V run "${@:2}" >$1 2>&1 & print $! }
# vmq as an owner, ended by SIGALRM (exit 142) after 15 s, so a command that waits on old code does not stop the test:
# vmq_by <owner> <vmq arguments…>
vmq_by() { perl -e 'alarm shift; exec @ARGV' 15 env VM_QUEUE_OWNER=$1 $V "${@:2}" }
waitfor() { local i; for i in {1..20}; do eval "$1" && return 0; sleep 0.5; done; return 1 }
# The maker line of F's turn on A is this process: maker_is <PID>
maker_is() { grep -qs "^maker=$1@" $VM_QUEUE_DIR/A/<->-F(N) /dev/null }

export VM_QUEUE_DIR=$D/q1
vmq_by X acquire A >/dev/null
p=$(start $D/first.out A -- zsh -c 'print -r -- "$VM_QUEUE_GRANTED" > '$D'/first.granted')
waitfor 'maker_is $p'
vmq_by F run B -- true >/dev/null 2>$D/second.err; rc=$?
check "1. the second command exits 1 and names the waiting command" '(( rc == 1 )) && grep -q "another command of this owner (process $p) waits for A" $D/second.err'
check "1. F's request is still A" '[[ $(need_f) == A ]]'
vmq_by X release >/dev/null
waitfor '[[ -s $D/first.granted ]]'
check "2. after X releases, the first run gets A" '[[ $(<$D/first.granted) == A ]]'
kill -KILL -- -$p 2>/dev/null

export VM_QUEUE_DIR=$D/q2
vmq_by X acquire A >/dev/null
vmq_by F acquire -w 2 A >/dev/null 2>&1; rc1=$?
vmq_by F acquire -w 2 B >/dev/null 2>&1; rc2=$?
check "3. acquire A waits out (75), then acquire B changes the request and takes B" '(( rc1 == 75 && rc2 == 0 )) && grep -q "changed F B" $VM_QUEUE_DIR/log'
vmq_by F release >/dev/null; vmq_by X release >/dev/null

export VM_QUEUE_DIR=$D/q3
vmq_by X acquire A >/dev/null
vmq_by F acquire -w 2 A >/dev/null 2>&1
p=$(start $D/third.out A -- true)
waitfor 'maker_is $p'
vmq_by F run B -- true >/dev/null 2>$D/fourth.err; rc=$?
check "4. a run that registered again for A is its maker, so run B exits 1" '(( rc == 1 )) && grep -q "another command of this owner" $D/fourth.err && [[ $(need_f) == A ]]'
kill -KILL -- -$p 2>/dev/null
vmq_by F release >/dev/null; vmq_by X release >/dev/null

export VM_QUEUE_DIR=$D/q4
vmq_by X acquire A >/dev/null
p=$(start $D/long.out A -- sh -c 'touch '$D'/long.started; sleep 4')
waitfor 'maker_is $p'
vmq_by F run A -- true >/dev/null 2>$D/same1.err; rc1=$?
vmq_by X release >/dev/null
waitfor '[[ -e $D/long.started ]]'
vmq_by F run A -- true >/dev/null 2>$D/same2.err; rc2=$?
check "5. a second run A exits 1 while the first waits and while it runs" '(( rc1 == 1 && rc2 == 1 )) && grep -q "waits for A" $D/same1.err && grep -q "holds A" $D/same2.err'
check "5. A is held by F while the first run's command runs" 'held_f_a'
waitfor '! held_f_a'
check "5. A is free after the first run ends" '! held_f_a && [[ -z $(need_f) ]]'
kill -KILL -- -$p 2>/dev/null

export VM_QUEUE_DIR=$D/q5
vmq_by F run A -- zsh -c '"$1" acquire A >/dev/null && "$1" run A -- true && "$1" status A | grep -q "held by F"; print $? > "$2"' _ $V $D/nested.rc >/dev/null 2>$D/nested.err; rc=$?
check "6. an acquire and a run started by the run's command use its turn, which stays held until that run ends" '(( rc == 0 )) && [[ $(<$D/nested.rc) == 0 ]]'
check "6. the turn is released when that run ends" '! held_f_a && [[ -z $(need_f) ]]'

export VM_QUEUE_DIR=$D/q6
vmq_by F acquire A >/dev/null; rc1=$?
vmq_by F run A -- true >/dev/null 2>&1; rc2=$?
check "7. a run after acquire A uses that turn and leaves it held" '(( rc1 == 0 && rc2 == 0 )) && held_f_a'
vmq_by F release >/dev/null

export VM_QUEUE_DIR=$D/q7
vmq_by X acquire A >/dev/null
vmq_by F acquire -w 2 A >/dev/null 2>&1; rc1=$?
vmq_by F run B -- true >/dev/null 2>&1; rc2=$?
check "8. after acquire A waits out, run B changes the request, takes B and releases it" '(( rc1 == 75 && rc2 == 0 )) && [[ -z $(need_f) ]] && grep -q "released F B" $VM_QUEUE_DIR/log'
vmq_by X release >/dev/null

export VM_QUEUE_DIR=$D/q8
vmq_by X acquire A >/dev/null
vmq_by F acquire -w 2 A >/dev/null 2>&1; rc1=$?
vmq_by X release >/dev/null
vmq_by F run A -- true >/dev/null 2>&1; rc2=$?
check "9. after acquire A waits out and X releases, run A takes A and releases it" '(( rc1 == 75 && rc2 == 0 )) && ! held_f_a && [[ -z $(need_f) ]]'

print "right $ok, wrong $bad"
(( bad == 0 ))
