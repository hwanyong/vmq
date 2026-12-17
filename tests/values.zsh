#!/bin/zsh
# Values other sessions write: tests/values.zsh <vmq path> <test folder>. The queue and the target list are made in the test
# folder.
#   1 a label (-l or VM_QUEUE_LABEL) or CLAUDE_CODE_SESSION_ID with a control character is refused with exit 1 and nothing is
#     written; vmq_put (lib/vmq.zsh) refuses such a line too. Before 0.5.4 acquire -l $'x\nheld=T1' wrote held=T1 into a
#     waiting turn and that acquire said it held T1 while another owner held it
#   2 a label with backslashes is printed as written: vmq status has no NUL byte and one line per target and per waiting
#     turn, and --json gives the same label. Before 0.5.4 print turned \u into a NUL byte and \n into a line break. A label
#     with Hangul is accepted (in the test host's locale, [[:cntrl:]] does not match its UTF-8 bytes)
#   3 two turns that hold one target (a turn file as a vmq before 0.5.4 wrote it): vmq status, vmq mine and acquire exit
#     with the reason on stderr and change no file; vmq force-release removes both turns
#   4 a turn file with a line twice (need=) is refused with the reason on stderr, and the queue is read again once it is
#     removed
#   5 no print or echo in bin/vmq, bin/vmq-main, bin/vmq-ssh-e and lib/*.zsh expands a value without -r, and no printf has a
#     value in its format
set -u
V=${1:?vmq path}; V=${V:A}; D=${2:?test folder}
root=${V:h:h}
rm -rf $D; mkdir -p $D
print -l "T1	127.0.0.1	-" "T2	127.0.0.1	-" > $D/resources.tsv
export VMQ_REGISTRY=$D/resources.tsv VM_QUEUE_DIR=$D/q
unset VM_QUEUE_LABEL VM_QUEUE_TICKET
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }
# The turn files of an owner on a target: tfiles <target> <owner> → reply
tfiles() { reply=($VM_QUEUE_DIR/$1/<->-$2(N)) }
sums() { cksum $VM_QUEUE_DIR/*/<->-*(N) 2>/dev/null }

# 1
VM_QUEUE_OWNER=A $V acquire -w 5 T1 >/dev/null
VM_QUEUE_OWNER=B $V acquire -w 1 -l $'x\nheld=T1' T1 >$D/out 2>$D/err; rc=$?
check "1. -l with a line break exits 1 (rc $rc)" '(( rc == 1 ))'
check "1. the reason is on stderr" 'grep -q "a label takes no control character" $D/err'
check "1. it does not say held" '! grep -q "held:" $D/out'
tfiles T1 B
check "1. no turn file of B" '(( ${#reply} == 0 ))'
VM_QUEUE_LABEL=$'a\tb' VM_QUEUE_OWNER=B $V run T2 -- touch $D/ran >/dev/null 2>&1; rc=$?
check "1. VM_QUEUE_LABEL with a tab exits 1 and the command does not run (rc $rc)" '(( rc == 1 )) && [[ ! -e $D/ran ]]'
CLAUDE_CODE_SESSION_ID=$'s\nheld=T1' VM_QUEUE_OWNER=B $V acquire -w 1 T2 >/dev/null 2>$D/err; rc=$?
check "1. CLAUDE_CODE_SESSION_ID with a line break exits 1 (rc $rc)" '(( rc == 1 )) && grep -q "CLAUDE_CODE_SESSION_ID holds a control character" $D/err'
putrc=$(zsh -c 'source "$1/lib/vmq.zsh" && vmq_put "$2" owner=x "label=a${3}b"; print $?' zsh $root $D/put $'\n' 2>$D/err)
check "1. vmq_put refuses a line with a line break (rc $putrc) and writes no file" '[[ $putrc == 1 && ! -e $D/put ]] && grep -q "a line holds a control character" $D/err'
VM_QUEUE_OWNER=A $V release >/dev/null

# 2
VM_QUEUE_OWNER=A $V acquire -w 5 -l 'C:\uk-test \n x' T1 >/dev/null
VM_QUEUE_OWNER=B $V acquire -w 1 -l 'D:\b 동작 확인' T1 >/dev/null
$V status >$D/status
check "2. vmq status has no NUL byte" '(( $(tr -cd "\000" < $D/status | wc -c) == 0 ))'
check "2. one line per target and per waiting turn ($(wc -l < $D/status | tr -d " ") lines)" '(( $(wc -l < $D/status) == 3 ))'
check "2. the holder's label as written" 'grep -qF "held by A (C:\\uk-test \\n x)," $D/status'
check "2. the waiting turn's label with Hangul as written" 'grep -qF "waiting 1: B (D:\\b 동작 확인)," $D/status'
check "2. the free target's line" 'grep -q "^T2 (127.0.0.1): free$" $D/status'
check "2. --json gives the same label" '[[ $($V status --json | jq -r ".requests[] | select(.owner == \"A\") | .label") == "C:\\uk-test \\n x" ]]'

# 3
tfiles T1 B; bf=$reply[1]
print -r -- held=T1 >> $bf
before=$(sums)
$V status >$D/out 2>$D/err; rc=$?
check "3. vmq status exits 1 (rc $rc)" '(( rc == 1 ))'
check "3. the reason names both turns and the target" 'grep -q "the turns .*-A and .*-B both hold T1" $D/err'
VM_QUEUE_OWNER=B $V mine >$D/out 2>/dev/null; rc=$?
check "3. B's vmq mine exits 1 and names no target (rc $rc)" '(( rc == 1 )) && [[ ! -s $D/out ]]'
VM_QUEUE_OWNER=B $V acquire -w 1 T1 >$D/out 2>/dev/null; rc=$?
check "3. B's acquire does not say held (rc $rc)" '(( rc != 0 )) && ! grep -q "held:" $D/out'
check "3. no turn file changed" '[[ $(sums) == $before ]]'
$V force-release T1 >$D/out 2>&1; rc=$?
check "3. force-release removes both turns (rc $rc)" '(( rc == 0 )) && (( $(grep -c "^force-released: T1 of " $D/out) == 2 ))'
tfiles T1 '*'
check "3. no turn file is left on T1" '(( ${#reply} == 0 ))'
check "3. vmq status reads the queue again" '$V status 2>/dev/null | grep -q "^T1 (127.0.0.1): free$"'

# 4 (on a vmq whose force-release left a turn, A and B release first)
VM_QUEUE_OWNER=A $V release >/dev/null 2>&1; VM_QUEUE_OWNER=B $V release >/dev/null 2>&1
VM_QUEUE_OWNER=A $V acquire -w 5 -l y T2 >/dev/null
tfiles T2 A; af=${reply[1]:-$D/no-turn-file}
s=$(<$af 2>/dev/null); print -r -- "${s/label=y/label=y
need=T1}" >| $af
$V status >/dev/null 2>$D/err; rc=$?
check "4. a turn file with need= twice: vmq status exits 1 (rc $rc)" '(( rc == 1 ))'
check "4. the reason names the file and the line" 'grep -qF "$af has the line need= twice" $D/err'
rm -f -- $af
check "4. once it is removed the queue is read again" '$V status 2>/dev/null | grep -q "^T2 (127.0.0.1): free$"'

# 5. The shell's own lexer splits each file (comments dropped, a line break is a ; token), so a print inside a single-quoted
# awk program is a string, not a call. A $( … ) inside a token is split again.
unsafe() {
  local f t prev opts a i j
  local -a toks
  reply=()
  for f in "$@"; do
    toks=(${(Z+C+)"$(<$f)"})
    for (( i = 1; i <= $#toks; i++ )); do
      t=${toks[i]}
      [[ $t == *'$('* ]] && toks+=(';' ${(Z+C+)${t#*\$\(}})
      [[ $t == (print|echo|printf) ]] || continue
      prev=${toks[i-1]:-;}
      [[ $prev == (';'|';;'|'&'|'&&'|'||'|'|'|'|&'|'{'|'('|')'|'}'|then|do|else|elif|if|while|until|'!'|always|builtin|command) ]] || continue
      opts= a=
      for (( j = i + 1; j <= $#toks; j++ )); do
        [[ ${toks[j]} == -- ]] && { (( j++ )); break }
        [[ ${toks[j]} =~ '^-[a-zA-Z0-9]+$' ]] || break
        opts+=${toks[j]#-}
      done
      if [[ $t == printf ]]; then
        [[ $opts == *v* ]] && (( j++ ))
        a=${toks[j]:-}
      else
        [[ $opts == *r* ]] && continue
        for (( ; j <= $#toks; j++ )); do
          [[ ${toks[j]} == (';'|';;'|'&'|'&&'|'||'|'|'|'|&'|'}'|')'|'>'|'>|'|'>>'|'>&'|'<'|<->'>'*) ]] && break
          a+=" ${toks[j]}"
        done
      fi
      [[ ${a//\\\$/} == *'$'* ]] && reply+=("${f#$root/}: $t${opts:+ -$opts}${a[1,80]}")
    done
  done
}
unsafe $root/bin/vmq $root/bin/vmq-main $root/bin/vmq-ssh-e $root/lib/*.zsh
(( ${#reply} )) && print -rl -- "  "$^reply
check "5. no print without -r expands a value (${#reply} found)" '(( ${#reply} == 0 ))'

print "right $ok, wrong $bad"
rm -rf $D
(( bad == 0 ))
