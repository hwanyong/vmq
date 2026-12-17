#!/bin/zsh
# Signal test: tests/run-signal.zsh <vmq path> <test folder>. The queue and the target list are made in the test folder, with two
# fake targets S1 and S2 (role build). Sees what happens to the turn `vmq run` made when it ends by a signal.
#   1 TERM to the process group (as a tool stop does): released at once
#   2 TERM to vmq run alone (as pkill -f does): held while the command runs, released when it ends
#   3 KILL to the group: cannot be caught, the turn stays (it expires by LEASE)
#   4 TERM to the group while waiting: the waiting request is removed
#   5 TERM to the group while the waiting run holds the queue lock: the release does not wait for the lock the run holds
#   6 TERM to the group while the run's ps reads the processes of another owner's turn under the lock: the ps the signal ended
#     is not taken as "that process ended", so the turn is not expired. Two rules keep it: the trap exits before the
#     interrupted section goes on (vmq_on_signal), and a ps that did not exit 0 or 1 is a failure (vmq_ps)
# The test waits for states (the command started, the run ended) and not for fixed times: on Git Bash starting a process takes
# seconds, and fixed waits failed there (CI runs 49639043904, 49639301675, 49685228195).
set -u
zmodload zsh/datetime
V=${1:?vmq path}; D=${2:?test folder}
rm -rf $D; mkdir -p $D
print -l "S1	127.0.0.1	build" "S2	127.0.0.1	build" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
held() { $V status 2>/dev/null | grep -c 'held by F' }
waiting() { $V status 2>/dev/null | grep -c 'waiting [0-9]*: F' }
# A run of owner F in its own process group, with the variables in run_env: start <command…>
run_env=()
start() { perl -e 'setpgrp(0,0); exec @ARGV' env VM_QUEUE_OWNER=F VM_QUEUE_DIR=$VM_QUEUE_DIR "${run_env[@]}" $V run @build -- "$@" >/dev/null 2>&1 & print $! }
# Waits up to 30 s for a condition: waitfor '<condition>'
waitfor() { local i; for i in {1..60}; do eval "$1" && return 0; sleep 0.5; done; return 1 }
# The process has ended: gone <PID>
gone() { ! kill -0 $1 2>/dev/null }
# The process has the queue lock file open, which it does only while it holds the lock or waits for it: has_lock <PID>
has_lock() { if [[ -d /proc/$1/fd ]]; then ls -l /proc/$1/fd 2>/dev/null | grep -q '/\.lock'; else lsof -p $1 2>/dev/null | grep -q '/\.lock$'; fi }

export VM_QUEUE_DIR=$D/q1
p=$(start sleep 60); waitfor '(( $(held) ))'; kill -TERM -$p
waitfor 'gone $p'
check "1. after TERM to the group, run ends and F has no turn" 'gone $p && (( $(held) == 0 ))'
kill -KILL -- -$p 2>/dev/null

export VM_QUEUE_DIR=$D/q2
p=$(start sh -c "touch $D/started2; sleep 6; touch $D/ended2"); waitfor '[[ -e $D/started2 ]]'; kill -TERM $p; sleep 1
check "2. 1 s after TERM to run alone, the command still runs and the turn is held" '[[ ! -e $D/ended2 ]] && (( $(held) == 1 ))'
waitfor 'gone $p'
check "2. run ended after its command ended and released the turn" 'gone $p && [[ -e $D/ended2 ]] && (( $(held) == 0 ))'
kill -KILL -- -$p 2>/dev/null

export VM_QUEUE_DIR=$D/q3
p=$(start sleep 60); waitfor '(( $(held) ))'; kill -KILL -$p; waitfor 'gone $p'
check "3. after KILL to the group the turn stays (it expires by LEASE)" '(( $(held) == 1 ))'

export VM_QUEUE_DIR=$D/q4
VM_QUEUE_OWNER=X $V acquire -w 5 S1 S2 >/dev/null
p=$(start true); waitfor '(( $(waiting) ))'
check "4. F waits while X holds" '(( $(waiting) >= 1 ))'
kill -TERM -$p; waitfor 'gone $p'
VM_QUEUE_OWNER=X $V release >/dev/null
check "4. F's request, ended by TERM while waiting, is removed (not assigned, not waiting)" 'gone $p && (( $(held) == 0 && $(waiting) == 0 )) && ! $V status 2>/dev/null | grep -q "assigned to F"'
kill -KILL -- -$p 2>/dev/null

