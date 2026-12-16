#!/bin/zsh
# Signal test: tests/run-signal.zsh <vmq path> <test folder>. The queue and the target list are made in the test folder, with two
# fake targets S1 and S2 (role build). Sees what happens to the turn `vmq run` made when it ends by a signal.
#   1 TERM to the process group (as a tool stop does): released at once
#   2 TERM to vmq run alone (as pkill -f does): held while the command runs, released when it ends
#   3 KILL to the group: cannot be caught, the turn stays (it expires by LEASE)
#   4 TERM to the group while waiting: the waiting request is removed
#   5 TERM to the group while the waiting run holds the queue lock: the release does not wait for the lock the run holds
#   6 TERM to the group while the run reads another owner's turn under the lock: the run does not act on that read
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

# sed is slowed to 0.3 s a call for the run, so its waiting loop spends seconds inside the lock (vmq_sync reads fields with
# sed). VMQ_LOCK_WAIT is 60 s, so a release that waits for the lock this run holds keeps the run past the 30 s this test waits.
# Without that wait the run ends within seconds: 2.5 s on macOS, 10.3 s on a Git Bash CI runner (run 49913091933)
export VM_QUEUE_DIR=$D/q5
mkdir -p $D/slowbin
print -l '#!/bin/sh' "sleep 0.3; exec $(command -v sed) \"\$@\"" > $D/slowbin/sed; chmod +x $D/slowbin/sed
VM_QUEUE_OWNER=X $V acquire -w 5 S1 S2 >/dev/null
run_env=(PATH=$D/slowbin:$PATH VMQ_LOCK_WAIT=60)
# After the request shows as waiting, register is done and the traps are set, so the lock is that of the waiting loop
p=$(start true); waitfor '(( $(waiting) ))' && waitfor 'has_lock $p'; locked=$?
run_env=()
t=$EPOCHREALTIME; kill -TERM -$p; waitfor 'gone $p'; e=$(( EPOCHREALTIME - t ))
VM_QUEUE_OWNER=X $V release >/dev/null
check "5. TERM while the run holds the queue lock (lock seen: $(( locked ? 0 : 1 ))): it ends within 30 s ($(printf %.1f $e) s) and its request is removed" '(( locked == 0 )) && gone $p && (( e < 30 && $(held) == 0 && $(waiting) == 0 ))'
kill -KILL -- -$p 2>/dev/null

# The signal to the group also ends the sed reading a line, so that read is empty. sed is slowed to 5 s only for reading the
# procs line of H's turn, and while that read waits the turn's last activity is set 600 s back. Read right, H's live process
# keeps the turn (holdMax). Read empty, the turn is judged by VM_QUEUE_LEASE (60 s for the run) and removed (vmq 0.4.5 did this)
export VM_QUEUE_DIR=$D/q6
mkdir -p $D/procbin
cat > $D/procbin/sed <<EOF
#!/bin/sh
case "\$*" in *procs=*-H) touch $D/reading6; sleep 5;; esac
exec $(command -v sed) "\$@"
EOF
chmod +x $D/procbin/sed
VM_QUEUE_OWNER=X $V acquire -w 5 S1 >/dev/null
h=$(perl -e 'setpgrp(0,0); exec @ARGV' env VM_QUEUE_OWNER=H VM_QUEUE_DIR=$VM_QUEUE_DIR $V run S2 -- sleep 120 >/dev/null 2>&1 & print $!)
waitfor '$V status 2>/dev/null | grep -q "held by H"'
run_env=(PATH=$D/procbin:$PATH VM_QUEUE_LEASE=60)
p=$(start true); waitfor '(( $(waiting) ))'
run_env=()
# After the request shows as waiting, the next read of H's procs line is in the waiting loop, after the traps are set
rm -f $D/reading6; waitfor '[[ -e $D/reading6 ]]'; reading=$?
touch -t $(strftime '%Y%m%d%H%M.%S' $(( EPOCHSECONDS - 600 ))) -- $VM_QUEUE_DIR/S2/*-H(N)
kill -TERM -$p; waitfor 'gone $p'
check "6. TERM while the run reads H's turn under the lock (read seen: $(( reading ? 0 : 1 ))): H's turn is still held, not expired" '(( reading == 0 )) && gone $p && $V status 2>/dev/null | grep -q "held by H" && ! grep -q "expired S2 H" $VM_QUEUE_DIR/log'
kill -TERM -$h; waitfor 'gone $h'
VM_QUEUE_OWNER=X $V release >/dev/null
kill -KILL -- -$p -$h 2>/dev/null

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
