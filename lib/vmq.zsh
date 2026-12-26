# vmq: the control queue for targets several sessions share (README.md). A project's tools source this file:
#   source "<vmq>/lib/vmq.zsh"
# The functions and variables a script may use are the tables in README.md, "Functions for scripts", with how each returns its
# result and its exit codes. tests/scripts.zsh compares those tables with this file. A change to one of them is a change for other
# projects: update the tables and say so there. Everything else here is internal and changes without notice.
# When several sessions drive the same VM or device, one session's clicks, key presses or snapshot restores break another
# session's test. Only the owner that holds a turn drives the target. The project's tool calls vmq_require before each control
# command, so a session without a turn is refused before anything happens.
#
# Target list: VMQ_REGISTRY (default $VMQ_DATA/resources.tsv). One line per target: <name> <Mac> <roles> <os> (tab-separated).
# One list per Mac.
# Queue: VMQ_DIR (default $VMQ_DATA/queue). Keep it on this Mac's local disk: the fcntl lock (vmq_lock below) is not
# relied on over SMB or other network disks, and a turn's holding process is looked up with this Mac's ps. A target on
# another Mac uses the queue of the Mac that runs the command driving it, or the queue of the Mac named in $VMQ_DATA/queue-host
# (lib/remote.zsh: one queue for several Macs). A tool that runs itself again on another Mac sets
# VM_QUEUE_INTERNAL=1 there to skip the check.
#
# One turn = one request. A request is a list of groups, and each group gets one candidate. A group is comma-separated
# candidates (`Server1,Server2`, or a role `@server`). One candidate can be several targets joined with `+`
# (`Server2+Client2`): that candidate is taken only when all its targets are free. When a joined part is a role
# (`@server+@client`), only targets on the same Mac (second column of resources.tsv) are joined, for a server and a client
# that must pair on one Mac. Of the candidates, the one free first is given.
# Turn file: $VMQ_DIR/<candidate>/<10-digit sequence>-<owner>, the same content under each candidate. Lines: owner, session
# (CLAUDE_CODE_SESSION_ID of the shell that registered the turn, absent outside Claude Code; every rewrite keeps it), label,
# created, need (groups space-separated, candidates comma-separated, targets in a candidate joined with +), held (the targets
# taken, once taken), active (time of the last control command or vmq_keepalive), procs (the processes that called that
# control command, `<PID>@<start time>` space-separated), chain (vmq_chain_mark), maker (the process of the acquire or run the
# request belongs to, `<PID>@<start time>`: the one that made it, changed it or took it over. register in bin/vmq writes it and
# refuses the owner's other commands while it is alive. Rewrites keep it, except that acquire drops it when it takes the turn
# for its caller), vmq (the version of the vmq that last wrote the file, from .claude-plugin/plugin.json; vmq before 0.5.0
# wrote no such line). On taking, the files of the candidates not taken are removed.
# The file's modification time is the last activity.
# Queue format: $VMQ_DIR/.format holds the format number of the queue (vmq_format_check). A vmq refuses a queue in a newer
# format than it knows, so a process that started before an update cannot apply old rules to it.
# Reading: under the lock every turn file is read once into memory (vmq_load) with the processes it names (vmq_load_procs, one
# ps); the judgements read that memory, and a file or process list that cannot be read stops the command before it writes.
#
# Assignment (vmq_plan): targets of held turns are set aside first, then waiting turns are read in sequence order, and for
# each group a candidate whose targets are all free is picked. When every group is filled, the turn is assigned. A turn that
# cannot be filled is skipped, so a later turn can use a free target while an earlier one waits for another.
# A turn older than VM_QUEUE_STARVE seconds (default 1800) since it registered reserves the free targets among its candidates
# even when it cannot be filled yet, so later turns cannot keep taking them. An assigned turn is taken by its owner's next
# acquire or control command (vmq_commit).
# An owner has one turn. To get more targets after taking, release and acquire them together. While waiting, the request can
# be changed under the same sequence number.
# Owner: VM_QUEUE_OWNER, else CLAUDE_CODE_SESSION_ID, which Claude Code gives each session. Subagents (Agent tool) inherit the
# session id, so a subagent that drives a target on its own sets its own VM_QUEUE_OWNER.
# A turn is valid for VM_QUEUE_LEASE seconds (default 1200) from its last activity. vmq_require and acquire write the time.
# A turn idle longer is removed by the next reader of the queue. A turn across several targets is removed when all its files
# are past VM_QUEUE_LEASE (vmq_purge). A turn held by an ended chain does not get its time written by the same owner's reads
# (vmq mine, vmq_chain_of) or by the waits of acquire and run (see vmq_chain_ended and vmq_sync).
# Pinning a turn: with VM_QUEUE_TICKET set to a turn key (<10-digit sequence>-<owner>, from vmq ticket), vmq_require,
# vmq_keepalive, vmq_chain_of, vmq_chain_mark, vmq release and vmq mine act only when that key is this owner's current turn,
# and otherwise do nothing and return 1 (vmq_ticket_ok).
# A turn whose holding process is alive is not removed for inactivity. vmq_require writes the shell process that called it
# ($$, the script when called from one) into procs, and the queue reader (vmq_purge) writes a new modification time while that
# process lives. When it ends, the turn is removed VM_QUEUE_LEASE seconds after the next read of the queue (waiters read every
# 2 seconds). After VM_QUEUE_HOLD_MAX seconds (default 3600) from the last control command or refresh (active), the time is no
# longer written even if the process lives, so a stuck script's turn is also removed VM_QUEUE_LEASE seconds later.
# The limit is meant for a long step that drives no target (an app build) inside a script that holds a turn.

zmodload zsh/datetime
zmodload -F zsh/stat b:zstat
zmodload zsh/system
zmodload zsh/zselect

VMQ_ROOT=${${(%):-%x}:A:h:h}
source "$VMQ_ROOT/lib/paths.zsh"
# A copy that is not the installed one reads the installed lib instead (vmq_installed in lib/paths.zsh). VMQ_INSTALLED tells
# that lib it is the hand-over, and it is not exported, so commands started later check again.
if vmq_installed $VMQ_ROOT && [[ -r $REPLY/lib/vmq.zsh ]]; then
  typeset -g VMQ_INSTALLED=1
  source "$REPLY/lib/vmq.zsh"
  return
fi
# This copy's version, from .claude-plugin/plugin.json (read in this process, without jq). It goes into the vmq line of the
# turn files this copy writes and into vmq paths.
typeset -g VMQ_VERSION=unknown
[[ -r $VMQ_ROOT/.claude-plugin/plugin.json && $(<$VMQ_ROOT/.claude-plugin/plugin.json) =~ '"version"[[:space:]]*:[[:space:]]*"([^"]+)"' ]] && VMQ_VERSION=$match[1]
VMQ_REGISTRY=${VMQ_REGISTRY:-$VMQ_DATA/resources.tsv}
VMQ_DIR=${VM_QUEUE_DIR:-$VMQ_DATA/queue}
VMQ_LEASE=${VM_QUEUE_LEASE:-1200}
VMQ_STARVE=${VM_QUEUE_STARVE:-1800}
VMQ_HOLD_MAX=${VM_QUEUE_HOLD_MAX:-3600}
# One queue for several Macs: whether this Mac uses the queue of another one, and both sides of a forwarded command
source "$VMQ_ROOT/lib/remote.zsh"
# What reading the queue found (vmq_scan). Keys are turn file names (<sequence>-<owner>).
typeset -gA Q_vms Q_file Q_need Q_held Q_alloc Q_busy
# The queue in memory (vmq_load): Q_text[file] = the turn file's content, Q_mtime[file] = its modification time (last activity),
# Q_start[PID] = that process's start (the part after @ in vmq_turn_proc_id), or empty when there is no such process.
typeset -gA Q_text Q_mtime Q_start
# Read failures already written to stderr by this process (vmq_unreadable), so a waiting loop writes each one once
typeset -gA VMQ_TOLD
# Writes a message to stderr once in this process: vmq_tell <message>. A waiting loop (acquire, run) that meets the same
# failure on each read writes it once. Defined here because this file reads the target list when it is sourced
# (vmq_load_registry below), which tells about a skipped line.
vmq_tell() {
  (( ${+VMQ_TOLD[$1]} )) && return 0
  VMQ_TOLD[$1]=1
  print -u2 -r -- $1
}
# Expiry of a turn file (vmq_expiry) or a turn (vmq_key_expiry)
typeset -ga Q_exp

# The queue's own files in $VMQ_DIR, beside one folder per target: the lock, the last sequence number, the format number, the
# change number and the log. Their paths are built from this table, and a target name may not be one of these names
# (vmq_target_name_check): before 0.5.3 vmq target add took .seq or log, and acquire then failed (mkdir: File exists).
typeset -gA VMQ_QFILE=(lock .lock seq .seq format .format gen .gen log log)
typeset -g VMQ_NAME_WHY=
# Whether a name can be a target: vmq_target_name_check <name>. 0 when it can; otherwise 1 with the reason in VMQ_NAME_WHY
# (not REPLY: vmq_load_registry calls this). The name is a folder in $VMQ_DIR and part of turn file paths, so it takes
# letters, digits and . _ - only, does not start with . (the queue's own files do, and a newer vmq may add more) and is not a
# name in VMQ_QFILE.
vmq_target_name_check() {
  VMQ_NAME_WHY=
  [[ $1 =~ '^[A-Za-z0-9._-]+$' ]] || { VMQ_NAME_WHY="a target name takes only letters, digits and . _ -"; return 1 }
  [[ $1 == .* ]] && { VMQ_NAME_WHY="a target name does not start with . (the queue's own files do)"; return 1 }
  (( ${${(v)VMQ_QFILE}[(Ie)$1]} )) && { VMQ_NAME_WHY="$1 is the name of a file of the queue ($VMQ_DIR/$1)"; return 1 }
  return 0
}

# Whether a value can be an ssh destination: vmq_address_check <address>. ssh would take one starting with - as an option, such as
# -oProxyCommand=<command>.
vmq_address_check() { [[ $1 =~ '^[A-Za-z0-9._:@][A-Za-z0-9._:@-]*$' ]] }

