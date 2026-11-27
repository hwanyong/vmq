# vmq: a control queue for VMs and devices shared by Claude Code sessions

[한국어](README.ko.md)

When several Claude Code sessions drive the same test VM, device or app window, one session's clicks, key presses or snapshot restores break another session's test. vmq is a queue for those targets: a session takes a turn on a target, drives it, and releases it. The scripts that drive a target call `vmq_require` before each control command, so a session without a turn is refused before anything happens.

The plugin has four parts:

| Part | Path | What it does |
|---|---|---|
| CLI | `bin/vmq` | `acquire`, `release`, `run`, `status`, ... On the Bash tool's PATH while the plugin is enabled |
| Shell library | `lib/vmq.zsh`, `lib/peek.zsh` | `vmq_require`, `vmq_keepalive`, `vmq_ssh`, `peek_allowed` and the others in "Functions for scripts" |
| Mod | `hooks/register.tsx` | The queue in the status line, a pane (`/vmq`) and toasts; starts and prompts the `vmq-main` session |
| Skill | `skills/queue/SKILL.md` | Tells every session the rules: take a turn before driving a shared target |

## Requirements

- macOS, Linux, Windows inside WSL2 (a Linux host), or native Windows with Git Bash (Git for Windows). WSL 1 is refused: its file locks do not keep other processes out (convert with `wsl --set-version <distribution> 2`)
- zsh, `jq`, and on Linux `procps` (`ps`, `pkill`). `nc` is used for `hosts.tsv` when present. You do not install these
  yourself: `vmq-setup` does it, and Claude runs it ("Setup")
- Claude Code with plugin hooks modules (mods) and plugin `bin/` on the Bash tool's PATH. Tested with 2.1.332

## Install

In Claude Code:

```
/plugin marketplace add hwanyong/vmq
/plugin install vmq@vmq
```

or from a shell:

```sh
claude plugin marketplace add hwanyong/vmq
claude plugin install vmq@vmq --scope user
```

## Setup

After installing, start a new Claude Code session. When something vmq needs is missing, the status line says `vmq: setup needed (…). Run /vmq-setup`. Run `/vmq-setup`, or ask Claude to set up vmq: the skill `vmq:queue` has Claude run `vmq-setup --check` and then `vmq-setup`, which installs only what is missing and prints each step.

| Host | What `vmq-setup` installs | What you may have to do |
|---|---|---|
| macOS | `jq` with Homebrew (zsh ships with macOS) | Install Homebrew if it is missing |
| Linux, WSL2 | `zsh`, `jq`, `procps` with the distribution's package manager | When sudo asks for a password, run the `sudo …` line it prints, typed after `!` in Claude Code |
| Windows with Git Bash | The MSYS2 `zsh` package and the DLLs it needs, checked against the SHA-256 in the MSYS2 package index, and the MSYS2 `jq` package (a native Windows `jq.exe` writes CRLF line ends), copied into Git's `usr` folder without replacing Git's files | When Git is installed for all users, accept the one administrator prompt (UAC) |
| Windows without Git Bash | Git for Windows with winget, for this user first (`bin/vmq-setup.ps1`, which Claude runs with its PowerShell tool), then the row above | Restart Claude Code so its Bash tool uses Git Bash |

