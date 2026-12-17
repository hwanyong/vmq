#!/bin/zsh
# Concurrency test: tests/stress.zsh <vmq path> <test folder> <output file>. Ten owners `vmq run` at once, and the most turns held
# at once on each target is printed (it must be 1). The queue and the target list are made in the test folder, so the real ones
# are not used. Targets: S1, C1 on hostA and S2, C2 on hostB.
# The most servers (S1, S2) held at once must be 2: otherwise the runs took their turns one after another and the first check
# saw no two owners at once. With zsystem flock retrying once a second (vmq 0.5.0) the runs registered one a second and S2
# was never used. zsh before 5.9 keeps that retry, so when the lib sets no retry interval (VMQ_LOCK_RETRY in lib/vmq.zsh, read
# from the lib of the vmq under test) this check is skipped.
zmodload zsh/datetime
V=${1:A}; T=$2; out=$3; rm -rf $T $out; mkdir -p $T; touch $out
export VM_QUEUE_DIR=$T/q VMQ_REGISTRY=$T/resources.tsv
print -l "S1	hostA	server" "C1	hostA	client" "S2	hostB	server" "C2	hostB	client" > $VMQ_REGISTRY
for i in {1..10}; do
  if (( i % 3 == 0 )); then spec=(@server @client); else spec=(@server); fi
  VM_QUEUE_OWNER=S$i $V run $spec -- zsh -c 'zmodload zsh/datetime; for v in ${=VM_QUEUE_GRANTED}; do print "$v B $EPOCHREALTIME $0" >> '$out'; done; sleep 0.4; for v in ${=VM_QUEUE_GRANTED}; do print "$v E $EPOCHREALTIME $0" >> '$out'; done' S$i 2>/dev/null &
done
wait
worst=0
for v in $($V list | cut -f1); do
  m=$(grep "^$v " $out | sort -k3 -n | awk 'BEGIN{d=0;m=0} $2=="B"{d++; if(d>m)m=d} $2=="E"{d--} END{print m}')
  print "$v: $(grep -c "^$v B" $out) intervals, at most $m at once"
  (( m > worst )) && worst=$m
done
ok=1
(( worst == 1 )) || ok=0
both=$(grep -E '^S[12] ' $out | sort -k3 -n | awk 'BEGIN{d=0;m=0} $2=="B"{d++; if(d>m)m=d} $2=="E"{d--} END{print m}')
retry=$(zsh -c "source ${(q)V:h:h}/lib/vmq.zsh 2>/dev/null; print -r -- \${VMQ_LOCK_RETRY[*]}")
if [[ -n $retry ]]; then
  print "servers held at once: at most $both (must be 2)"
  (( both == 2 )) || ok=0
else
  print "skipped: servers held at once (zsh $ZSH_VERSION: the lib sets no retry interval, so the lock is tried once a second): at most $both"
fi
(( ok ))
