#!/bin/zsh
# Waiting test: tests/wait.zsh <vmq path> <test folder>. The queue and the target list are made in the test folder.
#   1 the change number ($VM_QUEUE_DIR/.gen, lib/vmq.zsh vmq_gen_mark): acquire and release raise it, vmq mine (which only
#     refreshes the turn) does not
#   2 hand-over: B waits for S1 that A holds; from the end of A's vmq release to the end of B's vmq acquire is under 0.8 s
#     in each of 8 rounds, and B's acquire names S1 ("held: S1"). The release happens at 4 different times after B
#     registered. Before 0.5.2 B read the queue every 2 s, so each round took 0 to 2 s
#   3 a change no vmq writes: A's turn expires (VM_QUEUE_LEASE 4 s, no process in it) while B waits; B takes S1 no later than
#     VMQ_RECHECK + 1 s after the expiry. A turn expires when its idle whole seconds exceed the lease (lib/vmq.zsh vmq_purge),
#     so at the modification time's second + lease + 1
#   4 two waiters (B and C) that wait 4 s at once with no change use under 0.5 s of CPU each (user + system), and the change
#     number does not move: the check every 0.1 s is no busy loop, and a waiter's own rounds (which refresh its turn) do not
#     wake the other
set -u
zmodload zsh/datetime
V=${1:?vmq path}; V=${V:A}; D=${2:?test folder}
rm -rf $D; mkdir -p $D
print -l "S1	127.0.0.1	-" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv VM_QUEUE_DIR=$D/q
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
gen() { REPLY=0; [[ -r $VM_QUEUE_DIR/.gen ]] && REPLY=$(<$VM_QUEUE_DIR/.gen) }
nfiles() { local -a a; a=( ${~1}(N) ); (( ${#a} > 0 )) }
# Waits until a file matching the pattern exists, up to 10 s: waitfor <pattern>
waitfor() { local i; for i in {1..100}; do nfiles $1 && return 0; sleep 0.1; done; return 1 }

# 1
VM_QUEUE_OWNER=A $V acquire -w 5 S1 >/dev/null; gen; g1=$REPLY
VM_QUEUE_OWNER=A $V mine >/dev/null; gen; g2=$REPLY
VM_QUEUE_OWNER=A $V release >/dev/null; gen; g3=$REPLY
check "1. acquire raised the change number (got $g1), vmq mine kept it (got $g2), release raised it (got $g3)" '(( g1 > 0 && g2 == g1 && g3 > g2 ))'

# 2
local -a delays
over=0 named=1
for r in {1..8}; do
  VM_QUEUE_OWNER=A $V acquire -w 5 S1 >/dev/null
  rm -f $D/got
  zsh -c 'zmodload zsh/datetime; o=$(VM_QUEUE_OWNER=B $1 acquire -w 30 S1) && print -r -- "$EPOCHREALTIME $o" > $2' zsh $V $D/got &
  bp=$!
  waitfor "$VM_QUEUE_DIR/S1/*-B" || print "B did not register in round $r"
  sleep $(( 0.3 + (r % 4) * 0.45 ))
  VM_QUEUE_OWNER=A $V release >/dev/null
  rel=$EPOCHREALTIME
  wait $bp
  if [[ -r $D/got ]]; then got=$(<$D/got); d=$(( ${got%% *} - rel )); else got= d=99; fi
  [[ $got == *"held: S1 "* ]] || named=0
  delays+=( $(printf '%.2f' $d) )
  (( d < 0.8 )) || over=1
  VM_QUEUE_OWNER=B $V release >/dev/null
done
check "2. B took S1 under 0.8 s after A's release in 8 rounds (s: ${delays[*]})" '(( ! over ))'
check "2. B's acquire named S1 in all 8 rounds" '(( named ))'

# 3
export VM_QUEUE_LEASE=4
VM_QUEUE_OWNER=A $V acquire -w 5 S1 >/dev/null
af=( $VM_QUEUE_DIR/S1/*-A(N) )
zmodload -F zsh/stat b:zstat
zstat -A am +mtime -- $af[1]
rm -f $D/got
zsh -c 'zmodload zsh/datetime; VM_QUEUE_OWNER=B $1 acquire -w 20 S1 >/dev/null && print $EPOCHREALTIME > $2' zsh $V $D/got
if [[ -r $D/got ]]; then late=$(( $(<$D/got) - (am[1] + 4 + 1) )); else late=99; fi
recheck=$(zsh -c "source ${(q)V:h:h}/lib/vmq.zsh 2>/dev/null; print \$VMQ_RECHECK")
check "3. after A's turn expired with no vmq writing, B took S1 within VMQ_RECHECK ($recheck) + 1 s (got $(printf '%.1f' $late) s after the expiry)" '(( late <= recheck + 1 ))'
VM_QUEUE_OWNER=B $V release >/dev/null
unset VM_QUEUE_LEASE

# 4
VM_QUEUE_OWNER=A $V acquire -w 5 S1 >/dev/null
TIMEFMT='%U %S'
for o in B C; do
  { time ( VM_QUEUE_OWNER=$o $V acquire -w 4 S1 >/dev/null 2>&1 ) } 2>$D/cpu-$o &
done
# Registering B and C raises the number; it is compared from after both registered until before their deadline
waitfor "$VM_QUEUE_DIR/S1/*-B" && waitfor "$VM_QUEUE_DIR/S1/*-C" || print "B or C did not register"
sleep 0.3
gen; g4=$REPLY
sleep 2
gen; g5=$REPLY
wait
cpu_ok=1 cpus=
for o in B C; do
  c=$(tail -1 $D/cpu-$o); u=${${c%% *}%s} s=${${c##* }%s}
  cpus+="$o user $u s system $s s; "
  (( u + s < 0.5 )) || cpu_ok=0
done
check "4. two waiters that waited 4 s at once used under 0.5 s of CPU each (${cpus%; })" '(( cpu_ok ))'
check "4. the change number did not move while they waited (got $g4, then $g5)" '(( g5 == g4 ))'
VM_QUEUE_OWNER=A $V release >/dev/null

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