# Reads the target list. VMQ_HOST[name] = Mac, VMQ_ROLES[name] = roles (space-separated), VMQ_OS[name] = the target's
# operating system (`-` for none). read's last name takes all remaining columns, so os must be named or the fourth column
# would be appended to roles.
typeset -gA VMQ_HOST VMQ_ROLES VMQ_OS
vmq_load_registry() {
  local name host roles os
  VMQ_HOST=() VMQ_ROLES=() VMQ_OS=()
  # On a client the list is the queue Mac's. bin/vmq forwards the commands that use it, so it sets VMQ_NO_REGISTRY
  if [[ -n $VMQ_QUEUE_HOST ]]; then
    [[ -z ${VMQ_NO_REGISTRY:-} ]] || return 0
    vmq_fetch_registry || return 1
  fi
  # VMQ_REGISTRY_OPTIONAL=1 (bin/vmq init and target) reads a missing list as empty without the message
  [[ -r $VMQ_REGISTRY ]] || { [[ -n ${VMQ_REGISTRY_OPTIONAL:-} ]] || print -u2 -r -- "vmq: no target list: $VMQ_REGISTRY (vmq init, then vmq target add)"; return 1 }
  while IFS=$'\t' read -r name host roles os; do
    [[ -z $name || $name == \#* ]] && continue
    vmq_target_name_check $name || { vmq_tell "vmq: target $name in $VMQ_REGISTRY is skipped: $VMQ_NAME_WHY. Change that line in the file"; continue }
    vmq_address_check "$host" || { vmq_tell "vmq: target $name in $VMQ_REGISTRY is skipped: its Mac address is not an ssh address (${(q+)host}). Change that line in the file"; continue }
    VMQ_HOST[$name]=$host VMQ_ROLES[$name]=${roles//,/ } VMQ_OS[$name]=${os:--}
  done < "$VMQ_REGISTRY"
}
# ssh options for a Mac: vmq_ssh_opts <identity address> → reply. The identity address (second column of resources.tsv) stays
# the ssh destination, and the options this function returns go before it: `vmq_ssh_opts $h; ssh "${reply[@]}" $h …`.
# reply always starts with VMQ_SSH_BASE (below). Then the addresses in hosts.tsv are tried in order, 2 seconds each
# (vmq_port_open <address>). When the address that answers is the identity address, nothing is added; when it is another one,
# -o HostName=<that address> -o HostKeyAlias=<identity address> is added so the same host key is checked. When none answers,
# the exit code is 1 (ssh then reports that failure itself). An identity address not in hosts.tsv gets VMQ_SSH_BASE alone.
# This is for a Mac reachable on several networks (a direct link and the LAN): when the first link is down, the next one is used.
# VMQ_SSH_BASE: the shared ssh options for Macs and VMs. No password prompts (BatchMode), a connection that does not open in
# 5 seconds is dropped (ConnectTimeout), and a peer that stops answering is asked every 15 seconds and dropped after 4 missed
# answers (about 75 seconds with the first 15, exit code 255). sshd answers keepalives apart from the remote command, so a long
# healthy command is not cut. A hung ssh would otherwise hold a turn until its lease runs out. A caller that also uses ssh to a
# guest VM uses this array as it is.
typeset -ga VMQ_SSH_BASE=(-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)
VMQ_HOSTS_FILE=${VMQ_HOSTS_FILE:-$VMQ_DATA/hosts.tsv}
# Whether TCP port 22 of an address accepts a connection within 2 seconds: vmq_port_open <address> → 0 or 1.
# macOS nc takes the connect timeout as -G (its -w is the idle timeout); the OpenBSD nc of Linux distributions (netcat-openbsd)
# takes it as -w. Without nc, zsh's own TCP module under coreutils timeout is used.
vmq_port_open() {
  if [[ $OSTYPE == darwin* ]]; then nc -z -G 2 $1 22 >/dev/null 2>&1
  elif (( $+commands[nc] )); then nc -z -w 2 $1 22 >/dev/null 2>&1
  else timeout 2 zsh -c 'zmodload zsh/net/tcp && ztcp $1 22 && ztcp -c' zsh $1 >/dev/null 2>&1
  fi
}
vmq_ssh_opts() {
  local id=$1 key addrs a
  reply=($VMQ_SSH_BASE)
  [[ -r $VMQ_HOSTS_FILE ]] || return 0
  while IFS=$'\t' read -r key addrs; do
    [[ $key == $id ]] && break
    addrs=
  done < "$VMQ_HOSTS_FILE"
  [[ -n $addrs ]] || return 0
  for a in ${=addrs}; do
    vmq_port_open $a || continue
    [[ $a == $id ]] || reply+=(-o "HostName=$a" -o "HostKeyAlias=$id")
    return 0
  done
  return 1
}
# Runs ssh to a Mac: vmq_ssh <identity address> [ssh options…] [remote command…] → ssh's exit code. vmq_ssh_opts picks the
# options on every attempt. ssh also takes options after the destination (`vmq_ssh $h -n uptime`). The remote command's stdout
# and stderr pass through, and ssh's own diagnostics (taken with -E) are copied to stderr on every attempt. The retry loop is
# vmq_ssh_retry below; scp and ssh to a guest VM call it directly.
# Only a connection that ended in the banner exchange (exit code 255 and "during banner exchange") is retried with a new
# connection: before the banner the remote command has not started and standard input has not been read. No attempt starts
# after VMQ_SSH_RETRY_S seconds from the first. Every retry writes its count and elapsed seconds to stderr and the queue log.
# Why: on macOS, packets of a new ssh flow are sometimes dropped right after it connects (kernel log "reason: NECP"), and such
# a connection times out in the banner exchange while a new connection a few seconds later works. Waiting longer on the same
# connection did not help, so a new connection is opened instead.
# VMQ_SSH_RETRY_S (default 30) is an estimate: the second attempt starts about 5.1 seconds after the first (ConnectTimeout 5),
# so 30 allows about six attempts. To measure again, collect attempt counts, elapsed seconds and exit codes from the queue log:
# `grep -E '(ssh|scp) [^ ]+: [0-9]+ attempts' "$VMQ_DIR/log"`, and look for runs that hit the limit and ended with 255.
# Measured on 2026-12-17 from the queue log of one Mac (25,913 lines from 2026-10-12): 2 connections were retried, both ended
# at the second attempt (8.2 s and 12.1 s after the first, exit code 0), and none reached 30 s.
VMQ_SSH_RETRY_S=${VMQ_SSH_RETRY_S:-30}
# The retry loop: vmq_ssh_retry <log name> <prepare function> [its arguments…] → the command's exit code. vmq_ssh to a Mac and a
# project's ssh or scp to a guest VM share these rules from here.
# <prepare function> is called on every attempt and puts the whole command to run into reply. That command's ssh diagnostics
# must go to the $VMQ_SSH_ERR file: `-E "$VMQ_SSH_ERR"` for ssh, `-S "$VMQ_ROOT/bin/vmq-ssh-e"` for scp (it runs ssh with -E
# set to that file). The file is copied to stderr on every attempt.
# The log name is a target without spaces, such as "ssh <identity address>" or "scp <VM>" (the measuring grep looks for that form).
vmq_ssh_retry() {
  local name=$1 prep=$2 rc n=0 t0=$EPOCHREALTIME msg
  shift 2
  local -x VMQ_SSH_ERR
  VMQ_SSH_ERR=$(mktemp "${TMPDIR:-/tmp}/vmq-ssh.XXXXXX") || return 255
  while :; do
    (( ++n ))
    $prep "$@"
    # Take the exit code as a list so a caller under set -e does not end at the failing command
    "${reply[@]}" && rc=0 || rc=$?
    [[ -s $VMQ_SSH_ERR ]] && cat -- $VMQ_SSH_ERR >&2
    (( rc == 255 )) && grep -q 'during banner exchange' $VMQ_SSH_ERR && (( EPOCHREALTIME - t0 < VMQ_SSH_RETRY_S )) || break
    : >| $VMQ_SSH_ERR
    msg=$(printf '%s: ended in the banner exchange, retrying with a new connection (attempt %d, %.1f s after the first)' $name $(( n + 1 )) $(( EPOCHREALTIME - t0 )))
    print -u2 -r -- "vmq_ssh: $msg"
    vmq_log "$msg" 2>/dev/null || true
  done
  if (( n > 1 )); then
    msg=$(printf '%s: %d attempts, %.1f s, exit code %d' $name $n $(( EPOCHREALTIME - t0 )) $rc)
    print -u2 -r -- "vmq_ssh: $msg"
    vmq_log "$msg" 2>/dev/null || true
  fi
  rm -f -- $VMQ_SSH_ERR
  return $rc
}
# vmq_ssh's prepare function: picks the address again on every attempt (the first link may have gone down in between)
vmq_ssh_cmd() { local id=$1; shift; vmq_ssh_opts $id || true; reply=(ssh -E "$VMQ_SSH_ERR" "${reply[@]}" $id "$@") }
vmq_ssh() {
  vmq_address_check "$1" || { print -u2 -r -- "vmq_ssh: not an ssh address: ${(q+)1}"; return 255 }
  vmq_ssh_retry "ssh $1" vmq_ssh_cmd "$@"
}

# Targets with a role, by name: vmq_role_members <role> → reply. vmq_with_role <role> prints them, one per line.
vmq_role_members() { local v; reply=(); for v in ${(ok)VMQ_HOST}; do vmq_has "${VMQ_ROLES[$v]}" $1 && reply+=($v); done; true }
vmq_with_role() { vmq_role_members $1; (( ${#reply} )) && print -rl -- $reply; true }

# Optional: in a Doghoodie terminal tab, the id of the Claude Code session that opened the tab: vmq_owner_doghoodie
# Doghoodie (a terminal app) can run a session's Bash commands in its own tabs (`doghoodie run --session cc-<first 8 characters
# of the session id>[/<name>]`). That tab's shell is a login shell the app opened, so it does not inherit CLAUDE_CODE_SESSION_ID
# and has no claude among its parent processes; it has DOGHOODIE_TERMINAL and DOGHOODIE_SOCKET. So the tab's session name is read
# from `doghoodie ls --json`, and the id is printed only when exactly one live session in `claude agents --json` has a sessionId
# starting with those 8 characters, in REPLY. Without DOGHOODIE_TERMINAL this function is never called.
vmq_owner_doghoodie() {
  local t=${DOGHOODIE_TERMINAL:-} h helper inst name prefix ids
  [[ $t =~ '^[0-9]+$' ]] || return 1
  for h in ${commands[doghoodie]:-} $HOME/Applications/Doghoodie.app/Contents/Helpers/doghoodie /Applications/Doghoodie.app/Contents/Helpers/doghoodie; do
    [[ -x $h ]] && { helper=$h; break }
  done
  [[ -n $helper ]] || { print -u2 -r -- "vmq: Doghoodie terminal $t, but no doghoodie executable on PATH, in ~/Applications or in /Applications"; return 1 }
  (( $+commands[jq] && $+commands[claude] )) || { print -u2 -r -- "vmq: jq and claude must be on PATH to find the owner of Doghoodie terminal $t"; return 1 }
  # With several app instances, read only this tab's instance (the pid in its control socket control-<pid>.sock).
  local -a iopt
  inst=${${DOGHOODIE_SOCKET:t}#control-}; inst=${inst%.sock}
  [[ $inst =~ '^[0-9]+$' ]] && iopt=(-i $inst)
  name=$("$helper" ls $iopt --json | jq -r --argjson t $t 'map(select(.terminal == $t)) | if length == 1 then (.[0].session // "") else "" end') \
    || { print -u2 -r -- "vmq: could not read doghoodie ls --json (Doghoodie terminal $t)"; return 1 }
  prefix=${${name#cc-}%%/*}
  [[ $name == cc-* && $prefix =~ '^[0-9a-f]{8}$' ]] \
    || { print -u2 -r -- "vmq: the session name of Doghoodie terminal $t is not cc-<first 8 characters of a session id>: ${name:-none}"; return 1 }
  ids=$(claude agents --json | jq -r --arg p $prefix '[.[] | .sessionId // empty | select(startswith($p))] | unique | .[]') \
    || { print -u2 "vmq: could not read claude agents --json"; return 1 }
  local -a found=(${(f)ids})
  (( $#found == 1 )) \
    || { print -u2 -r -- "vmq: ${#found} live Claude Code sessions start with $prefix, from Doghoodie session name $name (there must be 1)"; return 1 }
  REPLY=$found[1]
}

# The owner name: vmq_owner_name → REPLY. It goes into file names, so only letters, digits and . _ - are accepted.
# VM_QUEUE_OWNER, else CLAUDE_CODE_SESSION_ID, else CODEX_THREAD_ID (the id Codex gives the commands of a thread), else in a
# Doghoodie tab the value of vmq_owner_doghoodie. On a client VM_QUEUE_OWNER gets .<client name>, because two Macs can use the
# same name; the ids are unique already.
# vmq_owner prints it, for a project's tools.
vmq_owner_name() {
  local o=${VM_QUEUE_OWNER:-${CLAUDE_CODE_SESSION_ID:-${CODEX_THREAD_ID:-}}}
  [[ -n $VMQ_QUEUE_HOST && -n ${VM_QUEUE_OWNER:-} && $o != *.$VMQ_CLIENT ]] && o+=.$VMQ_CLIENT
  [[ -z $o && -n ${DOGHOODIE_TERMINAL:-} ]] && { vmq_owner_doghoodie || return 1; o=$REPLY }
  [[ -n $o ]] || { print -u2 "vmq: no owner. Set VM_QUEUE_OWNER=<name> (a Claude Code session uses CLAUDE_CODE_SESSION_ID)"; return 1 }
  [[ $o =~ '^[A-Za-z0-9._-]+$' ]] || { print -u2 -r -- "vmq: an owner name takes only letters, digits and . _ -: $o"; return 1 }
  REPLY=$o
}
vmq_owner() { vmq_owner_name || return 1; print -r -- $REPLY }
vmq_load_registry

# Version check of the calling tool: vmq_tool_current. When the script that sourced this file ($ZSH_ARGZERO resolved against the
# working folder at source time, or that folder when it is not a file) is inside a git work tree and that repository's main
# branch has .vmq-required, this work tree must pass every line: HEAD contains that commit, or the work tree content of the
# paths on that line equals main. When any line fails, the reason and the fix go to stderr and the return is 1. Without that
# repository or file, 0. Line format: <commit>\t<paths, space-separated>\t<note>. Lines starting with # and blank lines are skipped.
# The branch the list is read from is VMQ_REQUIRED_REF (default main), for trying a list on a test branch first.
# Why: an old work tree branched long before a fix on main can run an old tool that lacks the fix (an ssh without keepalive
# that holds a turn for half an hour). The old tool does not have the new check itself, but it always sources this file, so
# vmq_require checks here. The list is read from main, not the work tree, so a new line applies to running scripts at once.
# Before adding a line, check that the work trees of running scripts have that commit (a refused script's cleanup is refused too).
# A git failure is not an answer (0.5.6). Up to 0.5.5 any exit code but 0 was one: a merge-base or diff that failed read as
# "commit missing" and refused a tool that has it, and a failed read of the repository or the list let an old tool pass. Now each
# git command that fails is run once more (vmq_tool_git), and when it fails again the return is 1 with git's own stderr.
# Normal negatives do not come from a failing git: no .git in the folder or above it (vmq_tool_in_repo), no main branch, no list.
VMQ_CALLER=${ZSH_ARGZERO:A}
[[ -f $VMQ_CALLER ]] && VMQ_CALLER_DIR=${VMQ_CALLER:h} || VMQ_CALLER_DIR=$PWD

# git for vmq_tool_current: vmq_tool_git <arguments> → REPLY its stdout, reply=(its stderr), the return is its exit code. 0 and 1
# are answers (1: not an ancestor, or a difference); any other is run once more after VMQ_TOOL_GIT_WAIT hundredths of a second.
VMQ_TOOL_GIT_WAIT=50
vmq_tool_git() {
  local all rc try
  for try in 1 2; do
    # stdout goes to the outer $(…) through fd 3 and stderr to err, so a warning is never read as output
    all=$( { err=$(git "$@" 2>&1 >&3 3>&-) && rc=0 || rc=$?; } 3>&1; print -rn -- $'\0'"$rc"$'\0'"${err//$'\0'/}")
    # Taken from the end: stdout is file content and may hold a NUL, and (( )) would run a $(…) in an rc read from it
    reply=("${all##*$'\0'}"); all=${all%$'\0'*}
    rc=${all##*$'\0'}; REPLY=${${all%$'\0'*}%$'\n'}
    [[ $rc == <-> ]] || rc=128
    (( rc > 1 && try == 1 )) || break
    zselect -t $VMQ_TOOL_GIT_WAIT || true
  done
  return $rc
}

# 0 when the folder or one above it on the same file system has .git: vmq_tool_in_repo <folder>. git exits 128 both for "not a
# repository" and for one it could not read, so this is not asked of git. git stops at a file system boundary too.
vmq_tool_in_repo() {
  local d=$1 dev
  local -a st
  zstat -A st +device -- $d 2>/dev/null && dev=$st[1]
  while true; do
    [[ -e $d/.git ]] && return 0
    [[ $d == / || $d == ${d:h} ]] && return 1
    d=${d:h}
    zstat -A st +device -- $d 2>/dev/null && [[ $st[1] != $dev ]] && return 1
  done
}

# git could not answer: vmq_tool_unread <what was read> <git's stderr>. Always 1.
vmq_tool_unread() {
  print -u2 "vmq: refused because git could not read whether this tool has the main commits needed to drive targets (nothing was done; tried twice)."
  print -u2 -r -- "  tool: $VMQ_CALLER"
  print -u2 -r -- "  could not read: $1"
  print -u2 -r -- "  git: ${2:-no message}"
  print -u2 "  This does not say a commit is missing. Run the command again; if it stays, fix what git reports."
  return 1
}

vmq_tool_current() {
  local top c paths note line main list err rc head REPLY branch=${VMQ_REQUIRED_REF:-main}
  local -a missing f reply
  # Without git nothing can be checked, as before
  (( $+commands[git] || $+functions[git] )) && vmq_tool_in_repo $VMQ_CALLER_DIR || return 0
  vmq_tool_git -C "$VMQ_CALLER_DIR" rev-parse --is-inside-work-tree --show-toplevel && rc=0 || rc=$?
  [[ $REPLY == false* ]] && return 0   # in .git itself, such as a hook
  (( rc == 0 )) || { vmq_tool_unread "the work tree of $VMQ_CALLER_DIR" "$reply[1]"; return 1 }
  top=${REPLY#*$'\n'}
  # for-each-ref prints nothing and exits 0 for no such branch; a branch file it could not read is a warning on stderr
  vmq_tool_git -C "$top" for-each-ref --format='%(objectname)' refs/heads/$branch && rc=0 || rc=$?
  main=$REPLY
  (( rc )) || [[ -z $main && -n $reply[1] ]] && { vmq_tool_unread "branch $branch of $top" "$reply[1]"; return 1 }
  [[ -n $main ]] || return 0
  vmq_tool_git -C "$top" ls-tree --name-only $main -- .vmq-required || { vmq_tool_unread "the files of branch $branch" "$reply[1]"; return 1 }
  [[ -n $REPLY ]] || return 0
  vmq_tool_git -C "$top" cat-file blob $main:.vmq-required || { vmq_tool_unread ".vmq-required on branch $branch" "$reply[1]"; return 1 }
  list=$REPLY
  for line in "${(@f)list}"; do
    f=("${(@ps:\t:)line}"); c=$f[1] paths=${f[2]:-} note=${(pj:\t:)f[3,-1]}
    [[ -z $c || $c == \#* ]] && continue
    vmq_tool_git -C "$top" merge-base --is-ancestor "$c" HEAD && rc=0 || rc=$?
    (( rc )) || continue
    (( rc > 1 )) && err="${reply[1]:-exit code $rc}" || err=
    if [[ -n $paths ]]; then
      vmq_tool_git -C "$top" diff --quiet $main -- ${=paths} && rc=0 || rc=$?
      (( rc )) || continue
      (( rc > 1 )) && { vmq_tool_unread "the difference of $paths from branch $branch" "$reply[1]"; return 1 }
    fi
    # The paths differ (or the line has none), so the answer is merge-base's
    [[ -n $err ]] && { vmq_tool_unread "whether HEAD of $top has commit $c ($note)" "$err"; return 1 }
    missing+=("$c"$'\t'"$paths"$'\t'"$note")
  done
  (( ${#missing} )) || return 0
  vmq_tool_git -C "$top" rev-parse --short HEAD && head=$REPLY || head="could not be read"
  print -u2 "vmq: refused because this tool's version lacks main commits needed to drive targets (nothing was done)."
  print -u2 -r -- "  tool: $VMQ_CALLER"
  print -u2 -r -- "  work tree: $top (HEAD $head)"
  for line in $missing; do
    f=("${(@ps:\t:)line}"); paths=$f[2]
    print -u2 -r -- "  missing commit: $f[1] ${(pj:\t:)f[3,-1]}"
    line="    fix: merge $branch into the branch (git -C ${(q)top} merge $branch)"
    [[ -n $paths ]] && line+=" or check out those paths from it (git -C ${(q)top} checkout $branch -- $paths)"
    print -u2 -r -- "$line"
  done
  print -u2 -r -- "  list: .vmq-required on branch $branch"
  return 1
}

# Appends one line to the queue log with the time before it: vmq_log <text>. 1 when the text holds a control character (a line break
# would add a record that vmq ended reads as an event) or the log could not be written; the reason is on stderr. A script's text
# does not start with an event name of the Log rule in README.md ("Rules"), which vmq ended reads.
vmq_log() {
  local t
  vmq_one_line "$*" || { print -u2 -r -- "vmq: a log line takes no control character, so it was not written: ${(q+)*}"; return 1 }
  if [[ -n $VMQ_QUEUE_HOST ]]; then
    # A retry of the ssh that forwards a command is on stderr only: logging it would forward again
    [[ -n $VMQ_FORWARDING ]] || vmq_forward log "$*"
    return
  fi
  strftime -s t '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS
  print -r -- "$t $*" >> "$VMQ_DIR/${VMQ_QFILE[log]}"
}

# The lock held while the queue is changed: an fcntl lock (zsystem flock) on $VMQ_DIR/.lock. The kernel ties it to the process
# that holds it, so only that process releases it (vmq_unlock), and the kernel releases it when that process ends, also by exit
# or KILL. A caller waits up to VMQ_LOCK_WAIT seconds (default 120), then gives up with exit code 1.
# Before, the lock was a directory (mkdir .mutex) with a rule that a lock older than 30 seconds was left by an ended process. On
# a GitHub ubuntu runner two processes held it at once (CI runs 46036892280 and 46037313663, traced with the holder's pid written into the lock):
# one process's rmdir removed a lock another process had just taken, and from then on each release removed the next holder's
# lock. A turn file was then written again after its turn was released, which left an empty request that kept two targets
# assigned to an owner that had ended (tests/pair.zsh, CI run 46032992617). The 30-second rule would also take a lock from a
# holder slower than that (a slow disk or host).
# Inside the holding process the lock file must not be opened and closed again: closing any descriptor of the file releases
# the process's fcntl locks. Subshells and child processes do not hold the lock, so their opening and closing does not release it.
# A signal trap that changes the queue calls vmq_on_signal <action> <exit code>: it releases the lock when this process holds
# it, runs the action and exits. The section the signal came in does not go on, for two reasons.
# - The action runs vmq release in a child process, which takes the lock. Run while this process still held it, the child
#   waited until VMQ_LOCK_WAIT ran out, every other vmq command with it, and the release failed (vmq 0.4.4; CI run
#   49639301675: 122 s, the run's request left; reproduced on macOS with sed slowed to 0.3 s a call, as starting a process is
#   slow on Git Bash).
# - A signal to the process group (a tool stop) also ends the ps this process is waiting for (before 0.5.0 also a sed), so
#   that read comes back empty. Going on with it (vmq 0.4.5 ran the action after the section) judged another owner's live turn
#   expired by an empty procs line and removed it (tests/run-signal.zsh check 6). zsh runs the trap after that child ends and
#   before the next command, so exiting in the trap uses no such read. vmq_ps also takes a ps that ended without its list as a
#   failed read, not as no processes.
# What the section left half done is the run's own turn, which the release removes, or expiry and format rewrites that the
# next vmq_sync does again. zsh runs a trap only between commands, so zsystem sets the lock variable itself (-f VMQ_LOCK_FD).
# WSL 1 runs Linux programs on the Windows kernel, and there fcntl locks do not keep other processes out (CI run 46039179664:
# 8 processes adding 25 each under the lock ended at 2, not 200). WSL 2 runs a Linux kernel. So on WSL 1 vmq refuses to change
# the queue instead of changing it without a lock. WSL 1's kernel release names Microsoft (4.4.0-<build>-Microsoft); WSL 2's
# ends in microsoft-standard-WSL2.
VMQ_LOCK_WAIT=${VMQ_LOCK_WAIT:-120}
# zsystem flock -t tries again once a second unless -i sets the interval, which zsh has from 5.9 (NEWS, "Changes from 5.8.1 to
# 5.9"). Once a second made a command that met a held lock wait up to 1 s after the release, so tests/stress.zsh's 10 runs
# registered one a second and never held two targets at once (vmq 0.5.0 on macOS: S1 10 times, S2 0). Measured on 2026-12-16
# on macOS, 5 rounds each, a waiter started 0.5 s after the holder: from the release to the waiter's lock 0.51 s without -i,
# 0.16 to 0.19 s with 0.2, 0.03 to 0.05 s with 0.05, 0.006 to 0.012 s with 0.01; the waiter's CPU over 4.5 s of waiting was
# 0.00 s at 0.05 and 0.01 s at 0.01. 0.05 keeps the wait after a release under one vmq command's own time under the lock.
# zsh before 5.9 has no -i and keeps the one-second retry. The version is compared here and not with is-at-least: on Git Bash
# vmq-setup installs zsh's usr/bin and usr/lib/zsh only, without its function files, so is-at-least is missing there and zsh
# 5.9.2 kept the one-second retry (CI run 49977070219).
# Whether this zsh has zsystem flock -i: vmq_zsh_has_flock_interval <zsh version>, 0 for 5.9 and later
vmq_zsh_has_flock_interval() {
  local major=${${1%%.*}%%[^0-9]*} minor=${${${1#*.}%%.*}%%[^0-9]*}
  (( ${major:-0} > 5 || ( ${major:-0} == 5 && ${minor:-0} >= 9 ) ))
}
typeset -ga VMQ_LOCK_RETRY=()
vmq_zsh_has_flock_interval $ZSH_VERSION && VMQ_LOCK_RETRY=(-i 0.05)
typeset -g VMQ_LOCK_FD=
typeset -g VMQ_WSL1=0
[[ -r /proc/sys/kernel/osrelease && $(</proc/sys/kernel/osrelease) == *Microsoft* ]] && VMQ_WSL1=1
# After taking the lock, vmq_format_check runs. Exit codes: 0 locked, 1 not locked (WSL 1, the folder or lock file could not be
# made, or VMQ_LOCK_WAIT ran out), 3 not locked because the queue is in a newer format than this vmq knows.
vmq_lock() {
  local f="$VMQ_DIR/${VMQ_QFILE[lock]}"
  [[ -z $VMQ_QUEUE_HOST ]] || { print -u2 -r -- "vmq: this Mac uses the queue on $VMQ_QUEUE_HOST ($VMQ_QUEUE_HOST_FILE), so no queue is changed here"; return 1 }
  (( ! VMQ_WSL1 )) || { print -u2 "vmq: WSL 1 is not supported: its file locks do not keep other processes out. Convert the distribution to WSL 2 (in Windows: wsl --set-version <distribution> 2)"; return 1 }
  [[ -d $VMQ_DIR ]] || mkdir -p "$VMQ_DIR" || return 1
  [[ -e $f ]] || : >> "$f" || return 1
  VMQ_CHANGED=0
  zsystem flock -t $VMQ_LOCK_WAIT $VMQ_LOCK_RETRY -f VMQ_LOCK_FD "$f" || { VMQ_LOCK_FD=; print -u2 -r -- "vmq: could not get the lock in $VMQ_LOCK_WAIT s ($f)"; return 1 }
  vmq_format_check || { vmq_unlock; return 3 }
}

# The queue format this vmq reads and writes. Raise it when every vmq that writes the queue must apply a new rule, or when a
# line's meaning changes, and add that step to vmq_format_check. A line that an older vmq may drop (it keeps only the lines it
# knows) does not raise it.
# 0: vmq before 0.5.0 (no .format file). 1: vmq 0.5.0, the same turn file lines plus the vmq line, which older vmq drops on
# rewrite (so vmq status can tell a turn an older vmq wrote last).
VMQ_FORMAT=1
# Checks the queue format under the lock: vmq_format_check. $VMQ_DIR/.format holds one number; a missing file is format 0.
# The same number: 0. An older one: each step from that format up to VMQ_FORMAT runs, then .format gets VMQ_FORMAT, and 0.
# A newer one: nothing is written, the reason goes to stderr and the return is 1.
# vmq before 0.5.0 does not read .format, so this check holds between vmq 0.5.0 and later versions only.
vmq_format_check() {
  local f="$VMQ_DIR/${VMQ_QFILE[format]}" have=0
  if [[ -e $f ]]; then
    have=$(<$f) 2>/dev/null || { vmq_unreadable $f; return 1 }
    [[ $have == <-> ]] || { print -u2 -r -- "vmq: $f does not hold a format number ($have), so the queue was not changed"; return 1 }
  fi
  (( have == VMQ_FORMAT )) && return 0
  if (( have > VMQ_FORMAT )); then
    print -u2 -r -- "vmq: the queue $VMQ_DIR is in format $have, written by a newer vmq. This vmq ($VMQ_VERSION, $VMQ_ROOT) knows format $VMQ_FORMAT, so it did not read or change the queue. Restart this Claude Code session so it runs the installed vmq (claude plugin list shows the installed version)"
    return 1
  fi
  # Steps from an older format go here. Format 0 to 1 changes no turn file (the vmq line is written by the next rewrite), so it
  # only writes the number.
  print -r -- $VMQ_FORMAT >| $f || { print -u2 -r -- "vmq: could not write $f"; return 1 }
}
vmq_unlock() {
  [[ -n $VMQ_LOCK_FD ]] || return 0
  vmq_gen_mark
  zsystem flock -u $VMQ_LOCK_FD
  VMQ_LOCK_FD=
}

# Waking a waiting acquire or run. Before 0.5.2 a waiter slept 2 s between reads of the queue (set in the first commit,
# e0997a5, with no measurement), so the next owner took a released target 0 to 2 s after the release: 0.25 to 1.60 s in the
# 8 rounds of tests/wait.zsh on macOS. A shorter or longer sleep only moves that delay and changes how often each waiter takes
# the lock and runs ps. Instead, a vmq that wrote or removed a turn file under the lock (vmq_put, vmq_remove) raises the
# number in $VMQ_DIR/.gen when it releases the lock (vmq_gen_mark). A waiter keeps the number it saw under the lock
# (VMQ_GEN), reads the file every 0.1 s in the shell (zselect and $(<), no process started) and reads the queue when the
# number differs (vmq_wait_change): 0.01 to 0.11 s from the release in the same 8 rounds. A waiter used 0.01 to 0.02 s user
# and 0.02 to 0.03 s system CPU over 4 s of waiting, as with the 2 s sleep. Refreshing a turn (touch) frees no target and
# does not raise the number, so waiters do not wake each other.
# VMQ_RECHECK: changes no vmq command writes (a holding process ended, a lease or holdMax passed, a read failed) are seen by
# reading the queue again this many seconds after the last read, or earlier when another vmq reads the queue and removes an
# expired turn. It keeps the 2 s of the old sleep, which now bounds only those changes. A vmq before 0.5.2 does not raise the
# number, so its changes are also seen at that read.
typeset -g VMQ_CHANGED=0 VMQ_GEN=0 VMQ_GEN_NOW=0
VMQ_RECHECK=2
# The number in $VMQ_DIR/.gen → VMQ_GEN_NOW, 0 when the file is missing or holds no number. vmq_unlock calls this, so it
# leaves REPLY as it is: hold returns the targets in REPLY from inside { } always { vmq_unlock }.
vmq_gen_read() {
  local f="$VMQ_DIR/${VMQ_QFILE[gen]}"
  VMQ_GEN_NOW=0
  [[ -r $f ]] && VMQ_GEN_NOW=$(<$f) 2>/dev/null
  [[ $VMQ_GEN_NOW == <-> ]] || VMQ_GEN_NOW=0
}
# Under the lock: raises the number when this section changed a turn file, and keeps the number in VMQ_GEN. VMQ_GEN is the
# number in the file after this call, also when the write fails, so a waiter does not see a change that is not there.
vmq_gen_mark() {
  vmq_gen_read
  VMQ_GEN=$VMQ_GEN_NOW
  (( VMQ_CHANGED )) || return 0
  VMQ_CHANGED=0
  print -r -- $(( VMQ_GEN_NOW + 1 )) >| "$VMQ_DIR/${VMQ_QFILE[gen]}" 2>/dev/null && (( ++VMQ_GEN ))
  return 0
}
# Waits until the number differs from VMQ_GEN, the seconds pass or the deadline comes: vmq_wait_change <seconds> [deadline
# (epoch seconds, 0 for none)]. 0 when the number changed, 1 otherwise.
vmq_wait_change() {
  local end=$(( EPOCHREALTIME + $1 ))
  (( ${2:-0} > 0 && $2 < end )) && end=$2
  while (( EPOCHREALTIME < end )); do
    zselect -t 10
    vmq_gen_read
    (( VMQ_GEN_NOW != VMQ_GEN )) && return 0
  done
  return 1
}
# Ends the process from a signal trap whose action changes the queue (see above): vmq_on_signal <action> <exit code>
vmq_on_signal() { vmq_unlock; eval "$1"; exit $2 }

# Turn files of a target, oldest first: vmq_tickets <vm> → reply
vmq_tickets() { reply=("$VMQ_DIR/$1"/<->-*(N.on)) }
# The owner in a turn key (<sequence>-<owner>): vmq_key_owner <key> → REPLY
vmq_key_owner() { REPLY=${1#*-} }
# Seconds since the last activity of a turn file read by vmq_load: vmq_idle <file> → REPLY
vmq_idle() { REPLY=$(( EPOCHSECONDS - ${Q_mtime[$1]:-0} )) }
# Is the word in the space-separated list: vmq_has <list> <word>
vmq_has() { [[ " $1 " == *" $2 "* ]] }

# The reason a queue file could not be read: vmq_unreadable <file> [what]. The caller then writes nothing to the queue.
vmq_unreadable() { vmq_tell "vmq: could not read ${1}${2:+ ($2)}, so the queue was not changed. Check that file's permissions" }

# Reads the turn files into memory (under the lock): vmq_load. Every turn file of every target in the list, once each with
# $(<…) and zstat in this process, into Q_text and Q_mtime. Q_start is emptied, so the processes are read again
# (vmq_load_procs, or vmq_turn_proc_id one at a time). 1 when a file could not be read: the reason is on stderr and the caller writes
# nothing to the queue.
# Why: before 0.5.0 each line was read with sed and head (two processes a line, 32 processes for one vmq mine with three turns)
# and a failed read was an empty value. An empty procs line judged a live turn expired and removed it, an empty need line
# rewrote the turn as the oldest format, and an empty maker line skipped the refusal of the owner's other commands.
vmq_load() {
  local vm f s
  local -a st
  Q_text=() Q_mtime=() Q_start=()
  for vm in ${(ok)VMQ_HOST}; do
    vmq_tickets $vm
    for f in $reply; do
      s=$(<$f) 2>/dev/null || { vmq_unreadable $f; return 1 }
      vmq_lines_once $f "$s" || return 1
      zstat -A st +mtime -- $f 2>/dev/null || { vmq_unreadable $f "modification time"; return 1 }
      Q_text[$f]=$s Q_mtime[$f]=${st[1]}
    done
  done
}
# Whether each line name of VMQ_LINES occurs at most once in a turn file's text: vmq_lines_once <file> <text>. 1, with the
# reason on stderr once, when one repeats: a vmq before 0.5.4 wrote a value with a line break (vmq_one_line), and vmq_get would
# read the added line. vmq_load then fails, so the queue is not changed until the file is checked and removed (force-release
# reads the queue the same way).
vmq_lines_once() {
  local l n
  local -A seen
  for l in ${(f)2}; do
    n=${l%%=*}
    (( ${VMQ_LINES[(Ie)$n]} )) || continue
    (( ${+seen[$n]} )) && { vmq_tell "vmq: $1 has the line $n= twice (a vmq before 0.5.4 wrote a value with a line break), so the queue was not changed. Check that file and remove it"; return 1 }
    seen[$n]=1
  done
  return 0
}
# Reads the start of the processes the loaded turn files name (procs, chain and maker lines) and of this shell ($$) with one
# vmq_ps (after vmq_load): vmq_load_procs. 1 when the process list could not be read (the reason is on stderr).
# vmq release and force-release judge no process, so they read the files alone.
vmq_load_procs() {
  local f l
  local -a pids
  for f in ${(k)Q_text}; do
    for l in ${(f)Q_text[$f]}; do [[ $l == (procs|chain|maker)=* ]] && pids+=(${${=${l#*=}}%%@*}); done
  done
  vmq_ps $$ $pids
}

# A line of a turn file read by vmq_load: vmq_get <file> <name> → REPLY (the first such line's value). 1 when the file has no
# such line (REPLY empty), 2 when the file was not read under this lock (an error in the caller).
vmq_get() {
  local l
  REPLY=
  (( ${+Q_text[$1]} )) || { vmq_unreadable $1 "not read under this lock"; return 2 }
  for l in ${(f)Q_text[$1]}; do [[ $l == $2=* ]] && { REPLY=${l#*=}; return 0 }; done
  return 1
}

# Whether a value fits in one line of a turn file or the queue log: vmq_one_line <value>. 1 when it holds a control character.
# A turn file holds one name=value a line and vmq_get takes the first line of a name, so before 0.5.4 a label with a line break
# (acquire -l $'x\nheld=T1') wrote held=T1 into a waiting turn, and that owner's acquire said it held T1 while another owner did.
vmq_one_line() { [[ $1 != *[[:cntrl:]]* ]] }
# Writes the lines of a turn file and keeps them in memory: vmq_put <file> <line>… The modification time is now. 1, with
# nothing written, when a line holds a control character (vmq_one_line).
vmq_put() {
  local l
  for l in "${@[2,-1]}"; do
    vmq_one_line "$l" || { print -u2 -r -- "vmq: a line holds a control character, so $1 was not written: ${(q+)l}"; return 1 }
  done
  VMQ_CHANGED=1
  print -rl -- "${@[2,-1]}" >| $1 || return 1
  Q_text[$1]=${(F)@[2,-1]} Q_mtime[$1]=$EPOCHSECONDS
}
# Removes turn files and forgets the ones gone: vmq_remove <file>…
vmq_remove() {
  local f
  (( $# )) || return 0
  VMQ_CHANGED=1
  rm -f -- "$@"
  for f in "$@"; do [[ -e $f ]] || unset "Q_text[$f]" "Q_mtime[$f]"; done
}
# Writes the time (last activity) of turn files as now: vmq_touch_files <file>…
vmq_touch_files() {
  local f
  (( $# )) || return 0
  touch -- "$@"
  for f in "$@"; do Q_mtime[$f]=$EPOCHSECONDS; done
}

# The lines of a turn file, in this order
VMQ_LINES=(owner session label created need held active procs chain maker remote host vmq)
# Writes a turn file: vmq_write <file> <owner> <session> <label> <created> <need> [held] [active] [procs] [chain] [maker]
# register (bin/vmq) writes a request with it. A turn file that is there is written again with vmq_rewrite, which keeps the
# lines it is not given. remote and host are for a turn a client uses (lib/remote.zsh). Both add the vmq line with this copy's version.
# session is empty outside Claude Code. With VM_QUEUE_OWNER set the owner is a name, so session is what ties the turn to the
# session that made it (the mod reads it from vmq status --json to judge the turn against that session's state and project).
# chain is the `<PID>@<start time>` of the chain shell that holds this turn (vmq_chain_mark). A turn whose chain ended
# (vmq_chain_ended) is not handed even to the same owner's acquire or run (register in bin/vmq), and the same owner's reads do
# not write its time (vmq_sync).
vmq_write() {
  vmq_put $1 "owner=$2" ${3:+"session=$3"} "label=$4" "created=$5" "need=$6" ${7:+"held=$7"} ${8:+"active=$8"} ${9:+"procs=$9"} ${10:+"chain=${10}"} ${11:+"maker=${11}"} "vmq=$VMQ_VERSION"
}

# Writes a turn file read by vmq_load again with some lines changed: vmq_rewrite <file> <name>=<value>… Names are those of
# VMQ_LINES, and an empty value drops the line (owner, label, created and need stay, empty). The lines named in VMQ_LINES are
# written in that order, then the lines with other names as they were (lines a newer vmq added). 2 when the file was not read
# under this lock.
vmq_rewrite() {
  local f=$1 kv n l
  local -A v
  local -a out other
  shift
  (( ${+Q_text[$f]} )) || { vmq_unreadable $f "not read under this lock"; return 2 }
  for l in ${(f)Q_text[$f]}; do
    n=${l%%=*}
    if (( ${VMQ_LINES[(Ie)$n]} )); then (( ${+v[$n]} )) || v[$n]=${l#*=}; else other+=("$l"); fi
  done
  for kv in "$@" "vmq=$VMQ_VERSION"; do
    n=${kv%%=*}
    (( ${VMQ_LINES[(Ie)$n]} )) || { print -u2 -r -- "vmq_rewrite: no line $n in the turn file format"; return 1 }
    v[$n]=${kv#*=}
  done
  # owner, label, created and need are written even when empty, as vmq_write does
  for n in $VMQ_LINES; do [[ -n ${v[$n]:-} || $n == (owner|label|created|need) ]] && out+=("$n=${v[$n]:-}"); done
  vmq_put $f $out $other
}

# Reads the start of processes: vmq_ps <PID>… → Q_start[PID] = the start, or empty when there is no such process. 1 when the
# process list could not be read: the reason is on stderr and Q_start is not changed for those PIDs.
# macOS and Linux: one `ps -o pid=,lstart= -p <PID>,<PID>…` for all. Its exit code 1 with no output means none of them is a
# process; any other exit code (a signal ends it with 128 or more) or a line that is not `<PID> <start>` is a failure, so a ps
# that could not answer is never taken as "the process ended".
# The start is read with LC_ALL=C and TZ=UTC: `ps -o lstart=` prints in the caller's locale and time zone, so a writer and a
# reader with different LANG or TZ would take a live process as ended.
# Git Bash (OSTYPE cygwin or msys) has a ps without -o, so /proc/<PID>/stat is read in this process. Its start time (field 22)
# is set again when the process execs another program (CI run 46030706984: 304964 before `exec sleep`, 305037 after), which
# would take a script whose shell execs as ended. There the start is the process group and session (fields 5 and 6), which
# exec keeps: `g<group>s<session>`. A reused PID is taken as alive only when it also has that group and session, which is less
# certain than a start time. Fields 3 on follow the `(<command>) ` part, which can hold spaces. No /proc/<PID> means no such
# process; a /proc/<PID> whose stat cannot be read is a failure.
vmq_ps() {
  local p s out rc line
  local -a f pids=(${(u)${(M)@:#<->}})
  (( ${#pids} )) || return 0
  if [[ $OSTYPE == (cygwin|msys)* ]]; then
    for p in $pids; do
      if s=$(<"/proc/$p/stat") 2>/dev/null; then
        f=(${=${s##*\) }})
        [[ -n ${f[4]:-} ]] || { vmq_tell "vmq: could not read the group and session of process $p in /proc/$p/stat, so the queue was not changed"; return 1 }
        Q_start[$p]="g${f[3]}s${f[4]}"
      elif [[ -e /proc/$p ]]; then
        vmq_unreadable /proc/$p/stat; return 1
      else
        Q_start[$p]=
      fi
    done
    return 0
  fi
  out=$(LC_ALL=C TZ=UTC ps -o pid=,lstart= -p ${(j:,:)pids} 2>&1); rc=$?
  (( rc == 0 || (rc == 1 && ${#out} == 0) )) || { vmq_tell "vmq: ps could not list processes ${(j:,:)pids} (exit code $rc: ${${out%%$'\n'*}:-no output}), so the queue was not changed"; return 1 }
  local -A got
  for line in ${(f)out}; do
    f=(${=line})
    [[ ${f[1]} == <-> && ${#f} -ge 6 ]] || { vmq_tell "vmq: ps printed a line that is not <PID> <start> ($line), so the queue was not changed"; return 1 }
    got[${f[1]}]=${(j:_:)f[2,-1]}
  done
  for p in $pids; do Q_start[$p]=${got[$p]:-}; done
}

# A process judgement has two forms. vmq_turn_proc_id and vmq_turn_procs_alive answer from Q_start, which vmq_load_procs filled
# with one ps for the whole queue: every judgement under one lock sees the same processes. Q_start is emptied by vmq_load only, so
# outside that lock it can name a process that has ended. vmq_proc_id and vmq_procs_alive are for a caller outside the lock (a
# project's script, vmq_chain_mark): they read the processes again on every call, into a Q_start of their own (local, which the
# functions they call see), and leave the queue's Q_start as it was.
# Why two: in vmq 0.5.0 to 0.5.4 scripts called the first form, and a watcher that asked again after its process ended got "alive".

# A value naming one process, `<PID>@<start>`, from the processes read with the queue: vmq_turn_proc_id <PID> → REPLY. 1 when
# there is no such process, 2 when the process list could not be read (the reason is on stderr). The start is kept so a PID reused
# by another process after the first ended is not taken as alive. A PID Q_start does not have is read with vmq_ps.
vmq_turn_proc_id() {
  REPLY=
  [[ ${1:-} == <-> ]] || return 1
  (( ${+Q_start[$1]} )) || vmq_ps $1 || return 2
  [[ -n ${Q_start[$1]:-} ]] || return 1
  REPLY="$1@${Q_start[$1]}"
}
# The live processes among procs, from the processes read with the queue: vmq_turn_procs_alive <procs> → REPLY (the live ones,
# space-separated). 1 when none, 2 when the process list could not be read (REPLY is empty for both).
vmq_turn_procs_alive() {
  local p rc
  local -a out
  for p in ${=1}; do
    vmq_turn_proc_id ${p%%@*} && rc=0 || rc=$?
    (( rc == 2 )) && return 2
    [[ $REPLY == $p ]] && out+=($p)
  done
  REPLY="${out[*]}"
  (( ${#out} ))
}
# For scripts (README.md, "Functions for scripts"). The value naming one process, `<PID>@<start>` as vmq_chain_of prints it, read
# now: vmq_proc_id <PID> → REPLY. 1 when there is no such process, 2 when the process list could not be read (REPLY is empty for both).
vmq_proc_id() {
  local -A Q_start
  vmq_turn_proc_id "${1:-}"
}
# For scripts. The values whose process is alive now: vmq_procs_alive <value>… → REPLY (space-separated, in the order given). One
# argument may hold several values separated by spaces. 1 when none is alive, 2 when the process list could not be read (REPLY is
# empty for both). One ps for all of them.
vmq_procs_alive() {
  local -A Q_start
  local procs="${(j: :)@}"
  REPLY=
  vmq_ps ${${=procs}%%@*} || return 2
  vmq_turn_procs_alive "$procs"
}

# The targets in a candidate: vmq_members <candidate> → reply. Names joined with `+`.
vmq_members() { reply=(${(s:+:)1}) }
# All targets of several groups, without repeats: vmq_all_members <group>… → reply
vmq_all_members() {
  local g c out=()
  for g in "$@"; do for c in ${(s:,:)g}; do out+=(${(s:+:)c}); done; done
  reply=(${(u)out})
}

# Expands one group (comma-separated candidates) to a comma list: vmq_expand <group> → REPLY. 1 for an unknown name or role.
# @<role> is every target with that role (by name). A `+` candidate with a role expands, per Mac (by name), into the
# combinations filled with that Mac's targets. A candidate of names alone is taken as written.
vmq_expand() {
  local out=() x
  for x in ${(s:,:)1}; do
    if [[ $x == *+* ]]; then
      vmq_expand_joined $x || return 1
      out+=($reply)
    elif [[ $x == @* ]]; then
      vmq_role_members ${x#@}
      (( ${#reply} )) || { print -u2 -r -- "vmq: no target has that role: $x (target list $VMQ_REGISTRY)"; return 1 }
      out+=($reply)
    else
      [[ -n ${VMQ_HOST[$x]:-} ]] || { print -u2 -r -- "vmq: unknown target: $x (target list $VMQ_REGISTRY: ${(ok)VMQ_HOST})"; return 1 }
      out+=($x)
    fi
  done
  out=(${(u)out})
  (( ${#out} )) || { print -u2 -r -- "vmq: a group with no candidate: $1"; return 1 }
  REPLY=${(j:,:)out}
}
# Expands one `+` candidate: vmq_expand_joined <part+part…> → reply (the candidates). No target appears twice in one candidate.
vmq_expand_joined() {
  local parts=(${(s:+:)1}) p host combos next c m here v roles=0 hosts
  for p in $parts; do
    if [[ $p == @* ]]; then
      roles=1
      vmq_role_members ${p#@}
      (( ${#reply} )) || { print -u2 -r -- "vmq: no target has that role: $p (target list $VMQ_REGISTRY)"; return 1 }
    else
      [[ -n ${VMQ_HOST[$p]:-} ]] || { print -u2 -r -- "vmq: unknown target: $p (target list $VMQ_REGISTRY: ${(ok)VMQ_HOST})"; return 1 }
    fi
  done
  (( roles )) || { reply=($1); return 0 }
  hosts=(${(ou)${(v)VMQ_HOST}})
  local out=()
  for host in $hosts; do
    combos=("")
    for p in $parts; do
      if [[ $p == @* ]]; then vmq_role_members ${p#@}; m=($reply); else m=($p); fi
      here=()
      for v in $m; do [[ ${VMQ_HOST[$v]} == $host ]] && here+=($v); done
      next=()
      for c in "${combos[@]}"; do for v in $here; do vmq_has "${c//+/ }" $v || next+=(${c:+$c+}$v); done; done
      combos=($next)
    done
    out+=($combos)
  done
  (( ${#out} )) || { print -u2 -r -- "vmq: no candidate can be filled on one Mac: $1"; return 1 }
  reply=($out)
}

# Removes turns past VMQ_LEASE from their last activity (under the lock, after vmq_load). The judgement is per turn (key), by
# vmq_key_expiry. When the basis is holdMax (a holding process in one of the key's files is alive and VMQ_HOLD_MAX has not
# passed since the last control command or refresh), all the key's files are touched and kept. When the basis is lease and the
# elapsed seconds exceed VMQ_LEASE (every file of the key is past VMQ_LEASE), all the key's files are removed, and the log gets
# one line per target: `expired <target> <owner> (last activity N s ago[, …])` (bin/vmq ended reads this form).
# N is the seconds since the turn's last activity (the newest modification time of its files), the same on every line of a turn.
# Judging per file would leave some files of a multi-target turn behind, and Q_held would then name a target whose file is gone.
# Every turn is judged before anything is written, so a judgement that fails (1, the process list could not be read) writes
# nothing.
vmq_purge() {
  local vm f k why
  local -A kvms gone
  local -a keep drop
  for vm in ${(ok)VMQ_HOST}; do
    vmq_tickets $vm
    for f in $reply; do (( ${+Q_text[$f]} )) && kvms[${f:t}]+="${kvms[${f:t}]:+ }$vm"; done
  done
  for k in ${(ok)kvms}; do
    vmq_key_expiry $k ${=kvms[$k]}
    (( $? == 2 )) && return 1
    if [[ ${Q_exp[1]} == holdMax ]]; then
      for vm in ${=kvms[$k]}; do keep+=("$VMQ_DIR/$vm/$k"); done
      continue
    fi
    (( Q_exp[4] > VMQ_LEASE )) || continue
    why=; [[ -n ${Q_exp[3]} ]] && why=", process ${Q_exp[3]} is alive but the ${VMQ_HOLD_MAX} s limit since the last control command or refresh has passed"
    gone[$k]="${Q_exp[4]} s ago$why"
    for vm in ${=kvms[$k]}; do drop+=("$VMQ_DIR/$vm/$k"); done
  done
  vmq_touch_files $keep
  vmq_remove $drop
  for k in ${(ok)gone}; do
    vmq_key_owner $k
    for vm in ${=kvms[$k]}; do [[ -e $VMQ_DIR/$vm/$k ]] || vmq_log "expired $vm $REPLY (last activity ${gone[$k]})"; done
  done
}

# When and on what basis one turn file expires (after vmq_load): vmq_expiry <file> → Q_exp=(<basis> <seconds to expiry>
# <live processes> <seconds since the basis started>). The basis is holdMax (a holding process is alive and VMQ_HOLD_MAX has
# not passed since the last control command or refresh; seconds counted from active) or lease (otherwise; seconds counted from
# the last activity, the modification time). Live processes are reported even under lease (when the limit has passed).
# 2 when the file was not read or the process list could not be read.
# The per-turn judgement (vmq_key_expiry) calls this for each file.
vmq_expiry() {
  local f=$1 active= alive= rc
  vmq_get $f active; rc=$?
  (( rc == 2 )) && return 2
  (( rc == 0 )) && active=$REPLY
  vmq_get $f procs
  vmq_turn_procs_alive "$REPLY"; rc=$?
  (( rc == 2 )) && return 2
  (( rc == 0 )) && alive=$REPLY
  vmq_remote_alive $f && alive+="${alive:+ }$REPLY"
  if [[ -n $alive && $active == <-> ]] && (( EPOCHSECONDS - active <= VMQ_HOLD_MAX )); then
    Q_exp=(holdMax $(( VMQ_HOLD_MAX - EPOCHSECONDS + active )) "$alive" $(( EPOCHSECONDS - active )))
    return 0
  fi
  vmq_idle $f
  Q_exp=(lease $(( VMQ_LEASE - REPLY )) "$alive" $REPLY)
}

# When and on what basis one turn expires: vmq_key_expiry <key> <target>… → Q_exp (same form as vmq_expiry). The targets are
# those with a file of that key (Q_vms[key] after vmq_scan). When any file's basis is holdMax that file's judgement is used,
# otherwise the judgement of the file with the newest last activity: the turn is removed only when all its files are past
# VMQ_LEASE (vmq_purge), so the newest file decides the seconds left. 1 when there is no target, 2 when vmq_expiry failed.
# vmq_purge and vmq status (text and --json) share this one judgement, so every target line of a turn shows the same expiry.
vmq_key_expiry() {
  local k=$1 vm
  local -a best
  shift
  for vm in "$@"; do
    vmq_expiry "$VMQ_DIR/$vm/$k" || return 2
    [[ ${Q_exp[1]} == holdMax ]] && return 0
    if (( ! ${#best} )) || (( Q_exp[4] < best[4] )); then best=("${Q_exp[@]}"); fi
  done
  (( ${#best} )) || return 1
  Q_exp=("${best[@]}")
}

# Reads the queue (under the lock, after vmq_load and vmq_purge) into Q_vms, Q_file, Q_need and Q_held. A turn of the oldest
# format (no need line) is a request for one each of the targets with a file, and is held when it is first on all of them (the
# old rule). Reading writes it again in the current format. 1 when such a rewrite failed.
vmq_scan() {
  Q_vms=() Q_file=() Q_need=() Q_held=()
  local vm f k head m t0
  local -a old
  for vm in ${(ok)VMQ_HOST}; do
    vmq_tickets $vm
    for f in $reply; do
      (( ${+Q_text[$f]} )) || continue
      k=${f:t}
      Q_vms[$k]+="${Q_vms[$k]:+ }$vm"
      [[ -n ${Q_file[$k]:-} ]] || Q_file[$k]=$f
    done
  done
  for k in ${(k)Q_vms}; do
    vmq_get ${Q_file[$k]} need; Q_need[$k]=$REPLY
    vmq_get ${Q_file[$k]} held; Q_held[$k]=$REPLY
    [[ -n ${Q_need[$k]} ]] || old+=($k)
  done
  for k in $old; do
    Q_need[$k]=${Q_vms[$k]}
    head=1
    for vm in ${=Q_vms[$k]}; do vmq_tickets $vm; [[ ${reply[1]:t} == $k ]] || head=0; done
    (( head )) && Q_held[$k]=${Q_vms[$k]}
    # Rewriting is not activity, so the last activity time (modification time) is kept
    for vm in ${=Q_vms[$k]}; do
      f="$VMQ_DIR/$vm/$k"
      t0=${Q_mtime[$f]}
      vmq_rewrite $f need="${Q_need[$k]}" held="${Q_held[$k]}" || return 1
      strftime -s m '%Y%m%d%H%M.%S' $t0
      touch -t $m -- $f && Q_mtime[$f]=$t0
    done
  done
}

# Assigns turns to targets (under the lock, after vmq_scan). Result: Q_alloc[key] = the targets assigned, in group order;
# Q_busy[target] = the turn that holds it, is assigned it, or reserves it (`~<key>`). 1, with nothing assigned and the reason
# on stderr once, when two turns hold one target.
# Why: vmq writes held only for a target no other turn holds, so two holders mean a turn file was written another way. A vmq
# before 0.5.4 wrote a label with a line break as more lines, and acquire -l $'x\nheld=T1' made a waiting turn hold T1 while
# another turn held it; both owners' acquire said they held T1. Which of the two is right cannot be read from the files, so
# the queue is not changed until vmq force-release removes both or the wrong file is removed.
vmq_plan() {
  Q_alloc=() Q_busy=()
  local k vm g c pick picks ok free
  for k in ${(ok)Q_held}; do
    [[ -n ${Q_held[$k]} ]] || continue
    Q_alloc[$k]=${Q_held[$k]}
    for vm in ${=Q_held[$k]}; do
      [[ -n ${Q_busy[$vm]:-} ]] && { vmq_tell "vmq: the turns ${Q_busy[$vm]} and $k both hold $vm (files in $VMQ_DIR/$vm), so the queue was not changed. Check those files and remove the wrong one, or vmq force-release $vm (only when the user says so) removes both"; Q_alloc=() Q_busy=(); return 1 }
      Q_busy[$vm]=$k
    done
  done
  for k in ${(ok)Q_vms}; do
    [[ -n ${Q_held[$k]} ]] && continue
    picks=() ok=1
    for g in ${=Q_need[$k]}; do
      pick=
      for c in ${(s:,:)g}; do
        # Every target of the candidate must be free. A candidate with a target that has no turn file (removed by expiry) is not picked
        vmq_members $c; free=1
        for vm in $reply; do
          vmq_has "${Q_vms[$k]}" $vm && [[ -z ${Q_busy[$vm]:-} ]] && (( ! ${picks[(Ie)$vm]} )) || { free=0; break }
        done
        (( free )) && { pick=$c; break }
      done
      [[ -n $pick ]] || { ok=0; break }
      picks+=(${(s:+:)pick})
    done
    if (( ok )); then
      Q_alloc[$k]=${(j: :)picks}
      for vm in $picks; do Q_busy[$vm]=$k; done
    # A turn without a created time (a number) reserves nothing
    elif vmq_get ${Q_file[$k]} created && [[ $REPLY == <-> ]] && (( EPOCHSECONDS - REPLY > VMQ_STARVE )); then
      for vm in ${=Q_vms[$k]}; do [[ -n ${Q_busy[$vm]:-} ]] || Q_busy[$vm]="~$k"; done
    fi
  done
  return 0
}

# The owner's turn key (after vmq_scan): vmq_key <owner> → REPLY, empty when the owner has none.
vmq_key() { local k; REPLY=; for k in ${(k)Q_vms}; do [[ ${k#*-} == $1 ]] && { REPLY=$k; return 0 }; done }

# Takes an assigned turn (under the lock): writes held into the turn files of the assigned targets (the other lines, maker
# included, are kept) and removes the files of the candidates not assigned.
vmq_commit() {
  local k=$1 vm o l
  local -a drop
  [[ -n $k && -z ${Q_held[$k]:-} && -n ${Q_alloc[$k]:-} ]] || return 1
  vmq_get ${Q_file[$k]} owner; o=$REPLY
  vmq_get ${Q_file[$k]} label; l=$REPLY
  for vm in ${=Q_vms[$k]}; do
    if vmq_has "${Q_alloc[$k]}" $vm; then
      vmq_rewrite "$VMQ_DIR/$vm/$k" held="${Q_alloc[$k]}"
    else
      drop+=("$VMQ_DIR/$vm/$k")
    fi
  done
  vmq_remove $drop
  Q_held[$k]=${Q_alloc[$k]} Q_vms[$k]=${Q_alloc[$k]}
  Q_file[$k]="$VMQ_DIR/${Q_alloc[$k]%% *}/$k"
  vmq_log "held $o ${Q_alloc[$k]}${l:+ ($l)}"
}

# Settles the queue (under the lock): vmq_settle <owner>. Read (vmq_load, vmq_load_procs), expiry, read of the turns, assignment, then taking the
# owner's turn when assigned. Leaves the owner's key (or an empty value) in REPLY. 0, or 2 when the queue could not be read
# (a turn file or the process list) or two turns hold one target (vmq_plan); nothing was assigned then, and the reason is on
# stderr.
# This function does not write a turn's time because it is the caller's turn (vmq_touch does). The vmq_purge inside writes the
# modification time of any owner's turn whose holding process is alive within VMQ_HOLD_MAX, and vmq_commit rewrites the file of
# an assigned turn it takes (its modification time changes too).
vmq_settle() {
  local k
  vmq_load && vmq_load_procs || return 2
  vmq_purge || return 2
  vmq_scan || return 2
  vmq_plan || return 2
  vmq_key $1; k=$REPLY
  [[ -n $k ]] && vmq_commit $k
  REPLY=$k
  return 0
}

# Writes the time (last activity) of the key's turn files as now (under the lock, after vmq_settle): vmq_touch <key>.
# Does nothing for an empty key.
vmq_touch() {
  local k=${1:-} vm
  local -a files
  [[ -n $k ]] || return 0
  for vm in ${=Q_vms[$k]}; do files+=("$VMQ_DIR/$vm/$k"); done
  vmq_touch_files $files
}

# Is this a turn held by an ended chain (after vmq_scan): vmq_chain_ended <key>. 0 when the key exists, the turn is held, it
# has a chain line (vmq_chain_mark) and that chain process is not alive (vmq_turn_procs_alive); 1 otherwise; 2 when the process list
# could not be read. The chain's cleanup may still be stopping and restoring targets with that turn, so it is not handed even
# to the same owner's acquire or run (register in bin/vmq returns 4), and the same owner's reads do not write its time
# (vmq_sync).
vmq_chain_ended() {
  local k=${1:-} rc
  [[ -n $k && -n ${Q_held[$k]:-} ]] || return 1
  vmq_get ${Q_file[$k]} chain || return 1
  vmq_line_alive ${Q_file[$k]} "$REPLY"; rc=$?
  (( rc == 2 )) && return 2
  (( rc == 1 ))
}

# Checks a pinned turn (under the lock, after vmq_settle): vmq_ticket_ok <owner> <current key>. 0 when VM_QUEUE_TICKET is empty
# or unset, or equals the current key. Otherwise (or with no current turn) the pinned and current keys go to stderr and the
# return is 1, and the caller does nothing to that turn.
# VM_QUEUE_TICKET is a turn key (<10-digit sequence>-<owner>, as vmq ticket prints). vmq_require and vmq release judge per
# owner, so after a turn is removed by expiry or force-release and the same owner takes a new one, they would apply to the new
# turn. The earlier turn's cleanup passes its key in VM_QUEUE_TICKET so it never applies to the new turn.
# vmq_require, vmq_keepalive, vmq_chain_of, vmq_chain_mark, vmq release and vmq mine read it. bin/vmq unsets it for other commands.
vmq_ticket_ok() {
  [[ -z ${VM_QUEUE_TICKET:-} || $VM_QUEUE_TICKET == ${2:-} ]] && return 0
  print -u2 -r -- "vmq: refused because the turn in VM_QUEUE_TICKET is not this owner's current turn (nothing was done). owner $1, pinned key $VM_QUEUE_TICKET, current key ${2:-none}"
  return 1
}

# Settles the queue and refreshes the owner's turn (under the lock): vmq_sync <owner>. After vmq_settle, checks the pinned turn
# with vmq_ticket_ok and, when it matches, writes the time of the owner's turn files with vmq_touch. Leaves the owner's key
# (or an empty value) in REPLY. 0, 1 without writing when the check refuses, 2 when the queue could not be read (nothing was
# written; the reason is on stderr).
# A turn held by an ended chain (vmq_chain_ended) does not get its time written. Only what actually acts with the turn writes
# it: vmq_attach in vmq_require, vmq_chain_mark and a successful vmq_keepalive rewrite the turn file. So the same owner reading
# again and again with vmq mine, vmq_chain_of, acquire or run does not keep that turn from expiring VMQ_LEASE after its last
# activity, and a different owner waiting behind it gets it.
vmq_sync() {
  local k rc
  vmq_settle $1 || return 2
  k=$REPLY
  vmq_ticket_ok $1 "$k" || return 1
  vmq_chain_ended "$k"; rc=$?
  (( rc == 2 )) && return 2
  (( rc == 0 )) || vmq_touch "$k"
  REPLY=$k
  return 0
}

# Does the owner hold all these targets (after vmq_settle or vmq_sync): vmq_holds <owner> <target>… Leaves the owner's key (or
# an empty value) in REPLY.
vmq_holds() {
  local owner=$1 k vm; shift
  vmq_key $owner; k=$REPLY
  [[ -n $k && -n ${Q_held[$k]} ]] || return 1
  for vm in "$@"; do vmq_has "${Q_held[$k]}" $vm || return 1; done
}

# The keys of the turns that hold the target (after vmq_scan): vmq_holders <target> → reply, oldest first. More than one only
# when a turn file was written another way (vmq_plan refuses that queue, and vmq force-release removes them all).
vmq_holders() { local k; reply=(); for k in ${(ok)Q_held}; do vmq_has "${Q_held[$k]}" $1 && reply+=($k); done; return 0 }
# The key of the turn that holds the target (after vmq_scan): vmq_holder <target> → REPLY, empty when none holds it. The
# caller's reply is kept.
vmq_holder() { local -a reply; vmq_holders $1; REPLY=${reply[1]:-} }

# One line about the holder: vmq_holder_line <vm> → REPLY (after vmq_scan)
vmq_holder_line() {
  local k n=0 x f l o
  vmq_holder $1; k=$REPLY
  for x in ${(k)Q_vms}; do [[ -z ${Q_held[$x]} ]] && vmq_has "${Q_vms[$x]}" $1 && (( n++ )); done
  [[ -n $k ]] || { REPLY="none, waiting $n"; return 0 }
  # When the file of a target in held is gone (a turn left by an older per-file vmq_purge), read the turn's remaining file
  f="$VMQ_DIR/$1/$k"
  (( ${+Q_text[$f]} )) || f=${Q_file[$k]}
  vmq_get $f label; l=$REPLY
  vmq_key_owner $k; o=$REPLY
  vmq_idle $f
  REPLY="$o${l:+ ($l)}, last activity $REPLY s ago, waiting $n"
}

# Writes the time of a control command and the process that called it into a held turn (under the lock, after vmq_sync):
# vmq_attach <key> <PID>. Ended processes are dropped from procs. 2 when the process list could not be read (nothing written).
vmq_attach() {
  local k=$1 me vm procs= rc
  if vmq_remote_me; then
    vmq_remote_line ${Q_file[$k]}; me=$REPLY
    for vm in ${=Q_vms[$k]}; do vmq_rewrite "$VMQ_DIR/$vm/$k" active=$EPOCHSECONDS remote="$me" host=$VMQ_REMOTE; done
    return
  fi
  vmq_turn_proc_id $2; rc=$?
  (( rc == 2 )) && return 2
  (( rc == 0 )) || return 0
  me=$REPLY
  vmq_get ${Q_file[$k]} procs
  vmq_turn_procs_alive "$REPLY"; rc=$?
  (( rc == 2 )) && return 2
  (( rc == 0 )) && procs=$REPLY
  vmq_has "$procs" $me || procs="${procs:+$procs }$me"
  for vm in ${=Q_vms[$k]}; do vmq_rewrite "$VMQ_DIR/$vm/$k" active=$EPOCHSECONDS procs="$procs"; done
}

# Writes the chain that holds a held turn: vmq_chain_mark <PID of the chain shell> <target>… 0 when the owner holds the turn,
# otherwise 1 (also 1 when VM_QUEUE_TICKET differs from the current turn, vmq_ticket_ok, or the queue could not be read).
# A chain is a shell that takes a turn once, drives targets and ends; its cleanup releases the turn afterwards. Without this
# mark, the same owner's next chain could acquire before that cleanup released, get the same turn back ("already registered"),
# and the earlier chain's cleanup would stop and restore the next chain's targets. The mark is written while the chain is alive,
# so it applies from the moment the chain shell ends.
vmq_chain_mark() {
  [[ ${VM_QUEUE_INTERNAL:-} == 1 ]] && return 0
  [[ -n $VMQ_QUEUE_HOST ]] && { vmq_client_chain_mark "$@"; return }
  local pid=$1 owner vm k chain rc ok=0
  local -a line
  shift
  # For a client's chain (bin/vmq chain-mark) the process is the one the client read
  if vmq_remote_me; then
    chain=$REPLY
  else
    vmq_proc_id $pid; rc=$?
    (( rc == 1 )) && { print -u2 -r -- "vmq: no chain process $pid"; return 1 }
    (( rc == 0 )) || return 1
    chain=$REPLY
  fi
  vmq_owner_name || return 1; owner=$REPLY
  vmq_lock || return 1
  {
    if vmq_sync $owner && vmq_holds $owner "$@"; then
      ok=1 k=$REPLY
      [[ -n ${VMQ_REMOTE:-} ]] && { vmq_remote_line ${Q_file[$k]}; line=(remote="$REPLY" host=$VMQ_REMOTE) }
      for vm in ${=Q_vms[$k]}; do vmq_rewrite "$VMQ_DIR/$vm/$k" active=$EPOCHSECONDS chain=$chain $line; done
      vmq_log "chain $owner ${Q_vms[$k]} $chain"
    fi
  } always { vmq_unlock }
  (( ok ))
}
# The chain written in my held turn: vmq_chain_of <target>… → prints the `<PID>@<start time>` written (an empty line when none).
# 1 when there is no turn (also when VM_QUEUE_TICKET differs from the current turn, vmq_ticket_ok, or the queue could not be
# read). It is a read, so the time of a turn held by an ended chain is not written (vmq_sync).
vmq_chain_of() {
  [[ -n $VMQ_QUEUE_HOST ]] && { vmq_client_chain_of "$@"; return }
  local owner ok=0 out=
  vmq_owner_name || return 1; owner=$REPLY
  vmq_lock || return 1
  {
    vmq_sync $owner && vmq_holds $owner "$@" && { ok=1; vmq_get ${Q_file[$REPLY]} chain; out=$REPLY }
  } always { vmq_unlock }
  (( ok )) && print -r -- $out
}

# Called by a process that holds a turn while it waits long without control commands: vmq_keepalive. Only when this shell ($$)
# is written alive in procs of the turn this owner holds, active (last activity) is written as now and the return is 0;
# otherwise nothing changes. procs, chain and maker are kept. The only write to the turn files is vmq_rewrite on success. The
# vmq_settle before it runs even when refusing, and two functions in it change turn files: vmq_purge writes the time of every
# file of a turn judged holdMax, and vmq_commit takes an assigned waiting turn (held line, log "held"). So a refusal changes
# nothing by this function, but that turn's content or modification time changes in those two cases.
# A different owner (another session), or a process of the same owner not written in the turn by vmq_require, cannot extend
# someone else's turn.
# Call it every VMQ_KEEPALIVE seconds (1/6 of VM_QUEUE_HOLD_MAX, default 600), so five refreshes in a row must fail (the queue
# lock not obtained, say) before the limit is reached. When the calling process ends, the refreshes stop and the expiry rules
# above apply as they are.
# Exit codes: 0 refreshed. 1 this process holds no turn (expired, force-released, not taken, $$ not in procs, VM_QUEUE_TICKET
# differs, no owner) or may not drive targets (the queue is in a newer format than this vmq knows); the reason goes to stderr.
# 75 a passing failure: the queue lock was not obtained, or a turn file or the process list could not be read. The turn is
# unchanged and the next call refreshes again (75 is the same value as acquire's "waiting").
VMQ_KEEPALIVE=$(( VMQ_HOLD_MAX / 6 ))
vmq_keepalive() {
  [[ ${VM_QUEUE_INTERNAL:-} == 1 ]] && return 0
  [[ -n $VMQ_QUEUE_HOST ]] && { vmq_client_keepalive; return }
  local owner me vm k rc why=
  vmq_owner_name || return 1; owner=$REPLY
  vmq_lock; rc=$?
  (( rc == 3 )) && return 1
  (( rc == 0 )) || return 75
  {
    if ! vmq_settle $owner; then
      why=unreadable
    else
      k=$REPLY
      if ! vmq_ticket_ok $owner "$k"; then
        why=ticket
      elif [[ -z $k ]]; then
        why="owner $owner has no turn (it expired, was force-released or was never taken)"
      elif [[ -z ${Q_held[$k]:-} ]]; then
        why="turn ${k%%-*} of owner $owner is still waiting and holds no target"
      elif [[ -n ${VMQ_REMOTE:-} ]]; then
        # A client's process: it is in the turn when it has an entry, also an old one (it was cut off and is back)
        if vmq_remote_known ${Q_file[$k]}; then vmq_attach $k; else why="process ${VMQ_REMOTE_PROC:-?} of $VMQ_REMOTE is not in turn ${k%%-*} (vmq_require was not called from that shell)"; fi
      # vmq_load read this shell's start with the turn files' processes, so this reads no process list again
      elif ! vmq_turn_proc_id $$; then
        print -u2 -r -- "vmq: could not read the start time of this shell (pid $$)"
        why=unreadable
      else
        me=$REPLY
        vmq_get ${Q_file[$k]} procs
        vmq_turn_procs_alive "$REPLY"; rc=$?
        if (( rc == 2 )); then
          why=unreadable
        elif (( rc == 1 )) || ! vmq_has "$REPLY" $me; then
          why="this shell (pid $$) is not in procs of turn ${k%%-*} (vmq_require was not called from this shell)"
        else
          for vm in ${=Q_vms[$k]}; do vmq_rewrite "$VMQ_DIR/$vm/$k" active=$EPOCHSECONDS; done
        fi
      fi
    fi
  } always { vmq_unlock }
  [[ -z $why ]] && return 0
  # vmq_load or vmq_ps wrote the reason to stderr
  [[ $why == unreadable ]] && return 75
  # For ticket, vmq_ticket_ok already wrote the reason to stderr
  [[ $why == ticket ]] || print -u2 -r -- "vmq: activity not refreshed. $why"
  return 1
}

# Refreshes, and ends the script when it may not drive targets any more: vmq_keepalive_or_exit. When vmq_keepalive returns 1 it
# writes to stderr and exits 1; for 75 (a passing failure) it writes a warning and returns 0. This keeps a script from driving
# targets after losing its turn. A script that does not pass vmq_require on every control command (one that calls it once at
# the start, like a GUI script) calls this between long steps, more often than every VMQ_KEEPALIVE seconds. A script that
# passes vmq_require on every control command does not need it: its next command is refused.
# Call it from the script's top-level shell. Inside $(...), a pipe or ( ), exit ends only that subshell and the script goes on.
# In zsh $$ is the outer shell's PID in a subshell too, so the refresh itself still works.
vmq_keepalive_or_exit() {
  local code=0
  vmq_keepalive || code=$?
  (( code == 0 )) && return 0
  (( code == 75 )) && { print -u2 -r -- "vmq: the turn was not refreshed this time (lock not obtained or the queue could not be read). The turn is unchanged and the next call refreshes again"; return 0 }
  print -u2 -r -- "vmq: this script may not drive targets any more (the reason is above), so it exits with code 1 (pid $$)"
  exit 1
}

# A project's tool calls this before each control command: vmq_require <target>… When the owner holds the turn, the time and
# this shell process ($$) are written and the return is 0; otherwise the reason goes to stderr and the return is 1 (also when
# the queue could not be read: then nothing is written).
# While the written process lives the turn does not expire (see expiry above, limit VM_QUEUE_HOLD_MAX).
# When VM_QUEUE_TICKET differs from the current turn nothing is written and the return is 1 (vmq_ticket_ok). When it matches,
# vmq_attach writes even into a turn held by an ended chain, because the control commands of the cleanup that stops and
# restores targets with that turn must pass here.
# The calling tool's version is checked before the turn (vmq_tool_current above).
vmq_require() {
  [[ ${VM_QUEUE_INTERNAL:-} == 1 ]] && return 0
  local owner vm k ok=0
  # For a client's command (bin/vmq require) the client checked its tool
  [[ -n ${VMQ_REMOTE:-} ]] || vmq_tool_current || return 1
  [[ -n $VMQ_QUEUE_HOST ]] && { vmq_client_require "$@"; return }
  vmq_owner_name || return 1; owner=$REPLY
  vmq_lock || return 1
  {
    if ! vmq_sync $owner; then
      : # 1: VM_QUEUE_TICKET refused (vmq_ticket_ok wrote the reason). 2: the queue could not be read (vmq_load wrote the reason)
    elif vmq_holds $owner "$@"; then
      k=$REPLY
      vmq_attach $k $$ && ok=1
    else
      for vm in "$@"; do
        vmq_holds $owner $vm && continue
        vmq_holder_line $vm
        print -u2 -r -- "vmq: no turn for $vm (owner $owner). Holder now: $REPLY"
      done
      print -u2 -r -- "  take a turn first: ${${VMQ_REMOTE:+vmq}:-$VMQ_ROOT/bin/vmq} acquire [-l label] $* (state: vmq status)"
    fi
  } always { vmq_unlock }
  (( ok ))
}
