# One queue for several Macs (README.md "One queue for several Macs"). lib/vmq.zsh sources this file.
# The queue Mac keeps the target list and the queue. Another Mac (a client) keeps neither: its vmq commands and library
# functions run the queue Mac's bin/vmq over ssh (vmq_forward). $VMQ_DATA/queue-host makes a Mac a client (vmq connect writes
# it): one line, tab-separated, <ssh address of the queue Mac> <name of this Mac> [<path of bin/vmq there>].
# A client never falls back to a queue of its own: vmq_lock refuses there, and a command that cannot reach the queue Mac fails.
#
# On the queue Mac the forwarded command has these in its environment:
#   VMQ_REMOTE        the client's name
#   VMQ_REMOTE_PROTO  the client's VMQ_PROTO
#   VMQ_REMOTE_PROC   the client's process the command is for, <PID>@<start time>
#   VMQ_REMOTE_RUN    1 when the client's vmq run acquires (the turn keeps its maker)
#   VMQ_REMOTE_DEAD   processes of the turn that the client found ended (vmq_client_dead), space-separated
#
# A client's process in a turn is <client name>:<PID>@<start time>. The queue Mac cannot look it up with ps, so the turn's remote
# line holds one entry per such process, <client name>:<PID>@<start time>~<epoch seconds of its last beat>, written with the
# queue Mac's clock. While the process lives, a watcher on the client (bin/vmq watch) sends a beat every VMQ_BEAT seconds, and one
# last command when it ends. An entry whose beat is at most VMQ_BEAT_STALE seconds old counts as a live process. An older one is
# neither alive nor known to have ended (the network may be down), so the turn then expires by the lease, VMQ_LEASE seconds after
# the last beat, as after a process that ended.
# The queue format stays 1: a vmq before this one keeps the remote and host lines when it rewrites a turn, takes a client's
# process as not alive, and judges the turn by its last activity, which every beat writes.

VMQ_PROTO=1
VMQ_BEAT=${VMQ_BEAT:-60}
VMQ_BEAT_STALE=$(( VMQ_BEAT * 3 ))
# Seconds one forwarded acquire waits on the queue Mac. The client asks again until its own deadline, so a command left there by
# a broken connection ends within this time.
VMQ_FORWARD_WAIT=10
VMQ_QUEUE_HOST_FILE=$VMQ_DATA/queue-host
typeset -g VMQ_QUEUE_HOST= VMQ_CLIENT= VMQ_QUEUE_BIN=
# Set while a forwarded command runs, so vmq_ssh's own log lines are not forwarded again (vmq_log)
typeset -g VMQ_FORWARDING=
# Time of the last require or keepalive the queue Mac accepted for this shell
typeset -g VMQ_ACCEPTED=0
# 1 once a round of vmq_client_acquire answered 75
typeset -g VMQ_WAITED=0
# <PID>@<start time> <turn key> this shell started a watcher for
typeset -g VMQ_WATCHED=

# Reads $VMQ_DATA/queue-host. With VM_QUEUE_DIR set the caller chose a queue on this Mac, so the file is not read.
vmq_load_queue_host() {
  local a n b
  VMQ_QUEUE_HOST= VMQ_CLIENT= VMQ_QUEUE_BIN=
  [[ -z ${VM_QUEUE_DIR:-} && -e $VMQ_QUEUE_HOST_FILE ]] || return 0
  IFS=$'\t' read -r a n b < $VMQ_QUEUE_HOST_FILE
  # A file that cannot be used must not make this Mac use its own queue: vmq_forward then fails on the address
  VMQ_QUEUE_HOST=${a:-unreadable-queue-host-file} VMQ_CLIENT=${n:-unknown} VMQ_QUEUE_BIN=${b:-}
}
vmq_load_queue_host

