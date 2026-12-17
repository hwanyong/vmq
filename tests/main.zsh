#!/bin/zsh
# vmq-main session open and resume test: tests/main.zsh <vmq-main path> <test folder>.
# Uses a mock `claude` on PATH backed by <test folder>/agents.json.
#   1 cold start: opens a new background session with -n vmq-main and --permission-mode bypassPermissions
#   2 already live: exits 1 with details (or 0 silently with --if-absent) and does not call claude --bg
#   3 retired background sessions: resumes the latest ended background vmq-main in VMQ_DATA with only --bg --resume <uuid>
#   4 ineligible ended sessions (other folder or non-background): opens a new session instead of resuming them
#   5 untrusted folder refusal: exits 1 and prints the trust command naming VMQ_DATA
#   6 --restart: stops the live vmq-main, waits until its process has ended and resumes it in place; a live vmq-main that is
#     not a background session is not stopped
# The mock's claude stop sets the session's pid to null at once and ends its process (a sleep the test started) 1 s later, and
# its resume starts a copy while that process still runs, as Claude Code did on 2026-12-16.
set -u
M=${1:?vmq-main path}; D=${2:?test folder}
rm -rf "$D"; mkdir -p "$D/bin" "$D/data"
export PATH="$D/bin:$PATH"
export VMQ_DATA="$D/data"
export VMQ_TEST_DIR="$D"
ok=0 bad=0
check() { if eval "$2"; then print "right: $1"; (( ++ok )); else print "wrong: $1"; (( ++bad )); fi }

native() { if [[ $OSTYPE == (cygwin|msys)* ]]; then cygpath -w -- "$1"; else print -r -- "$1"; fi }
data_cwd=$(cd "$VMQ_DATA" && native "${PWD:A}")

cat > "$D/bin/claude" <<'EOF'
#!/bin/zsh
set -u
agents="$VMQ_TEST_DIR/agents.json"
last_call="$VMQ_TEST_DIR/last-call"
native() { if [[ $OSTYPE == (cygwin|msys)* ]]; then cygpath -w -- "$1"; else print -r -- "$1"; fi }

ops="$VMQ_TEST_DIR/ops"
# A process that is no child of this mock or the test, so it is reaped when it ends: orphan_sleep → its pid
orphan_sleep() { zsh -c 'sleep 300 >/dev/null 2>&1 & print $!' }

if [[ ${1:-} == stop ]]; then
  print -r -- "stop ${2:-}" >> "$ops"
  real=$(jq -r --arg id "${2:-}" '.[] | select(.id == $id) | .realPid // empty' "$agents")
  jq -e --arg id "${2:-}" 'any(.id == $id)' "$agents" >/dev/null || { print -u2 -- "no background session ${2:-}"; exit 1 }
  jq --arg id "${2:-}" 'map(if .id == $id then .pid = null else . end)' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
  [[ -n $real ]] && { (sleep 1; kill $real 2>/dev/null) >/dev/null 2>&1 & }
  exit 0
fi

if [[ ${1:-} == rm ]]; then
  print -r -- "rm ${2:-}" >> "$ops"
  jq --arg id "${2:-}" 'map(select(.id != $id))' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
  exit 0
fi

if [[ ${1:-} == agents && ${2:-} == --json ]]; then
  if [[ ${3:-} == --all ]]; then
    cat "$agents"
  else
    jq '[.[] | select(.pid != null)]' "$agents"
  fi
  exit 0
fi