# touch is slowed to 2 s a call for the run, so each round of its waiting loop spends 2 s inside the lock (vmq_sync writes the
# time of the run's waiting request with touch, vmq_touch). VMQ_LOCK_WAIT is 60 s, so a release that waits for the lock this
# run holds keeps the run past the 30 s this test waits. Without that wait the run ends within seconds: 2.5 s on macOS, 10.3 s
# on a Git Bash CI runner (run 49913091933, vmq 0.4.6 with sed slowed instead; 0.5.0 reads turn files without sed)
export VM_QUEUE_DIR=$D/q5
mkdir -p $D/slowbin
print -l '#!/bin/sh' "sleep 2; exec $(command -v touch) \"\$@\"" > $D/slowbin/touch; chmod +x $D/slowbin/touch
VM_QUEUE_OWNER=X $V acquire -w 5 S1 S2 >/dev/null
run_env=(PATH=$D/slowbin:$PATH VMQ_LOCK_WAIT=60)
# After the request shows as waiting, register is done and the traps are set, so the lock is that of the waiting loop
p=$(start true); waitfor '(( $(waiting) ))' && waitfor 'has_lock $p'; locked=$?
run_env=()
t=$EPOCHREALTIME; kill -TERM -$p; waitfor 'gone $p'; e=$(( EPOCHREALTIME - t ))
VM_QUEUE_OWNER=X $V release >/dev/null
check "5. TERM while the run holds the queue lock (lock seen: $(( locked ? 0 : 1 ))): it ends within 30 s ($(printf %.1f $e) s) and its request is removed" '(( locked == 0 )) && gone $p && (( e < 30 && $(held) == 0 && $(waiting) == 0 ))'
kill -KILL -- -$p 2>/dev/null

# The signal to the group also ends the ps that reads the processes of the turns, so that ps gives no line. For the run, ps
# is slowed to 5 s, and touch leaves H's turn files as they are (each round of the run's waiting loop would otherwise write
# their time, because H's live process keeps the turn, holdMax). H's last activity is set 600 s back, and the TERM comes
# during the ps of a round that read the turn files after that. Read right, H's live process keeps the turn. A ps ended by the
# signal taken as "no such process" judges the turn by VM_QUEUE_LEASE (60 s for the run) and removes it (vmq 0.4.5 did this
# with an empty sed read of the procs line). Git Bash reads /proc in the shell and runs no ps, so there this check sees the run
# end without removing the turn.
export VM_QUEUE_DIR=$D/q6
mkdir -p $D/procbin
cat > $D/procbin/ps <<EOF
#!/bin/sh
touch $D/reading6; sleep 5
exec $(command -v ps) "\$@"
EOF
cat > $D/procbin/touch <<EOF
#!/bin/sh
case "\$*" in *-H*) exit 0;; esac
exec $(command -v touch) "\$@"
EOF
chmod +x $D/procbin/ps $D/procbin/touch
VM_QUEUE_OWNER=X $V acquire -w 5 S1 >/dev/null
h=$(perl -e 'setpgrp(0,0); exec @ARGV' env VM_QUEUE_OWNER=H VM_QUEUE_DIR=$VM_QUEUE_DIR $V run S2 -- sleep 120 >/dev/null 2>&1 & print $!)
waitfor '$V status 2>/dev/null | grep -q "held by H"'
run_env=(PATH=$D/procbin:$PATH VM_QUEUE_LEASE=60)
p=$(start true); waitfor '(( $(waiting) ))'
run_env=()
# After the request shows as waiting, the next ps is in the waiting loop, after the traps are set. A round may have read the
# turn files before the time was set back, so the TERM waits for the ps of the round after the next one
touch -t $(strftime '%Y%m%d%H%M.%S' $(( EPOCHSECONDS - 600 ))) -- $VM_QUEUE_DIR/S2/*-H(N)
reading=0
if [[ $OSTYPE != (cygwin|msys)* ]]; then
  rm -f $D/reading6; waitfor '[[ -e $D/reading6 ]]' && { rm -f $D/reading6; waitfor '[[ -e $D/reading6 ]]' }; reading=$?
fi
kill -TERM -$p; waitfor 'gone $p'
check "6. TERM while the run's ps reads H's process under the lock (ps seen: $(( reading ? 0 : 1 ))): the run ends" '(( reading == 0 )) && gone $p'
check "6. H's turn is still held, not expired" '$V status 2>/dev/null | grep -q "held by H" && ! grep -q "expired S2 H" $VM_QUEUE_DIR/log'
kill -TERM -$h; waitfor 'gone $h'
VM_QUEUE_OWNER=X $V release >/dev/null
kill -KILL -- -$p -$h 2>/dev/null

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
