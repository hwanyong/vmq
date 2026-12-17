#!/bin/zsh
# Read test: tests/reads.zsh <vmq path> <test folder>. The queue and the target list are made in the test folder, with three
# fake targets S1, S2 and S3. Sees how vmq reads the queue (vmq_load and vmq_ps in lib/vmq.zsh):
#   1 bin/vmq and lib/vmq.zsh call no function of lib/vmq.zsh inside $(…) (each such call starts a process)
#   2 the processes vmq mine and vmq status start with three turns: ps 1 (none on Git Bash), touch at most 1, nothing else
#     (vmq 0.4.6 started 32 for vmq mine and 50 for vmq status: sed and head for every line read, ps per process)
#   3 a turn file that cannot be read: status exits 1 and removes nothing, and acquire waits without writing a request and
#     writes the reason once (skipped where an unreadable file can still be read, such as for root)
#   4 a ps that fails (exit code 2, no output): the live process of a turn is not taken as ended, so the turn is not removed, and acquire
#     waits without writing a request and writes the reason once (skipped on Git Bash, which reads /proc and runs no ps)
#   5 the queue format: a queue without .format gets 1, and a queue in format 2 is refused without a change
#   6 a turn without a vmq line (as vmq before 0.5.0 writes it) is marked in status and status --json, and the next rewrite by
#     this vmq adds the line and keeps the lines it does not know
set -u
zmodload zsh/datetime
V=${1:?vmq path}; V=${V:A}; D=${2:?test folder}
R=${V:h:h}
rm -rf $D; mkdir -p $D
print -l "S1	127.0.0.1	build" "S2	127.0.0.1	build" "S3	127.0.0.1	build" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv
unset VM_QUEUE_LEASE VM_QUEUE_HOLD_MAX VM_QUEUE_TICKET
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
# Sets the modification time of files that many seconds back: age <seconds> <file>…
age() { local s=$1; shift; touch -t $(strftime '%Y%m%d%H%M.%S' $(( EPOCHSECONDS - s ))) -- "$@" }
# Whether a glob gives a file: nfiles '<glob>' → 0 when it does (globs do not expand inside [[ ]])
nfiles() { local -a a; a=( ${~1}(N) ); return $(( ${#a} == 0 ? 1 : 0 )) }
# Waits up to 30 s for a condition: waitfor '<condition>'
waitfor() { local i; for i in {1..60}; do eval "$1" && return 0; sleep 0.5; done; return 1 }
git_bash=0; [[ $OSTYPE == (cygwin|msys)* ]] && git_bash=1

# 1
calls=$(grep -c '\$(vmq_' $R/bin/vmq $R/lib/vmq.zsh | awk -F: '{ n += $2 } END { print n }')
check "1. no \$(vmq_…) in bin/vmq and lib/vmq.zsh (found $calls)" '(( calls == 0 ))'

# 2. Each command on PATH that vmq could start is a script that writes its name to a log and runs the real one
export VM_QUEUE_DIR=$D/q2
mkdir -p $D/countbin
for c in ps touch mkdir rm mv sed head tail cat awk grep cut tr sort date jq git; do
  real=$(command -v $c) || continue
  print -l '#!/bin/sh' "echo $c >> $D/count.log" "exec $real \"\$@\"" > $D/countbin/$c
  chmod +x $D/countbin/$c
done
VM_QUEUE_OWNER=A $V acquire -w 5 S1 >/dev/null
VM_QUEUE_OWNER=B $V acquire -w 5 S2 >/dev/null
VM_QUEUE_OWNER=C $V acquire -w 1 S1 >/dev/null 2>&1
# Started processes, by name: counted <vmq arguments…> → REPLY ("ps 1 touch 1"), total in n
counted() {
  rm -f $D/count.log
  VM_QUEUE_OWNER=A PATH=$D/countbin:$PATH $V "$@" >/dev/null 2>&1
  local -A by; local c
  [[ -r $D/count.log ]] && for c in ${(f)"$(<$D/count.log)"}; do (( by[$c]++ )); done
  n=0; REPLY=
  for c in ${(ok)by}; do REPLY+="${REPLY:+ }$c ${by[$c]}"; (( n += by[$c] )); done
  ps_n=${by[ps]:-0} touch_n=${by[touch]:-0}
}
want_ps=$(( ! git_bash ))
counted mine
check "2. vmq mine with three turns started ${REPLY:-nothing}: ps $want_ps, touch at most 1, nothing else" '(( ps_n == want_ps && touch_n <= 1 && n == ps_n + touch_n ))'
counted status
check "2. vmq status with three turns started ${REPLY:-nothing}: ps $want_ps, touch at most 1, nothing else" '(( ps_n == want_ps && touch_n <= 1 && n == ps_n + touch_n ))'

# 3
export VM_QUEUE_DIR=$D/q3
VM_QUEUE_OWNER=H $V acquire -w 5 S3 >/dev/null
h=($VM_QUEUE_DIR/S3/*-H(N))
age 600 $h; chmod 000 $h
if [[ -r $h ]]; then
  print "skipped: 3. an unreadable turn file can still be read here"
else
  VM_QUEUE_LEASE=60 $V status >/dev/null 2>$D/err3; rc=$?
  check "3. status with H's turn file unreadable exits 1 (got $rc) and says why" '(( rc == 1 )) && grep -q "could not read" $D/err3'
  check "3. H's turn is not removed (its last activity is 600 s back and the lease 60 s)" '[[ -e $h ]] && ! grep -q "expired S3 H" $VM_QUEUE_DIR/log'
  VM_QUEUE_OWNER=F VM_QUEUE_LEASE=60 $V acquire -w 5 S1 >/dev/null 2>$D/err3; rc=$?
  told=$(grep -c "could not read" $D/err3)
  check "3. F's acquire waits (exit code 75, got $rc), writes the reason once (got $told) and makes no request" '(( rc == 75 && told == 1 )) && ! nfiles "$VM_QUEUE_DIR/*/*-F" && ! grep -q "registered F" $VM_QUEUE_DIR/log'
fi
chmod 644 $h
check "3. once readable, status shows H's turn" '$V status 2>/dev/null | grep -q "held by H"'

# 4. H's turn holds a live process (vmq run). ps exits 2 for the vmq commands below
export VM_QUEUE_DIR=$D/q4
if (( git_bash )); then
  print "skipped: 4. Git Bash reads /proc and runs no ps"
else
  mkdir -p $D/badps
  # No output: any output that is not a <PID> <start> line is a failure by itself, so this one sees the exit code rule
  print -l '#!/bin/sh' 'exit 2' > $D/badps/ps; chmod +x $D/badps/ps
  # In its own process group, so the TERM at the end also ends sleep (vmq run releases only after its command ends, and a
  # release left running would remove H's turn from the next run of this test, which uses the same folder)
  hp=$(perl -e 'setpgrp(0,0); exec @ARGV' env VM_QUEUE_OWNER=H VM_QUEUE_DIR=$VM_QUEUE_DIR $V run S1 -- sleep 60 >/dev/null 2>&1 & print $!)
  waitfor '$V status 2>/dev/null | grep -q "held by H"'
  age 600 $VM_QUEUE_DIR/S1/*-H(N)
  VM_QUEUE_LEASE=60 PATH=$D/badps:$PATH $V status >/dev/null 2>$D/err4; rc=$?
  check "4. status with ps failing exits 1 (got $rc) and says why" '(( rc == 1 )) && grep -q "ps could not list" $D/err4'
  check "4. H's turn is not removed (its process lives; last activity 600 s back, lease 60 s)" 'nfiles "$VM_QUEUE_DIR/S1/*-H" && ! grep -q "expired S1 H" $VM_QUEUE_DIR/log'
  VM_QUEUE_OWNER=F VM_QUEUE_LEASE=60 PATH=$D/badps:$PATH $V acquire -w 5 S1 >/dev/null 2>$D/err4; rc=$?
  told=$(grep -c "ps could not list" $D/err4)
  check "4. F's acquire waits (exit code 75, got $rc), writes the reason once (got $told) and makes no request" '(( rc == 75 && told == 1 )) && ! nfiles "$VM_QUEUE_DIR/*/*-F" && ! grep -q "expired S1 H" $VM_QUEUE_DIR/log'
  check "4. with ps working again H still holds S1" '$V status 2>/dev/null | grep -q "held by H"'
  kill -TERM -- -$hp 2>/dev/null; waitfor '! kill -0 $hp 2>/dev/null'
fi

# 5
export VM_QUEUE_DIR=$D/q5
$V status >/dev/null 2>&1
check "5. a new queue gets .format 1" '[[ $(<$VM_QUEUE_DIR/.format) == 1 ]]'
print 2 > $VM_QUEUE_DIR/.format
VM_QUEUE_OWNER=F $V acquire -w 3 S1 >/dev/null 2>$D/err5; rc=$?
check "5. acquire on a queue in format 2 exits 1 (got $rc), names the restart and makes no request" '(( rc == 1 )) && grep -q "format 2" $D/err5 && grep -q "Restart" $D/err5 && ! nfiles "$VM_QUEUE_DIR/*/*-F"'
VM_QUEUE_OWNER=F zsh -c "source ${(q)R}/lib/vmq.zsh; vmq_require S1" 2>/dev/null; rc=$?
check "5. vmq_require on a queue in format 2 returns 1 (got $rc)" '(( rc == 1 ))'
check "5. .format is left as 2" '[[ $(<$VM_QUEUE_DIR/.format) == 2 ]]'

# 6. A turn file in the lines vmq before 0.5.0 writes, and a line no vmq writes yet
export VM_QUEUE_DIR=$D/q6
mkdir -p $VM_QUEUE_DIR/S1
f=$VM_QUEUE_DIR/S1/0000000001-OLD
print -l owner=OLD session=sess-old label=old created=$EPOCHSECONDS need=S1 held=S1 future=1 > $f
print 1 > $VM_QUEUE_DIR/.seq
check "6. status marks the turn OLD wrote with its session" '$V status 2>/dev/null | grep -q "held by OLD (old).*last written by a vmq before 0.5.0 (session sess-old)"'
j=$($V status --json 2>/dev/null)
check "6. status --json has format 1 and vmq null for that turn" '[[ $(jq -r ".format" <<< $j) == 1 && $(jq -r ".requests[] | select(.owner == \"OLD\") | .vmq" <<< $j) == null ]]'
version=$(jq -r .version $R/.claude-plugin/plugin.json)
VM_QUEUE_OWNER=OLD zsh -c "source ${(q)R}/lib/vmq.zsh; vmq_require S1" 2>/dev/null
j=$($V status --json 2>/dev/null)
check "6. after vmq_require rewrote it, vmq is $version and status has no mark" '[[ $(jq -r ".requests[] | select(.owner == \"OLD\") | .vmq" <<< $j) == $version ]] && ! $V status 2>/dev/null | grep -q "before 0.5.0"'
check "6. the rewrite kept the line it does not know (future=1)" 'grep -qx "future=1" $f'

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