# Runs a command of the queue Mac's bin/vmq: vmq_forward <command> [<argument>…] → its stdout, stderr and exit code. 255 when the
# connection failed: whether the command ran is then unknown, and the reason is on stderr.
# Without a path in queue-host, bin/vmq is the installed plugin's (installed_plugins.json), read there on each call, so an update
# on the queue Mac applies at once. An ssh command there has a short PATH, so the Homebrew folders are added for jq.
vmq_forward() {
  local n owner cmd rc REPLY VMQ_FORWARDING=1
  local -a vars=("VMQ_REMOTE=$VMQ_CLIENT" "VMQ_REMOTE_PROTO=$VMQ_PROTO") reply
  vmq_owner_name 2>/dev/null && vars+=("VM_QUEUE_OWNER=$REPLY")
  for n in CLAUDE_CODE_SESSION_ID VM_QUEUE_LABEL VM_QUEUE_TICKET VM_QUEUE_RUN VMQ_REMOTE_PROC VMQ_REMOTE_RUN VMQ_REMOTE_DEAD; do
    [[ -n ${(P)n:-} ]] && vars+=("$n=${(P)n}")
  done
  cmd='PATH="${PATH}:/opt/homebrew/bin:/usr/local/bin"; '
  if [[ -n $VMQ_QUEUE_BIN ]]; then cmd+="v=${(qq)VMQ_QUEUE_BIN}; "
  else cmd+='v=$(jq -r '\''[.plugins["vmq@vmq"][]? | select(.scope == "user") | .installPath][0] // empty'\'' "${HOME}/.claude/plugins/installed_plugins.json")/bin/vmq; '
  fi
  cmd+='[ -x "${v}" ] || { echo "vmq: no vmq on the queue Mac (${v})" >&2; exit 1; }; exec env '"${(j: :)${(@qq)vars}}"' "${v}" '"${(j: :)${(@qq)@}}"
  vmq_ssh $VMQ_QUEUE_HOST -n "$cmd" && rc=0 || rc=$?
  (( rc == 255 )) && print -u2 -r -- "vmq: could not reach the queue on $VMQ_QUEUE_HOST, so whether '$1' was done there is unknown. This Mac ($VMQ_CLIENT) has no queue of its own"
  return $rc
}

# Asks the queue Mac which vmq it runs: vmq_client_probe → REPLY (its version). 1, with the reason on stderr, when it cannot be
# reached or does not serve clients.
vmq_client_probe() {
  local out
  out=$(vmq_forward protocol) || return 1
  [[ $out == <->\ * ]] && (( ${out%% *} >= VMQ_PROTO )) || { print -u2 -r -- "vmq: unexpected answer from $VMQ_QUEUE_HOST: ${out%%$'\n'*}"; return 1 }
  REPLY=${out#* }
}

# The target list of the queue Mac, into the file vmq_load_registry reads: vmq_fetch_registry. When the queue Mac cannot be
# reached, the last copy is read, with a message. It gives names and addresses only: vmq_require asks the queue Mac anyway.
vmq_fetch_registry() {
  local out
  VMQ_REGISTRY=$VMQ_CACHE/queue-host-targets.tsv
  if out=$(vmq_forward list); then
    [[ -d $VMQ_CACHE ]] || mkdir -p -- $VMQ_CACHE || return 1
    print -r -- "$out" >| $VMQ_REGISTRY.$$ && mv -f -- $VMQ_REGISTRY.$$ $VMQ_REGISTRY
  else
    vmq_tell "vmq: the target list could not be read from $VMQ_QUEUE_HOST; using the last copy ($VMQ_REGISTRY)"
  fi
}

# --- On the client ---

# This shell's process, <PID>@<start time>: vmq_client_proc [<PID>] → REPLY
vmq_client_proc() { vmq_proc_id ${1:-$$} || { print -u2 -r -- "vmq: could not read the start time of process ${1:-$$}"; return 1 } }

# Starts the watcher of a process, once per turn in this shell: vmq_client_watch <PID>@<start time> <turn key>. A second watcher of
# the same process and owner ends at once (its lock, bin/vmq watch).
vmq_client_watch() {
  [[ $VMQ_WATCHED == "$1 $2" ]] && return 0
  VMQ_WATCHED="$1 $2"
  VMQ_INSTALLED= "$VMQ_ROOT/bin/vmq" watch $1 </dev/null >/dev/null 2>&1 &!
}

vmq_client_require() {
  local key REPLY
  vmq_owner_name || return 1
  vmq_client_proc || return 1
  local me=$REPLY
  key=$(VMQ_REMOTE_PROC=$me vmq_forward require "$@") || return 1
  VMQ_ACCEPTED=$EPOCHSECONDS
  vmq_client_watch $me $key
}

# As vmq_keepalive. A failed connection is a passing failure (75) only while the turn cannot have expired yet: VMQ_LEASE seconds
# after the last command the queue Mac accepted from this shell another owner may have the target, so the answer is then 1.
vmq_client_keepalive() {
  local rc REPLY
  vmq_owner_name || return 1
  vmq_client_proc || return 75
  VMQ_REMOTE_PROC=$REPLY vmq_forward keepalive && rc=0 || rc=$?
  case $rc in
  0) VMQ_ACCEPTED=$EPOCHSECONDS ;;
  75) ;;
  255)
    (( EPOCHSECONDS - VMQ_ACCEPTED < VMQ_LEASE )) && return 75
    print -u2 -r -- "vmq: the queue Mac accepted nothing from this shell for ${VMQ_LEASE} s, so the turn may have expired and another owner may drive the target"
    return 1 ;;
  *) return 1 ;;
  esac
  return $rc
}