Claude Code on Windows uses Git Bash for its Bash tool when Git for Windows is installed, and only a PowerShell tool when it is not ([setup docs](https://code.claude.com/docs/en/setup.md)). vmq runs in Git Bash.

The first time `vmq-main` opens, Claude Code must trust its working folder, the data folder. Trust is given by you at Claude Code's trust prompt, so Claude cannot give it. Run once in a terminal, accept the prompt, and quit:

```sh
cd "$(vmq paths | awk -F'\t' '$1 == "data" { print $2 }')" && claude
```

`vmq paths` prints the data folder (on macOS `~/Library/Application Support/vmq`). Until then, `vmq-main` does not open, and the mod shows that failure once, not in every session.

Then list the targets your sessions share ("Targets" below). Either ask Claude in words ("add my test VMs TestServer and TestClient on this Mac, roles server and client"), and the skill `vmq:queue` runs the commands for you, or run them yourself:

```sh
vmq init
vmq target add TestServer localhost server,myproject macOS
vmq target add TestClient localhost client,myproject macOS
vmq list
```

Until a target is listed, the status line says `vmq: no targets yet` and `vmq-main` is not started.

## Targets

The target list is `resources.tsv` in the data folder (`VMQ_REGISTRY`; `vmq paths` prints where it is). Change it with these commands, not by hand: they check the values, refuse a name that exists or that the queue's own files use (a name starting with `.`, or `log`), refuse to remove a target a turn holds or waits for, and log the change in the queue log.

| Command | What it does |
|---|---|
| `vmq init` | Creates the data folder and an empty target list when absent |
| `vmq target add <name> <mac> <roles> <os>` | Adds a target (creates the list when absent) |
| `vmq target remove <name>` | Removes a target no turn holds or waits for |
| `vmq list` | Lists the targets |

To change a target, remove it and add it again.

| Value | Rule | Example |
|---|---|---|
| name | Letters, digits, `. _ -`. Turns are kept under it, so keep it stable | `TestServer`, `Pixel8`, `MiniDesktop` |
| mac | SSH address of the Mac the target is on, or any name for this Mac (`localhost`). Targets with the same value are on the same Mac for `@server+@client` | `localhost`, `mac-mini.local` |
| roles | Words joined with `,`, or `-` for none. A role names targets that can do the same job: `vmq acquire @server` takes whichever is free first. A project name as a role lets a project's scripts pick theirs (`vmq_with_role myproject`) | `server,myproject` |
| os | Operating system inside the target: `macOS`, `Windows`, `Linux`, or `-` for none | `macOS` |

Asking in words works through the skill (`skills/queue/SKILL.md`, "Adding and removing targets"): Claude collects the four values, asks for what it cannot tell, runs `vmq target add` and shows `vmq list`.

A build slot is a target with no operating system. To let at most two builds run at once, add two slots with one role and run builds through the queue:

```sh
vmq target add Build1 localhost build -
vmq target add Build2 localhost build -
vmq run @build -- make
```

A simulator is a target of its own, separate from the desktop of the Mac it runs on. Work that drives it without a window (`xcrun simctl`: boot, install, launch, screenshot) takes only the simulator. Work that opens its window in Simulator.app also takes that Mac's desktop, because the window is drawn on a desktop other sessions may be driving. The operating system value has no iOS, so a simulator takes `-`:

```sh
vmq target add iPhone16 localhost simulator -
vmq acquire iPhone16                # simctl only
vmq acquire iPhone16+Desktop        # with the Simulator.app window
```

`hosts.tsv` (optional, same folder) lists more addresses for a Mac, tried in order, for a Mac reachable on a direct link and on the LAN. See `examples/hosts.tsv`.

## Settings

### Plugin option

Set at install (`claude plugin install vmq@vmq --config autoStartMain=false`), or later with `/plugin configure vmq@vmq`. Until it is set, the default applies.

| Option | Default | What it does |
|---|---|---|
| `autoStartMain` | on | When a session starts, the target list holds a target, and no live session named `vmq-main` exists, the mod opens one in the background with `bin/vmq-main --if-absent`. It runs in permission mode `bypassPermissions` and may run `vmq force-release` on turns whose holding process is gone (see "The vmq-main session"). Turn it off to open it yourself with `/vmq-main` |

While `autoStartMain` is on, stopping `vmq-main` lasts until the next session starts. To keep it closed, turn the option off.

### Environment variables

The CLI and library read these. For the mod, which runs `bin/vmq` from inside Claude Code, set them in the `env` of `~/.claude/settings.json`; for a project script, in its environment.

| Variable | Default | Meaning |
|---|---|---|
| `VMQ_DATA` | macOS `~/Library/Application Support/vmq`, Linux `$XDG_DATA_HOME/vmq` (`~/.local/share/vmq`) | Data folder: target list, queue, reservations |
| `VMQ_CACHE` | macOS `~/Library/Caches/vmq`, Linux `$XDG_CACHE_HOME/vmq` (`~/.cache/vmq`) | The mod's shared read cache |
| `VMQ_REGISTRY` | `$VMQ_DATA/resources.tsv` | Target list |
| `VMQ_HOSTS_FILE` | `$VMQ_DATA/hosts.tsv` | More SSH addresses per Mac |
| `VM_QUEUE_DIR` | `$VMQ_DATA/queue` | The queue. Keep it on a local disk: the lock is an fcntl file lock (`zsystem flock`), which vmq does not rely on over SMB or other network disks. Do not share the folder between Macs: a turn's holding process is looked up on the Mac that runs the command. Use `vmq connect` ("One queue for several Macs"). With this variable set, `vmq connect` has no effect |
| `VM_QUEUE_LEASE` | 1200 | Seconds a turn lives after its last activity |
| `VM_QUEUE_HOLD_MAX` | 3600 | Seconds a turn lives after its last control command while its holding process is alive |
| `VM_QUEUE_STARVE` | 1800 | Seconds after which a waiting turn reserves free targets among its candidates |
| `VM_QUEUE_OWNER` | `CLAUDE_CODE_SESSION_ID`, else `CODEX_THREAD_ID` | Owner name (letters, digits, `. _ -`). Give a subagent that drives a target on its own its own owner |
| `VM_QUEUE_LABEL` | none | Label of a turn, same as `-l` |
| `VM_QUEUE_TICKET` | none | Pins `vmq_require`, `vmq release` and the others to one turn key (`vmq ticket`) |
| `VM_QUEUE_INTERNAL` | none | `1` skips the check, for a tool that runs itself again on another Mac |
| `VMQ_LOCK_WAIT` | 120 | Seconds a command waits for the queue lock before it gives up (exit code 1). While waiting it tries again every 0.05 s on zsh 5.9 and later, every second on older zsh (`zsystem flock -i` came in 5.9) |
| `VMQ_SSH_RETRY_S` | 30 | Seconds `vmq_ssh` keeps retrying connections that end in the banner exchange |
| `VMQ_REQUIRED_REF` | `main` | Branch `.vmq-required` is read from ("Rules") |

## Commands

| Command | What it does |
|---|---|
| `vmq acquire [-w s] [-l label] <group>…` | Takes a turn, one candidate per group. Waits 90 s by default; exit 75 means still waiting (run it again) |
| `vmq release [<target>…]` | Releases my turn, or only those targets |
| `vmq run [-l label] [-k seconds] <group>… -- <command…>` | Takes a turn, runs the command with `VM_QUEUE_GRANTED` and `VM_QUEUE_RUN`, releases the turn it made or took over (also on TERM, INT, HUP). `-k` refreshes the turn for that many seconds while the command runs, for a command longer than `VM_QUEUE_HOLD_MAX` |
| `vmq status [--json] [<target>…]` | Holder and waiting owners per target |
| `vmq mine` · `vmq ticket` | The targets I hold · my turn key |
| `vmq ended <target>` | How my last turn on it ended: `released`, `expired` or `force-released`, the time, and who took it next |
| `vmq force-release <target>` | Removes the turn that holds it (every turn, when two hold it: see "Turn file values"). Only when the user says so, or `vmq-main` for a turn whose process is gone |
| `vmq list` · `vmq init` · `vmq target add` · `vmq target remove` | The target list ("Targets") |
| `vmq connect` · `vmq reservations` | Uses the queue of another Mac ("One queue for several Macs") · prints the reservation lines |
| `vmq paths [--json]` | Where this host keeps the data folder, target list, queue and cache, and the folder (`root`) and version of the vmq that ran |
| `vmq peek-check '<command line>'` | Whether a read may run without a turn |
| `/vmq` · `/vmq-main` | Opens the pane · opens the `vmq-main` session |
| `vmq-setup [--check]` · `/vmq-setup` | Checks and installs what vmq needs ("Setup") · asks Claude to run it |

A group is a target name, comma-separated candidates (`Server1,Server2`), a role (`@server`), or targets joined with `+` that are taken together (`Server2+Client2`). `@server+@client` takes a server and a client on the same Mac. Exit codes: 0 done, 1 refused or error, 2 usage, 75 waiting.

## Using it in a project script

Scripts that drive a target source the library and call `vmq_require` before each control command:

```zsh
source "${VMQ_HOME:-$(dirname "$(command -v vmq)")/..}/lib/vmq.zsh"
vmq_require TestServer || exit 1
# ... drive TestServer ...
```

`command -v vmq` works in a shell a Claude Code session started (the plugin's `bin/` is on its PATH). Elsewhere set `VMQ_HOME` to the plugin folder.

1. Call `vmq_require <target>…` for every target at the start, so a script is not refused halfway and does not leave a target half changed. While the script's process lives, its turn does not expire for `VM_QUEUE_HOLD_MAX` seconds after its last control command.
2. A step that waits long without control commands calls `vmq_keepalive` every 600 s. A script that calls `vmq_require` only at the start calls `vmq_keepalive_or_exit` between long steps, so it stops when its turn is lost.
3. Read commands that may run without a turn go through `source .../lib/peek.zsh` and `peek_allowed "<command line>"` before connecting.
4. A script that runs itself again on another Mac sets `VM_QUEUE_INTERNAL=1` there: the check already happened on this Mac, and the queue is on this Mac only.
5. `vmq_ssh <address> …` runs ssh with `VMQ_SSH_BASE` (BatchMode, ConnectTimeout 5, ServerAlive 15 × 4), the addresses in `hosts.tsv`, and retries on a banner exchange timeout.

### Functions for scripts

A project script may use the functions and variables in the two tables below. How each one returns its result and its exit codes stay as written here; when one has to change, the change is written in this section. Every other function and variable in `lib/vmq.zsh` and `lib/peek.zsh` is internal and can change or go away in any version without notice.

"stdout" means the function prints the result, so read it with `$(…)`. `REPLY` (one value) and `reply` (an array) mean the function sets that variable in the calling shell and prints nothing. Read them right after the call, because the next vmq function may overwrite them, also one that returns nothing. When a script needs a `REPLY` result inside `$(…)`, print it there: `id=$(vmq_proc_id $pid && print -r -- $REPLY)`. The exit code is then still the function's. On any exit code but 0 the reason is on stderr unless the table says otherwise.

| Function | What it does | Result | Exit codes |
|---|---|---|---|
| `vmq_require <target>…` | Checks that this owner holds the turn of every target, and writes the time and this shell (`$$`) into the turn | none | 0 held, 1 refused or the queue could not be read |
| `vmq_keepalive` | Writes the time into the turn this shell holds | none | 0 written, 1 this shell holds no turn, 75 a passing failure (queue lock not obtained, or the queue or process list not read): the turn is unchanged, call again |
| `vmq_keepalive_or_exit` | `vmq_keepalive`, and ends the script when the turn is lost. Call it from the top-level shell, not inside `$(…)` | none | 0 for 0 and 75 of `vmq_keepalive`; for 1 the script exits with 1 |
| `vmq_chain_mark <PID> <target>…` | Writes that process into the turn as its chain ("Ended chains" in "Rules") | none | 0 written, 1 no such process, no turn (nothing on stderr when this owner only holds no turn), or the queue or process list could not be read |
| `vmq_chain_of <target>…` | The chain written in the turn this owner holds, as `<PID>@<start time>` | stdout, an empty line when no chain is written | 0 this owner holds the turn, 1 it does not or the queue could not be read. When it only holds no turn, nothing is on stderr |
| `vmq_proc_id <PID>` | The value that names the process now running under that PID, `<PID>@<start time>`, the same form `vmq_chain_of` prints | `REPLY`, empty on 1 and 2 | 0 there is one, 1 there is none (nothing on stderr), 2 the process list could not be read |
| `vmq_procs_alive <value>…` | Which of these `<PID>@<start time>` values name a process that is alive now. One argument may hold several, separated by spaces | `REPLY`, the live ones separated by spaces, empty on 1 and 2 | 0 at least one is alive, 1 none is (nothing on stderr), 2 the process list could not be read |
| `vmq_owner` | This owner's name | stdout | 0, 1 no owner name or a name that is not accepted |
| `vmq_log <text>` | Adds one line to the queue log, with the time before it. The text does not start with an event name of the "Log" rule, because `vmq ended` reads those | none | 0 written, 1 the text holds a control character (a line break, a tab) or the log could not be written |
| `vmq_with_role <role>` | The targets with that role, one per line, by name | stdout, nothing when there is none | 0 always |
| `vmq_has <list> <word>` | Whether the word is in a list separated by spaces, such as `${VMQ_ROLES[$target]}` | none | 0 yes, 1 no (nothing on stderr) |
| `vmq_ssh <address> [<ssh option>…] [<command>…]` | Runs ssh to a Mac with the options of `vmq_ssh_opts`, and tries again when the connection ended in the banner exchange | the command's stdout | ssh's own: the remote command's, 255 for a connection failure |
| `vmq_ssh_opts <address>` | The ssh options for a Mac, for a command other than `vmq_ssh`: `vmq_ssh_opts $mac; scp "${reply[@]}" …` | `reply`, set on 1 too | 0, 1 no address in `hosts.tsv` answered (nothing on stderr; ssh with these options reports the failure) |
| `vmq_ssh_retry <log name> <function> [<argument>…]` | The retry of `vmq_ssh` for another command. It calls `<function> <argument>…` before every attempt, and that function sets `reply` to the whole command, which sends ssh's diagnostics to the file `$VMQ_SSH_ERR`: `-E "$VMQ_SSH_ERR"` for ssh, `-S "$VMQ_ROOT/bin/vmq-ssh-e"` for scp | the command's stdout | the command's, 255 also when the diagnostics file could not be made |
| `peek_allowed '<command line>'` (`lib/peek.zsh`) | Whether that read may run without a turn | none | 0 yes, 1 no |

With `VM_QUEUE_INTERNAL=1`, `vmq_require`, `vmq_keepalive`, `vmq_keepalive_or_exit` and `vmq_chain_mark` return 0 without reading the queue.

`vmq_proc_id` and `vmq_procs_alive` read the process list on every call, so ask again to learn whether a process has ended. Exit code 2 says nothing about the process: a script that ends processes or forgets them on 1 must not do so on 2. A read failure with the same reason is written to stderr once per shell.

| Variable | Value |
|---|---|
| `VMQ_HOST` | Associative array: target name to its Mac (the second column of `resources.tsv`), which is the address `vmq_ssh` takes |
| `VMQ_ROLES` | Associative array: target name to its roles, separated by spaces. Read it with `vmq_has` |
| `VMQ_SSH_BASE` | Array: the ssh options every connection shares, for ssh to a guest VM |
| `VMQ_SSH_ERR` | Set only while `vmq_ssh_retry` runs: the file ssh's diagnostics go to |
| `VMQ_KEEPALIVE` | Seconds between two `vmq_keepalive` calls, a sixth of `VM_QUEUE_HOLD_MAX` (600 by default) |
| `VMQ_ROOT` | The folder of the vmq that was read |

A script reads these variables and does not set them. The variables it may set are those in "Environment variables".

`vmq_proc_id` and `vmq_procs_alive` changed twice. Before 0.5.0 they printed the result. Since 0.5.0 they set `REPLY`, so `$(vmq_proc_id $pid)` is empty; that release did not say so here. In 0.5.0 to 0.5.4 they also answered from the process list read with the queue, so a second call in the same shell still reported a process that had ended as alive.

## Rules

| Item | Rule |
|---|---|
| Turn | Commands that change a target (start, stop, snapshot, restore, install, drive the screen, capture the screen, run tests) run only for the owner that holds its turn. The project tool calls `vmq_require <target>…` before each and exits 1 when refused |
| Request | One request per owner. Each group gets one target; the candidate free first is given; a `+` candidate is given when all its targets are free. All targets are taken at once, so nobody holds one and waits for another (no deadlock). To get more after taking, release and acquire together. While waiting, `acquire` with other groups changes the request under the same sequence number. A request belongs to the `acquire` or `run` that made it, changed it or took it over. While that command runs, another `acquire` or `run` of the same owner exits 1, whatever it asks for: it would be handed the same or changed targets, and a `run` releases its turn when it ends. An `acquire` or `run` that the run's command starts uses its turn (`VM_QUEUE_RUN`). Run commands that need targets at the same time under different owners (`VM_QUEUE_OWNER`). When that command ended without releasing (an `acquire -w` that timed out, an `acquire` ended by a signal, a `run` ended by KILL), the next `acquire` or `run` takes the request over, and a `run` releases it when it ends. A turn that `acquire` took is its caller's: later commands use it and do not release it |
| Assignment | Waiting turns are read in sequence order and each group gets a free candidate. A turn that cannot be filled is skipped, so later turns can use free targets. A turn waiting longer than `VM_QUEUE_STARVE` reserves the free targets among its candidates |
| Waiting | A waiting `acquire` or `run` reads the queue within about 0.1 s after another vmq command writes or removes a turn file (a release, a `run` that ends, a turn taken): that command raises the number in `$VM_QUEUE_DIR/.gen` when it releases the queue lock, and the waiting command reads that file every 0.1 s without starting a process. Changes no vmq command writes (a holding process ended, a turn expired, a failed read) are seen when it reads the queue again 2 s after its last read. Before 0.5.2 it read the queue every 2 s, so the next owner took a released target up to 2 s later. A vmq before 0.5.2 does not raise the number, so its changes are seen at the 2 s read |
| Expiry | A turn idle for `VM_QUEUE_LEASE` seconds is removed. On Windows (Git Bash) a process is told apart by its process group and session in place of its start time, because Cygwin sets the start time again on exec. `vmq_require` writes the calling shell's PID and start time into the turn; while that process lives the turn is kept, up to `VM_QUEUE_HOLD_MAX` seconds after its last control command or `vmq_keepalive`. Start times are read with `LC_ALL=C TZ=UTC`, so a reused PID is not taken as alive |
| Ended chains | A chain is a shell that takes a turn once, drives targets and ends; `vmq_chain_mark <pid> <target>…` writes it into the turn. A turn whose chain ended is not handed even to the same owner's next `acquire` until its cleanup releases it or it expires, so the cleanup never acts on the next chain's targets |
| Pinning | With `VM_QUEUE_TICKET=<key>`, `vmq_require`, `vmq_keepalive`, `vmq_chain_of`, `vmq_chain_mark`, `vmq release` and `vmq mine` act only on that turn, so a cleanup cannot act on a newer turn of the same owner |
| Tool version | When the calling script is in a git work tree whose `main` has `.vmq-required` (lines `<commit>\t<paths>\t<note>`), `vmq_require` refuses unless HEAD contains each commit or those paths equal `main`. An old work tree's tool then cannot drive targets without a fix that landed on `main`. When git itself fails (exit code other than 0 and 1), the command is run once more, and when it fails again `vmq_require` refuses with `git could not read` and git's stderr. Up to 0.5.5 such a failure refused a tool that had the commit, or let an old tool pass |
| Reads without a turn | `lib/peek.zsh` lists read commands and their argument rules. Chaining or writing syntax (`;`, `&`, `>`, `<`, backquotes, `$(`, newlines) and commands not listed are refused before connecting. Values read on a target another owner holds are that owner's state mid-work, not test evidence |
| Read failures | When a turn file or the process list (`ps`) cannot be read, vmq changes nothing in the queue and writes the reason to stderr once. A waiting `acquire` or `run` tries again after 2 s (exit 75 when its wait runs out), `vmq_keepalive` returns 75, other commands exit 1. Before 0.5.0 a failed read counted as an empty value, and an empty `procs` line removed a live turn as expired |
| Turn file values | A turn file holds one `name=value` a line, so a label (`-l`, `VM_QUEUE_LABEL`), `CLAUDE_CODE_SESSION_ID` and every other line take no control character (a line break, a tab): `acquire` and `run` exit 1 and write nothing. vmq prints labels and other values as written (`print -r`), backslashes included. A queue where two turns hold one target is a read failure (above) that names both turn files; `vmq force-release <target>` then removes every turn that holds it. A turn file with a line twice is a read failure that names the file, and the queue is read again once that file is removed. Before 0.5.4 a label with a line break wrote more lines (`acquire -l $'x\nheld=T1'` made a waiting turn hold T1 while another turn held it), a vmq before 0.5.0 wrote `\n` in a label as a line break, and `vmq status` turned `\u` into a NUL byte |
| Queue format | `$VM_QUEUE_DIR/.format` holds the queue's format number, 1 since 0.5.0 (a queue without it is format 0, and vmq 0.5.0 writes 1 into it). A vmq that knows a lower format than the file changes nothing and exits 1, naming both formats and asking for a session restart. Each turn file has a line `vmq=<version>` naming the vmq that last wrote it; `vmq status` marks a turn without it as last written by a vmq before 0.5.0 |
| Installed version | A Claude Code session keeps the plugin folder it started with on its PATH, so after `claude plugin update` its `vmq` is the older copy in the plugin cache. A vmq in `<config>/plugins/cache/` that is not the copy `installed_plugins.json` names (scope `user`) runs the installed one: `bin/vmq` and `bin/vmq-main` exec it with the same arguments, and `lib/vmq.zsh` reads the installed `lib/vmq.zsh`. Not with `VMQ_HOME` set, and not for a vmq outside the plugin cache (a git checkout). A vmq before 0.5.0 does not do this, so a session started on 0.4.x runs 0.4.x until it restarts |
| Log | `$VM_QUEUE_DIR/log` gets a line for `registered`, `changed`, `held`, `released`, `expired`, `force-released`, `chain`, `target-added` and `target-removed`. Tools read it through `vmq ended`, not directly |

## status --json

`vmq status --json [<target>…]` prints one JSON object after the same lock, expiry and assignment as `vmq status`. Programs read this, not the text output.

| Field | Value |
|---|---|
| `version` | Version of this JSON format, now 1 |
| `format` | The queue's format number (`.format`, "Rules") |
| `now` · `lease` · `holdMax` · `starve` | Time of the judgement (epoch seconds) and the limits in seconds |
| `owner` | The caller's owner, or `null` |
| `targets[]` | Per target: `name`, `host`, `roles[]`, `os` (`null` for `-`), `holder` (key or `null`), `assigned`, `reserved`, `waiting[]` |
| `requests[]` | Per turn with a file on the given targets: `key` (`<sequence>-<owner>`), `seq`, `owner`, `session` (the `CLAUDE_CODE_SESSION_ID` of the shell that registered the turn, `null` outside Claude Code), `isMine`, `label`, `need[]`, `targets[]`, `held[]`, `assigned[]`, `created`, `active`, `procs[]`, `alive[]`, `expiry`, `host` (the Mac the turn is used from, `null` for the queue's own), `vmq` (the version of the vmq that last wrote the turn, `null` before 0.5.0) |
| `expiry` | `basis` `holdMax` (a holding process is alive; expires `holdMax` seconds after `active`) or `lease` (expires `lease` seconds after the last activity); `seconds` left; `since` seconds since that start |

## Reservations

`reservations.tsv` in the data folder holds reservations and priorities. The `vmq` command does not read it; sessions read it before choosing a target, the mod judges turns against it, and `vmq-main` writes it. One line per reservation, seven tab-separated columns; lines starting with `#` and blank lines are skipped.

| Column | Value |
|---|---|
| 1 kind | `only`: only sessions under the project path hold or wait for these targets. `max`: sessions under the project path hold at most column 4 of these targets at once |
| 2 targets | Target names joined with `,` |
| 3 project path | Absolute. A session whose working folder is this path or below it belongs to the project |
| 4 number | The limit for `max`; `-` for `only` |
| 5 start · 6 end | UTC ISO 8601 (`2026-11-11T15:00Z`). `vmq-main` removes a line past its end |
| 7 reason | Who set it and when |

A turn registered outside Claude Code (no `CLAUDE_CODE_SESSION_ID`, such as `VM_QUEUE_OWNER=build-1` in a cron job) has no session, so it has no project and is not judged. A turn registered with `VM_QUEUE_OWNER` inside a Claude Code session belongs to that session through `session`.

## One queue for several Macs

Sessions on two Macs that drive the same targets must use one queue. With a queue on each Mac, both would give the same target at once. Keep the target list and the queue on one Mac (the queue Mac), and connect the others to it. On another Mac:

```sh
vmq connect 10.10.10.2 --name mini   # the queue Mac's ssh address, and a name for this Mac
vmq connect                          # shows which queue this Mac uses
vmq connect --off                    # back to a queue of its own
```

After that, `vmq` and `vmq_require`, `vmq_keepalive`, `vmq_chain_mark`, `vmq_chain_of` and `vmq_log` on that Mac run on the queue Mac over ssh, and `vmq run` runs its command here with the turn there. Scripts need no change. A command takes 0.2 to 0.5 s longer (measured on 2026-12-25 between two Macs).

- **Needs:** ssh from that Mac to the queue Mac without a prompt, and vmq 0.6.0 or later on both. `--bin <path>` names `bin/vmq` on the queue Mac when it is not the installed plugin. `vmq connect` refuses when the Mac has targets of its own.
- **Addresses:** the second column of the target list is used from every connected Mac, so write an address that works from each of them, not `localhost`.
- **No connection:** commands exit 1 and `vmq_require` refuses. No queue is made on this Mac. A waiting `acquire` or `run` tries again until its deadline. `vmq_keepalive` returns 75 until `VM_QUEUE_LEASE` seconds have passed since the queue Mac last accepted a `vmq_require` or `vmq_keepalive` from that shell, then 1, because another owner may have the target by then.
- **Holding process:** it is written into the turn as `<Mac name>:<PID>@<start time>`. While it lives, a watcher on its Mac reports it every 60 s, and once more when it ends. After 180 s without a report it no longer counts as alive, and the turn expires `VM_QUEUE_LEASE` seconds after the last one. A process that was only cut off may still run then: it must stop when `vmq_require` or `vmq_keepalive` refuses.
- **Owner:** `VM_QUEUE_OWNER` gets `.<Mac name>` added, so the same name on two Macs is two owners.
- **vmq-main and reservations** stay on the queue Mac. `vmq reservations` prints the reservation lines on any Mac.

Between two vmq versions the queue format stays 1, so sessions that hold a turn during the update keep it. A vmq before 0.6.0 on the queue Mac keeps the lines it does not know and judges such a turn by its last activity, which every report writes.

### Codex and other programs

vmq takes `CODEX_THREAD_ID` as the owner when neither `VM_QUEUE_OWNER` nor `CLAUDE_CODE_SESSION_ID` is set. For other programs, set `VM_QUEUE_OWNER`. Outside Claude Code `vmq` is not on PATH: call the plugin folder's `bin/vmq` (`root` in `vmq paths`). The Codex sandbox refuses what vmq needs (writing the queue folder and `ps`, or the network on a connected Mac), so vmq commands must run outside it. vmq does not change the sandbox.

## The mod

Every 30 s the mod reads `vmq status --json`, `claude agents --json --all` and `reservations.tsv`, and adds the session name, project and verdicts to each turn. It does not change the queue. The two commands' stdout is cached in `$VMQ_CACHE/status.json` for 25 s and shared by sessions, because `vmq status` holds the queue lock for about 2 s.

| Where | What |
|---|---|
| Status line | `vmq held <n> · waiting <n> · violations <n>`, plus `no process`, `expiring` and `ended reservations` counts when there are any |
| Pane (`/vmq`) | One row per turn: state, session, project, targets, operating system, expiry, verdicts; the label below. Violations red, no process yellow, expiring cyan |
| pane-grid cell | With [pane-grid](https://github.com/hwanyong/pane-grid) installed, `vmq` can be placed in a grid cell |
| Toast | New verdicts, for 8 s |

| Verdict | When |
|---|---|
| `violation` | An `only` line's targets held or waited for by a session outside its project, or a `max` line's limit passed (later turns in sequence order) |
| `dead` | Holds targets, no live holding process, basis `lease`, idle over 120 s, and the owning session (`session`, else the UUID in `owner`) is listed by `claude agents` and is neither busy nor waiting at a permission prompt. A turn whose session is not listed (Codex, another Mac) is not judged and expires by the lease |
| `expiring` | Holds targets, basis `lease`, 300 s or less left, not `dead` |

The first read after the mod loads only fills the list. After that, new verdicts show a toast, and in the session named `vmq-main` they are also sent to the model as a `[vmq]` prompt. That prompt holds only values the mod makes (verdict kind, sequence number): labels, session names and reservation reasons are written by other sessions and would otherwise reach `vmq-main`, which may run `vmq force-release`, as instructions.

## The vmq-main session

`vmq-main` is one background session that watches the queue. The queue works without it. It writes reservations, tells a project's main session about turns that break them, warns about turns about to expire, and force-releases turns whose holding process is gone. Its role is `VMQ-MAIN.md`, which the mod adds to the system prompt of the session named `vmq-main` on every request, so it survives `/clear` and compaction.

It opens automatically (`autoStartMain`), with `/vmq-main`, or with `vmq-main` in a shell. `bin/vmq-main` checks under a lock so sessions starting together open one, and when an ended background `vmq-main` already exists in `$VMQ_DATA` it resumes the latest one under the same id instead of opening a new one. It opens with name `vmq-main` (other sessions send to it by name), permission mode `bypassPermissions` (messages from sessions in another mode would wait for approval) and working folder `$VMQ_DATA`. If a second session gets the same name, the later one gets a warning in place of the role.

`vmq-main --restart` stops the live background `vmq-main` (`claude stop`), waits until its process has ended (at most 60 s), then resumes it under the same id. A session keeps the plugin version it started with, so run this after `claude plugin update` to make `vmq-main` run the installed version. Run it from a shell or another session: `vmq-main` running it on itself would end the process that resumes it. When a resume starts a copy under a new id anyway, `bin/vmq-main` stops and removes the copy (`claude stop`, `claude rm`) and exits 1.

When the data folder is not trusted yet, `claude --bg` refuses it and `bin/vmq-main` writes one stderr line with the folder and the command to run ("Setup"). The mod keeps the last such line in `$VMQ_CACHE/vmq-main-failed.txt` and shows a toast only when the line is new, so the same failure is not shown in every session.

## Tests

The tests make their own queue and target list under the folder you give.

```sh
zsh tests/peek.zsh                                        # read check: 18 reads pass, 33 commands refused
zsh tests/targets.zsh bin/vmq "$TMPDIR/vmq-t"              # vmq paths and the target list commands (23 checks)
zsh tests/main.zsh bin/vmq-main "$TMPDIR/vmq-m"           # vmq-main open, resume and --restart (15 checks)
zsh tests/lock.zsh bin/vmq "$TMPDIR/vmq-l"                 # the queue lock (4 checks)
zsh tests/stress.zsh bin/vmq "$TMPDIR/vmq-s" "$TMPDIR/vmq-s.out"   # 10 owners at once: at most 1 per target, 2 servers at once
zsh tests/pair.zsh bin/vmq "$TMPDIR/vmq-p"                 # server+client pairs on one Mac (16 checks)
zsh tests/keepalive.zsh bin/vmq "$TMPDIR/vmq-k"            # expiry with a live holding process (11 checks, about 70 s)
zsh tests/run-signal.zsh bin/vmq "$TMPDIR/vmq-r"           # vmq run ended by TERM, KILL, also while holding the queue lock (9 checks)
zsh tests/same-owner.zsh bin/vmq "$TMPDIR/vmq-o"           # one owner's commands at the same time (13 checks)
zsh tests/reads.zsh bin/vmq "$TMPDIR/vmq-d"                # processes started per command, read failures, queue format (19 checks; Git Bash skips checks 3 and 4, 12 checks)
zsh tests/handoff.zsh bin/vmq "$TMPDIR/vmq-h"              # hand-over to the installed version (11 checks, 12 on Git Bash)
zsh tests/wait.zsh bin/vmq "$TMPDIR/vmq-w"                 # a waiting acquire wakes on a queue change (6 checks, about 20 s)
zsh tests/values.zsh bin/vmq "$TMPDIR/vmq-v"               # labels and turn file lines other sessions write, print -r (25 checks)
zsh tests/scripts.zsh bin/vmq "$TMPDIR/vmq-f"            # the functions for scripts and their tables in the READMEs (36 checks; Git Bash skips check 3, 32 checks)
zsh tests/tool-version.zsh bin/vmq "$TMPDIR/vmq-tv"       # .vmq-required and git failures (35 checks)
```

Each exits 0 when every check is right. When you change the queue, also break the changed line in a copy and see the test fail before trusting it.

## License

MIT