if [[ ${1:-} == --bg ]]; then
  printf '%s\n' "$@" > "$last_call"
  if [[ ${MOCK_UNTRUSTED:-0} == 1 ]]; then
    print -u2 -- "Workspace not trusted. Run \`claude\` in $PWD once and accept the trust prompt, then retry."
    exit 1
  fi
  if [[ ${2:-} == --resume ]]; then
    local sid=${3:-} short=${3[1,8]}
    local real=$(jq -r --arg sid "$sid" '.[] | select(.sessionId == $sid) | .realPid // empty' "$agents")
    if [[ ${MOCK_FORCE_COPY:-0} == 1 ]] || (( $# != 3 )) || { [[ -n $real ]] && kill -0 $real 2>/dev/null }; then
      print -u2 -- "note: background session $short keeps its own saved options, so the flags you passed started a copy as deadbeef."
      local cwd=$(native "${PWD:A}") cp=$(orphan_sleep)
      jq --arg cwd "$cwd" --argjson cp $cp '. + [{id:"deadbeef",sessionId:"deadbeef-0000-0000-0000-000000000000",name:null,pid:$cp,realPid:$cp,kind:"background",startedAt:999,status:"idle",cwd:$cwd}]' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
      print -r -- "deadbeef"
      exit 0
    fi
    jq --arg sid "$sid" 'map(if .sessionId == $sid then .pid = 4242 | .status = "idle" else . end)' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
    print -u2 -- "note: woke session $short with its saved options (-n, --permission-mode)."
    print -r -- "$short"
    exit 0
  fi
  local cwd=$(native "${PWD:A}")
  jq --arg cwd "$cwd" '. + [{id:"11111111",sessionId:"11111111-2222-3333-4444-555555555555",name:"vmq-main",pid:1001,kind:"background",startedAt:100,status:"idle",cwd:$cwd}]' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
  print -r -- "11111111"
  exit 0
fi

print -u2 -- "unexpected claude args: $*"
exit 2
EOF
chmod +x "$D/bin/claude"

# 1. Cold start
print -r -- '[]' > "$D/agents.json"
rm -f "$D/last-call"
out=$("$M" 2>"$D/err"); rc=$?
check "1. cold start exits 0 and prints id" '(( rc == 0 )) && [[ $out == 11111111 ]]'
check "1. cold start passes -n vmq-main and bypassPermissions" 'grep -qx -- "-n" "$D/last-call" && grep -qx -- "vmq-main" "$D/last-call" && grep -qx -- "--permission-mode" "$D/last-call" && grep -qx -- "bypassPermissions" "$D/last-call"'
check "1. cold start adds one live session" '(( $(jq "length" "$D/agents.json") == 1 )) && (( $(jq ".[0].pid" "$D/agents.json") == 1001 ))'

# 2. Already live
rm -f "$D/last-call"
out=$("$M" 2>"$D/err"); rc=$?
check "2. live session without --if-absent exits 1 with details" '(( rc == 1 )) && grep -q "already open" "$D/err" && [[ ! -e "$D/last-call" ]]'
out=$("$M" --if-absent 2>"$D/err"); rc=$?
check "2. live session with --if-absent exits 0 silently" '(( rc == 0 )) && [[ -z $out ]] && [[ ! -s "$D/err" ]] && [[ ! -e "$D/last-call" ]]'

# 3. Retired background sessions: pick latest in VMQ_DATA, resume with no extra flags or prompt
# jq --arg quotes the folder, so a Windows path (D:\a\...) stays valid JSON
jq -n --arg cwd "$data_cwd" '[
  {id:"aaaaaaaa",sessionId:"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",name:"vmq-main",pid:null,kind:"background",startedAt:100,state:"done",cwd:$cwd},
  {id:"bbbbbbbb",sessionId:"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",name:"vmq-main",pid:null,kind:"background",startedAt:200,state:"done",cwd:$cwd},
  {id:"cccccccc",sessionId:"cccccccc-cccc-cccc-cccc-cccccccccccc",name:"vmq-main",pid:null,kind:"background",startedAt:300,state:"done",cwd:"/other/folder"},
  {id:"dddddddd",sessionId:"dddddddd-dddd-dddd-dddd-dddddddddddd",name:"vmq-main",pid:null,kind:"interactive",startedAt:400,state:"done",cwd:$cwd}
]' > "$D/agents.json"
rm -f "$D/last-call"
out=$("$M" --if-absent 2>"$D/err"); rc=$?
expected_call=$'--bg\n--resume\nbbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
check "3. resume exits 0 and prints only session id on stdout" '(( rc == 0 )) && [[ $out == bbbbbbbb ]] && [[ $out != *"note:"* ]]'
check "3. resume passes only --bg --resume <uuid> (no flags, no prompt)" '[[ $(<"$D/last-call") == $expected_call ]]'
check "3. resume wakes target in place without creating a new session" '(( $(jq "length" "$D/agents.json") == 4 )) && (( $(jq -r ".[] | select(.id == \"bbbbbbbb\") | .pid" "$D/agents.json") == 4242 ))'

# 3b. Copy fallback from claude --bg --resume is detected, and the copy is stopped and removed
jq 'map(if .id == "bbbbbbbb" then .pid = null else . end)' "$D/agents.json" > "$D/agents.tmp" && mv "$D/agents.tmp" "$D/agents.json"
rm -f "$D/ops"
out=$(MOCK_FORCE_COPY=1 "$M" 2>"$D/err"); rc=$?
check "3b. started-a-copy note from --resume is rejected" '(( rc == 1 )) && grep -q "could not resume" "$D/err"'
check "3b. the copy is stopped and removed" 'grep -qx "stop deadbeef" "$D/ops" && grep -qx "rm deadbeef" "$D/ops" && ! jq -e "any(.id == \"deadbeef\")" "$D/agents.json" >/dev/null && grep -q "was stopped and removed" "$D/err"'

# 4. Only ineligible ended sessions exist -> opens a new background session
jq -n --arg cwd "$data_cwd" '[
  {id:"cccccccc",sessionId:"cccccccc-cccc-cccc-cccc-cccccccccccc",name:"vmq-main",pid:null,kind:"background",startedAt:300,state:"done",cwd:"/other/folder"},
  {id:"dddddddd",sessionId:"dddddddd-dddd-dddd-dddd-dddddddddddd",name:"vmq-main",pid:null,kind:"interactive",startedAt:400,state:"done",cwd:$cwd}
]' > "$D/agents.json"
rm -f "$D/last-call"
out=$("$M" 2>"$D/err"); rc=$?
check "4. ineligible ended sessions cause fresh start" '(( rc == 0 )) && [[ $out == 11111111 ]] && ! grep -qx -- "--resume" "$D/last-call" && (( $(jq "length" "$D/agents.json") == 3 ))'