vmq_client_chain_mark() {
  local pid=$1 key REPLY
  shift
  vmq_proc_id $pid || { (( $? == 1 )) && print -u2 -r -- "vmq: no chain process $pid"; return 1 }
  local id=$REPLY
  key=$(VMQ_REMOTE_PROC=$id vmq_forward chain-mark "$@") || return 1
  vmq_client_watch $id $key
}

vmq_client_chain_of() {
  local out
  out=$(vmq_forward chain-of "$@") || return 1
  # A script gives the value to vmq_procs_alive on this Mac, which takes <PID>@<start time>
  print -r -- ${out#$VMQ_CLIENT:}
}

# The processes of this owner's turn that ran on this Mac and have ended: vmq_client_dead → REPLY (as in the turn file, with this
# Mac's name). The queue Mac learns of an ended process from a watcher, or not at all when both were killed; acquire and run need
# the answer now (register: is the request's maker running, did its chain end). 1 when the queue Mac did not answer.
vmq_client_dead() {
  local out v
  local -a dead
  out=$(vmq_forward remote-procs) || return $?
  for v in ${=out}; do
    vmq_procs_alive ${v#$VMQ_CLIENT:} || { (( $? == 1 )) && dead+=($v) }
  done
  REPLY="$dead"
}

# Acquires on the queue Mac: vmq_client_acquire <deadline (epoch seconds, 0 for none)> <argument of acquire>… → the queue Mac's
# output in REPLY, exit codes as acquire (75: the deadline passed). Asks in rounds of VMQ_FORWARD_WAIT seconds. The request's
# maker is this process, so a round left behind by a broken connection and the next round are the same command to the queue.
# A connection that fails is tried again until the deadline; after that the exit code is 1, not 75: the place in the queue is
# not known. A turn a lost round took is found by the next acquire of this owner, or expires.
vmq_client_acquire() {
  local deadline=$1 left rc me dead err line REPLY2
  shift
  vmq_client_proc || return 1
  me=$REPLY
  err=$(mktemp "${TMPDIR:-/tmp}/vmq-acquire.XXXXXX") || return 1
  {
    while true; do
      left=$VMQ_FORWARD_WAIT
      (( deadline > 0 && deadline - EPOCHSECONDS < left )) && left=$(( deadline - EPOCHSECONDS ))
      (( left < 1 )) && left=1
      vmq_client_dead 2>$err && rc=0 || rc=$?
      if (( rc == 0 )); then
        dead=$REPLY
        REPLY2=$(VMQ_REMOTE_PROC=$me VMQ_REMOTE_DEAD=$dead vmq_forward acquire -w $left "$@" 2>$err) && rc=0 || rc=$?
      fi
      # Each line once in this process: every round writes the same reason again
      for line in ${(f)"$(<$err)"}; do vmq_tell "$line"; done
      REPLY=$REPLY2
      (( rc == 75 )) && VMQ_WAITED=1
      (( rc == 75 || rc == 255 )) || return $rc
      if (( deadline > 0 && EPOCHSECONDS >= deadline )); then
        (( rc == 75 )) && return 75
        return 1
      fi
      (( rc == 255 )) && zselect -t 200
    done
  } always { rm -f -- $err }
}

# Releases on the queue Mac: vmq_client_release [<target>…]. Releasing twice does no harm, so a failed connection is tried 3 times.
vmq_client_release() {
  local i rc
  for i in 1 2 3; do
    vmq_forward release "$@" && rc=0 || rc=$?
    (( rc == 255 )) || return $rc
    (( i < 3 )) && zselect -t 200
  done
  print -u2 -r -- "vmq: not released. The turn expires ${VMQ_LEASE} s after its last activity"
  return 1
}

# The watcher: vmq_client_watcher <PID>@<start time>. Sends a beat every VMQ_BEAT seconds while that process lives, then tells the
# queue Mac that it ended. Ends when the process holds no turn any more (beat exit code 1). A failed connection is tried again at
# the next beat.
vmq_client_watcher() {
  local id=$1 pid=${1%%@*} next=$(( EPOCHSECONDS + VMQ_BEAT )) fd rc lock
  vmq_owner_name || return 1
  [[ -d $VMQ_CACHE ]] || mkdir -p -- $VMQ_CACHE || return 1
  lock=$VMQ_CACHE/watch-$pid-$REPLY
  : >> $lock || return 1
  # An earlier watcher of this process may be ending, so wait a moment for its lock
  zsystem flock -t 3 -f fd $lock 2>/dev/null || return 0
  while true; do
    # kill -0 starts no process. The start time is compared before each beat, for a PID used again
    kill -0 $pid 2>/dev/null || break
    if (( EPOCHSECONDS >= next )); then
      vmq_procs_alive $id || { (( $? == 1 )) && break }
      VMQ_REMOTE_PROC=$id vmq_forward beat && rc=0 || rc=$?
      (( rc == 1 )) && { rm -f -- $lock; return 0 }
      next=$(( EPOCHSECONDS + VMQ_BEAT ))
    fi
    zselect -t 100
  done
  VMQ_REMOTE_PROC=$id vmq_forward beat ended
  rm -f -- $lock
}

# --- On the queue Mac ---

# Whether this command came from a client that this vmq can serve: vmq_serving_check
vmq_serving_check() {
  [[ -n ${VMQ_REMOTE:-} ]] || return 0
  [[ $VMQ_REMOTE =~ '^[A-Za-z0-9._-]+$' ]] || { print -u2 -r -- "vmq: a client name takes only letters, digits and . _ -: $VMQ_REMOTE"; return 1 }
  [[ -z ${VMQ_REMOTE_PROC:-} || $VMQ_REMOTE_PROC =~ '^[0-9]+@[A-Za-z0-9_:]+$' ]] || { print -u2 -r -- "vmq: not a <PID>@<start time>: $VMQ_REMOTE_PROC"; return 1 }
  [[ -z $VMQ_QUEUE_HOST ]] || { print -u2 -r -- "vmq: $HOST has no queue: it uses the one on $VMQ_QUEUE_HOST. Connect $VMQ_REMOTE to that Mac"; return 1 }
  (( ${VMQ_REMOTE_PROTO:-0} <= VMQ_PROTO )) || { print -u2 -r -- "vmq: $VMQ_REMOTE runs a newer vmq than the queue Mac ($VMQ_VERSION). Update vmq on the queue Mac"; return 1 }
}

# The client's process this command is for, as turn files name it: vmq_remote_me → REPLY. 1 when there is none.
vmq_remote_me() { REPLY=; [[ -n ${VMQ_REMOTE:-} && -n ${VMQ_REMOTE_PROC:-} ]] || return 1; REPLY="$VMQ_REMOTE:$VMQ_REMOTE_PROC" }

# The clients' processes of a turn file that count as alive: vmq_remote_alive <file> → REPLY (space-separated). 1 when none.
vmq_remote_alive() {
  local e t
  local -a out
  vmq_get $1 remote
  for e in ${=REPLY}; do
    t=${e##*\~}
    [[ $t == <-> ]] && (( EPOCHSECONDS - t <= VMQ_BEAT_STALE )) && ! vmq_has "${VMQ_REMOTE_DEAD:-}" ${e%\~*} && out+=(${e%\~*})
  done
  REPLY="$out"
  (( ${#out} ))
}

# Whether the one process of a maker or chain line is alive: vmq_line_alive <file> <value>. 0, 1, or 2 when the process list could
# not be read.
vmq_line_alive() {
  local -a reply
  if [[ $2 == <->@* ]]; then vmq_turn_procs_alive $2; return; fi
  vmq_remote_alive $1
  vmq_has "$REPLY" $2
}

# The remote line of a turn file with this command's process beating now: vmq_remote_line <file> [ended] → REPLY. With ended, without
# that process. Entries past VMQ_LEASE are dropped: up to then a process cut off from the queue Mac may come back (vmq_keepalive).
vmq_remote_line() {
  local e t me
  local -a out
  vmq_remote_me || { vmq_get $1 remote || true; return 0 }
  me=$REPLY
  vmq_get $1 remote
  for e in ${=REPLY}; do
    t=${e##*\~}
    [[ ${e%\~*} == $me || $t != <-> ]] && continue
    (( EPOCHSECONDS - t <= VMQ_LEASE )) && out+=($e)
  done
  [[ ${2:-} == ended ]] || out+=("$me~$EPOCHSECONDS")
  REPLY="$out"
}

# Whether this command's process has an entry in a turn file, fresh or not: vmq_remote_known <file>
vmq_remote_known() {
  local me
  vmq_remote_me || return 1
  me=$REPLY
  vmq_get $1 remote
  [[ " $REPLY" == *" $me~"* ]]
}

# A beat (under the lock taken here): vmq_beat [ended]. 0 written, 1 this process is in no turn of this owner, or VMQ_HOLD_MAX has
# passed since the last control command or refresh (a beat writes the last activity, so it must not go on for a stuck script), 75
# the lock was not obtained or the queue not read.
vmq_beat() {
  local owner k vm rc=0 line a
  vmq_owner_name || return 1; owner=$REPLY
  vmq_lock || return 75
  {
    if ! vmq_settle $owner; then rc=75
    elif k=$REPLY; [[ -z $k ]] || ! vmq_remote_known ${Q_file[$k]}; then rc=1
    elif [[ ${1:-} != ended ]] && vmq_get ${Q_file[$k]} active && a=$REPLY && [[ $a == <-> ]] && (( EPOCHSECONDS - a > VMQ_HOLD_MAX )); then rc=1
    else
      vmq_remote_line ${Q_file[$k]} ${1:-}; line=$REPLY
      for vm in ${=Q_vms[$k]}; do vmq_rewrite "$VMQ_DIR/$vm/$k" remote="$line" || rc=75; done
    fi
  } always { vmq_unlock }
  return $rc
}

# The client's processes named in this owner's turn, one per line (vmq_client_dead asks): vmq_remote_procs. Writes nothing.
vmq_remote_procs() {
  local k l e ok=0
  local -a out
  vmq_owner_name || return 1; local owner=$REPLY
  vmq_lock || return 1
  { vmq_load && vmq_scan && ok=1 } always { vmq_unlock }
  (( ok )) || return 1
  vmq_key $owner; k=$REPLY
  [[ -n $k ]] || return 0
  for l in maker chain remote; do
    vmq_get ${Q_file[$k]} $l
    for e in ${=REPLY}; do [[ $e == $VMQ_REMOTE:* ]] && out+=(${e%\~*}); done
  done
  (( ${#out} )) && print -rl -- ${(u)out}
  return 0
}
