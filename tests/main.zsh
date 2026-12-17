#!/bin/zsh
# vmq-main session open and resume test: tests/main.zsh <vmq-main path> <test folder>.
# Uses a mock `claude` on PATH backed by <test folder>/agents.json.
#   1 cold start: opens a new background session with -n vmq-main and --permission-mode bypassPermissions, and gives claude --bg
#     the PATH without plugin bin folders (a session inherits it, and an older plugin bin of the caller would come first)
#   2 already live: exits 1 with details (or 0 silently with --if-absent) and does not call claude --bg
#   3 retired background sessions: resumes the latest ended background vmq-main in VMQ_DATA with only --bg --resume <uuid>.
#     A copy that --resume starts (the session still counted as running) is stopped and removed, and the resume is tried
#     again, 3 times at most
#   4 ineligible ended sessions (other folder or non-background): opens a new session instead of resuming them
#   5 untrusted folder refusal: exits 1 and prints the trust command naming VMQ_DATA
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

if [[ ${1:-} == agents && ${2:-} == --json ]]; then
  if [[ ${3:-} == --all ]]; then
    cat "$agents"
  else
    jq '[.[] | select(.pid != null)]' "$agents"
  fi
  exit 0
fi

if [[ ${1:-} == stop || ${1:-} == rm ]]; then
  if [[ $1 == stop ]]; then
    jq --arg id "$2" 'map(if .id == $id then .pid = null else . end)' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
  else
    jq --arg id "$2" 'map(select(.id != $id))' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
  fi
  print -r -- "$1 $2" >> "$VMQ_TEST_DIR/calls"
  exit 0
fi

if [[ ${1:-} == --bg ]]; then
  printf '%s\n' "$@" > "$last_call"
  print -r -- "$PATH" > "$VMQ_TEST_DIR/bg-path"
  if [[ ${MOCK_UNTRUSTED:-0} == 1 ]]; then
    print -u2 -- "Workspace not trusted. Run \`claude\` in $PWD once and accept the trust prompt, then retry."
    exit 1
  fi
  if [[ ${2:-} == --resume ]]; then
    local sid=${3:-} short=${3[1,8]}
    # The first MOCK_COPIES resumes start a copy deadbee<n>, as Claude Code does while it still counts the session as running
    local n=0 copy cwd
    [[ -f $VMQ_TEST_DIR/copies ]] && n=$(<"$VMQ_TEST_DIR/copies")
    if (( n < ${MOCK_COPIES:-0} )) || (( $# != 3 )); then
      (( ++n )); print -r -- $n > "$VMQ_TEST_DIR/copies"
      copy=deadbee$n cwd=$(native "${PWD:A}")
      print -u2 -- "note: session $short is already running in the background, so this started a copy as $copy. \`claude attach $short\` opens the original."
      jq --arg cwd "$cwd" --arg id $copy '. + [{id:$id,sessionId:"\($id)-0000-0000-0000-000000000000",name:"vmq-main",pid:9999,kind:"background",startedAt:999,status:"idle",cwd:$cwd}]' "$agents" > "$agents.tmp" && mv "$agents.tmp" "$agents"
      print -r -- $copy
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

# Plugin bin folders a calling session has on its PATH, one before and one after the others
plugin_path="$D/home/.claude/plugins/cache/vmq/vmq/0.4.4/bin:$PATH:$D/home/.claude/plugins/cache/other/other/1.0.0/bin/"
clean_path() { ! grep -q /plugins/cache/ "$D/bg-path" && [[ :$(<"$D/bg-path"): == *:$D/bin:* ]] }

# 1. Cold start
print -r -- '[]' > "$D/agents.json"
rm -f "$D/last-call"
out=$(PATH=$plugin_path "$M" 2>"$D/err"); rc=$?
check "1. cold start exits 0 and prints id" '(( rc == 0 )) && [[ $out == 11111111 ]]'
check "1. cold start passes -n vmq-main and bypassPermissions" 'grep -qx -- "-n" "$D/last-call" && grep -qx -- "vmq-main" "$D/last-call" && grep -qx -- "--permission-mode" "$D/last-call" && grep -qx -- "bypassPermissions" "$D/last-call"'
check "1. cold start adds one live session" '(( $(jq "length" "$D/agents.json") == 1 )) && (( $(jq ".[0].pid" "$D/agents.json") == 1001 ))'
check "1. claude --bg gets the PATH without the plugin bin folders" clean_path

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
out=$(PATH=$plugin_path "$M" --if-absent 2>"$D/err"); rc=$?
expected_call=$'--bg\n--resume\nbbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
check "3. resume exits 0 and prints only session id on stdout" '(( rc == 0 )) && [[ $out == bbbbbbbb ]] && [[ $out != *"note:"* ]]'
check "3. resume passes only --bg --resume <uuid> (no flags, no prompt)" '[[ $(<"$D/last-call") == $expected_call ]]'
check "3. resume wakes target in place without creating a new session" '(( $(jq "length" "$D/agents.json") == 4 )) && (( $(jq -r ".[] | select(.id == \"bbbbbbbb\") | .pid" "$D/agents.json") == 4242 ))'
check "3. resume gets the PATH without the plugin bin folders" clean_path

# 3b. The first resume starts a copy: the copy is stopped and removed, and the second try resumes in place
copies() { jq '[.[] | select(.id | startswith("deadbee"))] | length' "$D/agents.json" }
pid_b() { jq -r '.[] | select(.id == "bbbbbbbb") | .pid' "$D/agents.json" }
jq 'map(if .id == "bbbbbbbb" then .pid = null else . end)' "$D/agents.json" > "$D/agents.tmp" && mv "$D/agents.tmp" "$D/agents.json"
print -r -- 0 > "$D/copies"; : > "$D/calls"
out=$(MOCK_COPIES=1 "$M" 2>"$D/err"); rc=$?
check "3b. a copy from --resume is stopped and removed, and the second try resumes in place" '(( rc == 0 )) && [[ $out == bbbbbbbb ]] && (( $(copies) == 0 && $(pid_b) == 4242 )) && [[ $(<"$D/calls") == $'"'"'stop deadbee1\nrm deadbee1'"'"' ]] && grep -q "started a copy deadbee1 (try 1 of 3)" "$D/err"'

# 3c. Every resume starts a copy: three tries, each copy removed, then exit 1
jq 'map(if .id == "bbbbbbbb" then .pid = null else . end)' "$D/agents.json" > "$D/agents.tmp" && mv "$D/agents.tmp" "$D/agents.json"
print -r -- 0 > "$D/copies"; : > "$D/calls"
out=$(MOCK_COPIES=9 "$M" 2>"$D/err"); rc=$?
check "3c. copies on every try: exits 1 after 3 tries and leaves no copy" '(( rc == 1 && $(<"$D/copies") == 3 && $(copies) == 0 )) && [[ $(pid_b) == null ]] && grep -q "could not resume .* in 3 tries" "$D/err"'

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

print "$ok right, $bad wrong"
(( bad == 0 ))
