#!/bin/zsh
# Same-owner request test: tests/same-owner.zsh <vmq path> <test folder>. The queue and the target list are made in the test
# folder, with two fake targets A and B. X holds A, so owner F's request for A waits. An owner has one request, so a second
# command of F that asks for other targets would change it (seq 6711 and 6713, 2026-12-15).
#   1 while F's `run A` waits, F's `run B` exits 1 and F's request stays A (B is not taken)
#   2 once X releases, that run gets A, not B
#   3 after the waiting acquire ended (75), the same owner's acquire with other groups still changes the request
#   4 a run that registers again for a request whose waiter ended becomes its waiter, so a later change is refused too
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
# A run of owner F in its own process group, so the test can end it with its command: start <out file> <groups and command…>
start() { perl -e 'setpgrp(0,0); exec @ARGV' env VM_QUEUE_OWNER=F VM_QUEUE_DIR=$VM_QUEUE_DIR $V run "${@:2}" >$1 2>&1 & print $! }
waitfor() { local i; for i in {1..20}; do eval "$1" && return 0; sleep 0.5; done; return 1 }

export VM_QUEUE_DIR=$D/q1
VM_QUEUE_OWNER=X $V acquire A >/dev/null
p=$(start $D/first.out A -- zsh -c 'print -r -- "$VM_QUEUE_GRANTED" > '$D'/first.granted')
waitfor '[[ $(need_f) == A ]]'
VM_QUEUE_OWNER=F $V run B -- true >/dev/null 2>$D/second.err; rc=$?
check "1. the second command exits 1 and names the waiting command" '(( rc == 1 )) && grep -q "another command of this owner" $D/second.err'
check "1. F's request is still A" '[[ $(need_f) == A ]]'
VM_QUEUE_OWNER=X $V release >/dev/null
waitfor '[[ -s $D/first.granted ]]'
check "2. after X releases, the first run gets A" '[[ $(<$D/first.granted) == A ]]'
kill -KILL -- -$p 2>/dev/null

export VM_QUEUE_DIR=$D/q2
VM_QUEUE_OWNER=X $V acquire A >/dev/null
VM_QUEUE_OWNER=F $V acquire -w 2 A >/dev/null 2>&1; rc1=$?
VM_QUEUE_OWNER=F $V acquire -w 2 B >/dev/null 2>&1; rc2=$?
check "3. acquire A waits out (75), then acquire B changes the request and takes B" '(( rc1 == 75 && rc2 == 0 )) && grep -q "changed F B" $VM_QUEUE_DIR/log'
VM_QUEUE_OWNER=F $V release >/dev/null; VM_QUEUE_OWNER=X $V release >/dev/null

export VM_QUEUE_DIR=$D/q3
VM_QUEUE_OWNER=X $V acquire A >/dev/null
VM_QUEUE_OWNER=F $V acquire -w 2 A >/dev/null 2>&1
p=$(start $D/third.out A -- true)
# /dev/null keeps grep off stdin while the turn file is not there yet
waitfor 'grep -qs "^waiter=$p@" $VM_QUEUE_DIR/A/<->-F(N) /dev/null'
VM_QUEUE_OWNER=F $V run B -- true >/dev/null 2>$D/fourth.err; rc=$?
check "4. a run that registered again for A is its waiter, so run B exits 1" '(( rc == 1 )) && grep -q "another command of this owner" $D/fourth.err && [[ $(need_f) == A ]]'
kill -KILL -- -$p 2>/dev/null
VM_QUEUE_OWNER=F $V release >/dev/null; VM_QUEUE_OWNER=X $V release >/dev/null

print "right $ok, wrong $bad"
(( bad == 0 ))