# 5. Untrusted folder failure
print -r -- '[]' > "$D/agents.json"
out=$(MOCK_UNTRUSTED=1 "$M" 2>"$D/err"); rc=$?
check "5. untrusted folder exits 1 and names VMQ_DATA" '(( rc == 1 )) && grep -q "does not trust $VMQ_DATA" "$D/err"'

# 6. --restart. The live session's process is a sleep this test starts outside its own children, so it is reaped when it ends
spid=$(zsh -c 'sleep 300 >/dev/null 2>&1 & print $!')
jq -n --arg cwd "$data_cwd" --argjson p $spid '[
  {id:"eeeeeeee",sessionId:"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee",name:"vmq-main",pid:$p,realPid:$p,kind:"background",startedAt:500,status:"idle",cwd:$cwd}
]' > "$D/agents.json"
rm -f "$D/last-call" "$D/ops"
out=$("$M" --restart 2>"$D/err"); rc=$?
expected_call=$'--bg\n--resume\neeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'
check "6. --restart exits 0 (got $rc) and resumes the same session in place" '(( rc == 0 )) && [[ $out == eeeeeeee && $(<"$D/last-call") == $expected_call ]] && (( $(jq "length" "$D/agents.json") == 1 ))'
check "6. --restart stopped it and waited until its process ended" 'grep -qx "stop eeeeeeee" "$D/ops" && ! kill -0 $spid 2>/dev/null'
kill $spid 2>/dev/null
jq -n --arg cwd "$data_cwd" '[{id:null,sessionId:"ffffffff-ffff-ffff-ffff-ffffffffffff",name:"vmq-main",pid:4343,kind:"interactive",startedAt:600,status:"idle",cwd:$cwd}]' > "$D/agents.json"
rm -f "$D/last-call" "$D/ops"
out=$("$M" --restart 2>"$D/err"); rc=$?
check "6. --restart with a live vmq-main that is not a background session exits 1 and stops nothing" '(( rc == 1 )) && grep -q "not a background session" "$D/err" && [[ ! -e "$D/ops" && ! -e "$D/last-call" ]]'

print "$ok right, $bad wrong"
(( bad == 0 ))
