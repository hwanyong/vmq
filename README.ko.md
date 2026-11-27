# vmq: Claude Code 세션 여럿이 함께 다루는 VM · 장치의 제어 큐

[English](README.md)

Claude Code 세션 여럿이 같은 시험 VM · 장치 · 앱 창을 다루면 한 세션의 클릭 · 키 입력 · 스냅숏 되돌리기가 다른 세션의 시험을 깨뜨립니다. vmq 는 그런 대상의 큐입니다. 세션은 대상의 차례를 받고, 그 대상을 다루고, 차례를 놓습니다. 대상을 다루는 스크립트가 제어 명령마다 `vmq_require` 를 부르므로 차례가 없는 세션은 아무것도 하기 전에 거절됩니다.

plugin 은 네 부분으로 되어 있습니다.

| 부분 | 경로 | 하는 일 |
|---|---|---|
| CLI | `bin/vmq` | `acquire` · `release` · `run` · `status` 등. plugin 이 켜져 있는 동안 Bash 도구의 PATH 에 있습니다 |
| 셸 라이브러리 | `lib/vmq.zsh` · `lib/peek.zsh` | 프로젝트 스크립트가 쓰는 `vmq_require` · `vmq_keepalive` · `vmq_ssh` · `peek_allowed` 등(「스크립트용 함수」) |
| mod | `hooks/register.tsx` | 큐를 status line · pane(`/vmq`) · toast 에 보이고, 세션 `vmq-main` 을 열고 판정을 넘깁니다 |
| 스킬 | `skills/queue/SKILL.md` | 모든 세션에 규칙을 알립니다: 함께 쓰는 대상을 다루기 전에 차례를 받는다 |

## 요구 사항

- macOS, Linux, WSL2 안의 Windows(Linux 호스트), 또는 Git Bash(Git for Windows)가 있는 native Windows. WSL 1 은 거절합니다. 파일 잠금이 다른 프로세스를 막지 않기 때문입니다(`wsl --set-version <배포판> 2` 로 바꿉니다)
- zsh, `jq`, Linux 에서는 `procps`(`ps` · `pkill`). `hosts.tsv` 의 주소 확인에는 `nc` 가 있으면 씁니다. 이것들은 직접
  설치하지 않습니다. `vmq-setup` 이 설치하고 Claude 가 그것을 실행합니다(「설정」)
- plugin hooks 모듈(mod)과 plugin `bin/` 의 PATH 등록을 지원하는 Claude Code. 2.1.332 에서 시험했습니다

## 설치

Claude Code 안에서:

```
/plugin marketplace add hwanyong/vmq
/plugin install vmq@vmq
```

또는 셸에서:

```sh
claude plugin marketplace add hwanyong/vmq
claude plugin install vmq@vmq --scope user
```

## 설정

설치한 뒤 Claude Code 세션을 새로 엽니다. vmq 에 필요한 것이 빠져 있으면 status line 이 `vmq: setup needed (…). Run /vmq-setup` 을 보입니다. `/vmq-setup` 을 실행하거나 Claude 에게 vmq 설정을 요청합니다. 스킬 `vmq:queue` 에 따라 Claude 가 `vmq-setup --check` 와 `vmq-setup` 을 차례로 실행하고, `vmq-setup` 은 빠진 것만 설치하며 단계마다 찍습니다.

| 호스트 | `vmq-setup` 이 설치하는 것 | 사용자가 할 수도 있는 일 |
|---|---|---|
| macOS | Homebrew 로 `jq`(zsh 는 macOS 에 있습니다) | Homebrew 가 없으면 설치 |
| Linux · WSL2 | 배포판의 패키지 관리자로 `zsh` · `jq` · `procps` | sudo 가 암호를 물으면, 찍힌 `sudo …` 줄을 Claude Code 에서 `!` 뒤에 적어 실행 |
| Git Bash 가 있는 Windows | MSYS2 의 `zsh` 패키지와 그것이 쓰는 DLL(MSYS2 패키지 색인의 SHA-256 으로 검사), MSYS2 의 `jq` 패키지(native Windows `jq.exe` 는 줄 끝을 CRLF 로 냅니다)를 Git 의 `usr` 폴더에 복사. Git 의 파일은 바꾸지 않습니다 | Git 이 모든 사용자용으로 설치되어 있으면 관리자 권한 요청(UAC) 한 번을 승인 |
| Git Bash 가 없는 Windows | winget 으로 Git for Windows 를 이 사용자용으로 먼저 설치(`bin/vmq-setup.ps1`, Claude 가 PowerShell 도구로 실행)한 뒤 위 줄 | Bash 도구가 Git Bash 를 쓰도록 Claude Code 를 다시 시작 |

Windows 의 Claude Code 는 Git for Windows 가 있으면 Bash 도구에 Git Bash 를 쓰고, 없으면 PowerShell 도구만 씁니다([설치 문서](https://code.claude.com/docs/en/setup.md)). vmq 는 Git Bash 에서 돕니다.

`vmq-main` 을 처음 열 때 Claude Code 가 그 작업 폴더인 데이터 폴더를 신뢰해야 합니다. 신뢰는 Claude Code 의 신뢰 확인 화면에서 사용자가 주므로 Claude 가 대신 줄 수 없습니다. 터미널에서 한 번 실행해 확인을 승인하고 끝냅니다.

```sh
cd "$(vmq paths | awk -F'\t' '$1 == "data" { print $2 }')" && claude
```

`vmq paths` 가 데이터 폴더를 찍습니다(macOS 에서는 `~/Library/Application Support/vmq`). 그 전까지 `vmq-main` 은 열리지 않고, mod 는 그 실패를 세션마다가 아니라 한 번만 보입니다.

그다음 세션들이 함께 쓰는 대상을 등록합니다(아래 「대상」). Claude 에게 말로 요청하면(「이 Mac 의 시험 VM TestServer · TestClient 를 등록해 줘. 역할은 server · client」) 스킬 `vmq:queue` 가 명령을 실행합니다. 직접 실행해도 됩니다.

```sh
vmq init
vmq target add TestServer localhost server,myproject macOS
vmq target add TestClient localhost client,myproject macOS
vmq list
```

대상이 하나도 없는 동안 status line 은 `vmq: no targets yet` 을 보이고 `vmq-main` 은 열리지 않습니다.

## 대상

대상 목록은 데이터 폴더의 `resources.tsv`(`VMQ_REGISTRY`)입니다. 위치는 `vmq paths` 가 찍습니다. 파일을 직접 고치지 않고 아래 명령으로 바꿉니다. 명령은 값을 검사하고, 이미 있는 이름과 큐 자신의 파일이 쓰는 이름(`.` 으로 시작하는 이름, `log`)을 거절하고, 차례가 쥐거나 기다리는 대상은 지우지 않고, 바꾼 내용을 큐 로그에 적습니다.

| 명령 | 하는 일 |
|---|---|
| `vmq init` | 데이터 폴더와 빈 대상 목록을 만듭니다(없을 때만) |
| `vmq target add <이름> <mac> <역할> <운영체제>` | 대상을 더합니다(목록이 없으면 만듭니다) |
| `vmq target remove <이름>` | 쥐거나 기다리는 차례가 없는 대상을 지웁니다 |
| `vmq list` | 대상 목록을 찍습니다 |

대상을 바꾸려면 지운 뒤 새 값으로 다시 더합니다.

| 값 | 규칙 | 예 |
|---|---|---|
| 이름 | 영문 · 숫자 · `. _ -`. 차례가 이 이름 아래에 저장되므로 바꾸지 않습니다 | `TestServer` · `Pixel8` · `MiniDesktop` |
| mac | 그 대상이 있는 Mac 의 SSH 주소, 또는 이 Mac 을 가리키는 아무 이름(`localhost`). 값이 같은 대상은 `@server+@client` 에서 같은 Mac 으로 봅니다 | `localhost` · `mac-mini.local` |
| 역할 | `,` 로 이은 낱말, 없으면 `-`. 역할은 같은 일을 할 수 있는 대상들의 이름입니다: `vmq acquire @server` 는 그 가운데 먼저 비는 것을 줍니다. 프로젝트 이름을 역할로 붙이면 그 프로젝트의 스크립트가 자기 대상을 고릅니다(`vmq_with_role myproject`) | `server,myproject` |
| 운영체제 | 그 대상 안에서 도는 운영체제: `macOS` · `Windows` · `Linux`, 없으면 `-` | `macOS` |

말로 요청하는 방법은 스킬(`skills/queue/SKILL.md` 의 「Adding and removing targets」 절)이 처리합니다. Claude 가 네 가지 값을 모으고, 요청에서 알 수 없는 값은 사용자에게 묻고, `vmq target add` 를 실행한 뒤 `vmq list` 를 보입니다.

빌드 차례는 운영체제가 없는 대상입니다. 빌드를 동시에 두 개까지만 돌리려면 같은 역할의 차례 두 개를 더하고 빌드를 큐를 거쳐 실행합니다.

```sh
vmq target add Build1 localhost build -
vmq target add Build2 localhost build -
vmq run @build -- make
```

시뮬레이터는 그것이 도는 Mac 의 데스크톱과 별개인 대상입니다. 창 없이 다루는 작업(`xcrun simctl` 의 boot · install · launch · screenshot)은 시뮬레이터만 받습니다. Simulator.app 으로 창을 띄우는 작업은 그 Mac 의 데스크톱도 함께 받습니다. 그 창이 다른 세션이 다루고 있을 수 있는 데스크톱에 그려지기 때문입니다. 운영체제 값에 iOS 가 없으므로 시뮬레이터의 넷째 값은 `-` 입니다.

```sh
vmq target add iPhone16 localhost simulator -
vmq acquire iPhone16                # simctl 만
vmq acquire iPhone16+Desktop        # Simulator.app 창을 띄울 때
```

`hosts.tsv`(선택, 같은 폴더)는 Mac 하나의 주소를 여러 개 적어 앞부터 시도합니다. 직결 링크와 LAN 양쪽으로 접속되는 Mac 에 씁니다. 형식은 `examples/hosts.tsv` 입니다.

## 설정

### plugin 선택 사항

설치할 때 정하거나(`claude plugin install vmq@vmq --config autoStartMain=false`) 나중에 `/plugin configure vmq@vmq` 로 바꿉니다. 정하기 전에는 기본값이 적용됩니다.

| 선택 사항 | 기본값 | 하는 일 |
|---|---|---|
| `autoStartMain` | 켬 | 세션이 시작될 때 대상 목록에 대상이 있고 살아 있는 `vmq-main` 세션이 없으면 mod 가 `bin/vmq-main --if-absent` 로 background 세션을 엽니다. 그 세션은 권한 모드 `bypassPermissions` 로 돌고, 쥔 프로세스가 끝난 차례에 `vmq force-release` 를 실행할 수 있습니다(아래 「세션 vmq-main」). 끄면 `/vmq-main` 으로 직접 엽니다 |

`autoStartMain` 이 켜져 있으면 `vmq-main` 을 멈춰도 다음 세션이 시작될 때 다시 열립니다. 계속 닫아 두려면 이 선택 사항을 끕니다.

### 환경 변수

CLI 와 라이브러리가 읽습니다. Claude Code 안에서 `bin/vmq` 를 실행하는 mod 에는 `~/.claude/settings.json` 의 `env` 에, 프로젝트 스크립트에는 그 스크립트의 환경에 정합니다.

| 변수 | 기본값 | 뜻 |
|---|---|---|
| `VMQ_DATA` | macOS `~/Library/Application Support/vmq`, Linux `$XDG_DATA_HOME/vmq`(`~/.local/share/vmq`) | 데이터 폴더: 대상 목록 · 큐 · 예약 |
| `VMQ_CACHE` | macOS `~/Library/Caches/vmq`, Linux `$XDG_CACHE_HOME/vmq`(`~/.cache/vmq`) | mod 가 세션들과 함께 쓰는 읽기 캐시 |
| `VMQ_REGISTRY` | `$VMQ_DATA/resources.tsv` | 대상 목록 |
| `VMQ_HOSTS_FILE` | `$VMQ_DATA/hosts.tsv` | Mac 마다 더 시도할 SSH 주소 |
| `VM_QUEUE_DIR` | `$VMQ_DATA/queue` | 큐. 로컬 디스크에 둡니다. 잠금은 fcntl 파일 잠금(`zsystem flock`)이고, SMB 같은 네트워크 디스크에서 이 잠금이 지켜진다고 보지 않습니다. 차례를 쥔 프로세스는 명령을 실행한 Mac 에서 찾으므로 이 폴더를 여러 Mac 이 함께 쓰지 않습니다. 여러 Mac 에서는 `vmq connect` 를 씁니다(「여러 Mac 이 큐 하나를 쓰기」). 이 변수를 주면 `vmq connect` 는 적용되지 않습니다 |
| `VM_QUEUE_LEASE` | 1200 | 마지막 활동에서 차례가 유지되는 초 |
| `VM_QUEUE_HOLD_MAX` | 3600 | 쥔 프로세스가 살아 있을 때 마지막 제어 명령에서 차례가 유지되는 초 |
| `VM_QUEUE_STARVE` | 1800 | 기다리는 차례가 자기 후보 중 빈 대상을 맡아 두기 시작하는 초 |
| `VM_QUEUE_OWNER` | `CLAUDE_CODE_SESSION_ID`, 없으면 `CODEX_THREAD_ID` | 소유자 이름(영문 · 숫자 · `. _ -`). 따로 대상을 다루는 하위 에이전트에는 따로 줍니다 |
| `VM_QUEUE_LABEL` | 없음 | 차례의 설명. `-l` 과 같습니다 |
| `VM_QUEUE_TICKET` | 없음 | `vmq_require` · `vmq release` 등을 차례 키 하나(`vmq ticket`)에 고정합니다 |
| `VM_QUEUE_INTERNAL` | 없음 | `1` 이면 검사를 건너뜁니다. 다른 Mac 에서 자기를 다시 실행하는 도구가 씁니다 |
| `VMQ_LOCK_WAIT` | 120 | 명령이 큐 잠금을 기다리다 포기하는(종료 코드 1) 초. 기다리는 동안 zsh 5.9 이상에서는 0.05초마다, 그보다 낮은 zsh 에서는 1초마다 다시 시도합니다(`zsystem flock -i` 는 5.9 에 생겼습니다) |
| `VMQ_SSH_RETRY_S` | 30 | 배너 교환에서 끝난 연결을 `vmq_ssh` 가 다시 시도하는 초 |
| `VMQ_REQUIRED_REF` | `main` | `.vmq-required` 를 읽는 브랜치(「규칙」) |

## 명령

| 명령 | 하는 일 |
|---|---|
| `vmq acquire [-w 초] [-l 설명] <묶음>…` | 묶음마다 후보 하나를 받습니다. 기본 90초 기다리고, 종료 코드 75 는 아직 기다리는 중입니다(다시 실행합니다) |
| `vmq release [<대상>…]` | 내 차례를 놓습니다. 대상을 주면 그 대상만 놓습니다 |
| `vmq run [-l 설명] [-k 초] <묶음>… -- <명령…>` | 차례를 받아 `VM_QUEUE_GRANTED` · `VM_QUEUE_RUN` 과 함께 명령을 실행하고, 만들거나 넘겨받은 차례를 놓습니다(TERM · INT · HUP 에도 놓습니다). `-k` 는 명령이 실행되는 동안 그 초만큼 차례를 갱신합니다. `VM_QUEUE_HOLD_MAX` 보다 오래 걸리는 명령에 씁니다 |
| `vmq status [--json] [<대상>…]` | 대상마다 잡은 소유자와 기다리는 소유자 |
| `vmq mine` · `vmq ticket` | 내가 잡은 대상 · 내 차례 키 |
| `vmq ended <대상>` | 그 대상에서 내 마지막 차례가 끝난 사건(`released` · `expired` · `force-released`) · 시각 · 그 뒤 잡은 소유자 |
| `vmq force-release <대상>` | 그 대상을 잡은 차례를 지웁니다(두 차례가 잡았으면 둘 다 지웁니다. 「차례 파일의 값」 참고). 사용자가 지시할 때, 또는 쥔 프로세스가 끝난 차례에 `vmq-main` 이 씁니다 |
| `vmq list` · `vmq init` · `vmq target add` · `vmq target remove` | 대상 목록(「대상」) |
| `vmq connect` · `vmq reservations` | 다른 Mac 의 큐를 씁니다(「여러 Mac 이 큐 하나를 쓰기」) · 예약 줄을 출력합니다 |
| `vmq paths [--json]` | 이 호스트에서 데이터 폴더 · 대상 목록 · 큐 · 캐시가 있는 곳, 실행된 vmq 의 폴더(`root`)와 판 |
| `vmq peek-check '<명령 한 줄>'` | 차례 없이 실행해도 되는 읽기인지 판별합니다 |
| `/vmq` · `/vmq-main` | pane 을 엽니다 · `vmq-main` 세션을 엽니다 |
| `vmq-setup [--check]` · `/vmq-setup` | vmq 에 필요한 것을 확인하고 설치합니다(「설정」) · Claude 에게 그 실행을 요청합니다 |

묶음은 대상 이름, 쉼표로 적은 후보(`Server1,Server2`), 역할(`@server`), `+` 로 이어 함께 받는 대상(`Server2+Client2`) 가운데 하나입니다. `@server+@client` 는 같은 Mac 의 서버 · 클라이언트를 받습니다. 종료 코드: 0 완료, 1 거절 · 오류, 2 사용법, 75 기다리는 중.

## 프로젝트 스크립트에 붙이는 법

대상을 다루는 스크립트는 라이브러리를 source 하고 제어 명령마다 `vmq_require` 를 부릅니다.

```zsh
source "${VMQ_HOME:-$(dirname "$(command -v vmq)")/..}/lib/vmq.zsh"
vmq_require TestServer || exit 1
# ... TestServer 를 다룹니다 ...
```

`command -v vmq` 는 Claude Code 세션이 연 셸에서 됩니다(plugin 의 `bin/` 이 PATH 에 있습니다). 그 밖에서는 `VMQ_HOME` 에 plugin 폴더를 줍니다.

1. 시작할 때 쓸 대상 전부로 `vmq_require <대상>…` 를 부릅니다. 그러면 도중에 거절되어 대상이 반쯤 바뀐 채 남지 않습니다. 스크립트의 프로세스가 살아 있는 동안 그 차례는 마지막 제어 명령에서 `VM_QUEUE_HOLD_MAX` 초까지 만료되지 않습니다.
2. 제어 명령 없이 오래 기다리는 단계는 600초마다 `vmq_keepalive` 를 부릅니다. 시작에서 한 번만 `vmq_require` 를 부르는 스크립트는 긴 단계 사이에 `vmq_keepalive_or_exit` 를 불러, 차례를 잃으면 끝나게 합니다.
3. 차례 없이 실행할 읽기 명령은 접속하기 전에 `source .../lib/peek.zsh` 와 `peek_allowed "<명령 한 줄>"` 로 판별합니다.
4. 다른 Mac 에서 자기를 다시 실행하는 스크립트는 그 실행에 `VM_QUEUE_INTERNAL=1` 을 줍니다. 검사는 이 Mac 에서 이미 했고, 큐는 이 Mac 에만 있습니다.
5. `vmq_ssh <주소> …` 는 `VMQ_SSH_BASE`(BatchMode · ConnectTimeout 5 · ServerAlive 15 × 4)와 `hosts.tsv` 의 주소로 ssh 를 실행하고, 배너 교환 시간 초과는 새 연결로 다시 시도합니다.

### 스크립트용 함수

프로젝트 스크립트는 아래 두 표의 함수와 변수를 쓸 수 있습니다. 결과를 돌려주는 방법과 종료 코드는 여기 적은 대로 유지하고, 바꿔야 할 때는 이 절에 적습니다. `lib/vmq.zsh` 와 `lib/peek.zsh` 의 나머지 함수와 변수는 내부용이고, 어느 판에서든 예고 없이 바뀌거나 없어질 수 있습니다.

「stdout」 은 함수가 결과를 출력한다는 뜻이므로 `$(…)` 로 읽습니다. `REPLY`(값 하나)와 `reply`(배열)는 함수가 부른 셸의 그 변수에 결과를 넣고 아무것도 출력하지 않는다는 뜻입니다. 다음에 부르는 vmq 함수가, 결과가 없는 함수라도, 이 변수를 덮어쓸 수 있으므로 부른 직후에 읽습니다. `REPLY` 결과를 `$(…)` 안에서 받아야 하면 그 안에서 출력합니다: `id=$(vmq_proc_id $pid && print -r -- $REPLY)`. 이때도 종료 코드는 그 함수의 것입니다. 종료 코드가 0 이 아니면, 표에 따로 적지 않은 한 이유가 stderr 에 있습니다.

| 함수 | 하는 일 | 결과 | 종료 코드 |
|---|---|---|---|
| `vmq_require <대상>…` | 이 소유자가 그 대상 전부의 차례를 잡았는지 확인하고, 시각과 이 셸(`$$`)을 차례에 적습니다 | 없음 | 0 잡았음, 1 거절 또는 큐를 읽지 못함 |
| `vmq_keepalive` | 이 셸이 쥔 차례에 시각을 적습니다 | 없음 | 0 적었음, 1 이 셸이 쥔 차례가 없음, 75 일시 실패(큐 잠금을 얻지 못했거나 큐 · 프로세스 목록을 읽지 못함). 75 이면 차례는 그대로이므로 다시 부릅니다 |
| `vmq_keepalive_or_exit` | `vmq_keepalive` 를 부르고, 차례를 잃었으면 스크립트를 끝냅니다. `$(…)` 안이 아니라 맨 바깥 셸에서 부릅니다 | 없음 | `vmq_keepalive` 가 0 · 75 이면 0. 1 이면 스크립트가 종료 코드 1 로 끝남 |
| `vmq_chain_mark <PID> <대상>…` | 그 프로세스를 차례의 사슬로 적습니다(「규칙」 의 「끝난 사슬」) | 없음 | 0 적었음, 1 그 프로세스가 없음, 차례가 없음(차례가 없기만 하면 stderr 에 아무것도 없습니다), 또는 큐 · 프로세스 목록을 읽지 못함 |
| `vmq_chain_of <대상>…` | 이 소유자가 잡은 차례에 적힌 사슬. 형식은 `<PID>@<시작 시각>` | stdout. 적힌 사슬이 없으면 빈 줄 | 0 이 소유자가 차례를 잡았음, 1 잡지 않았거나 큐를 읽지 못함. 차례가 없기만 하면 stderr 에 아무것도 없습니다 |
| `vmq_proc_id <PID>` | 지금 그 PID 로 도는 프로세스를 가리키는 값 `<PID>@<시작 시각>`. `vmq_chain_of` 가 출력하는 것과 형식이 같습니다 | `REPLY`. 1 · 2 이면 빈 값 | 0 있음, 1 없음(stderr 에 아무것도 없음), 2 프로세스 목록을 읽지 못함 |
| `vmq_procs_alive <값>…` | `<PID>@<시작 시각>` 값 가운데 지금 살아 있는 프로세스의 것. 인자 하나에 여러 값을 공백으로 이어 적어도 됩니다 | `REPLY`. 살아 있는 것을 공백으로 이은 값, 1 · 2 이면 빈 값 | 0 하나 이상 살아 있음, 1 모두 없음(stderr 에 아무것도 없음), 2 프로세스 목록을 읽지 못함 |
| `vmq_owner` | 이 소유자의 이름 | stdout | 0, 1 소유자 이름이 없거나 받지 않는 이름 |
| `vmq_log <글>` | 큐 로그에 시각을 앞에 붙여 한 줄을 더합니다. `vmq ended` 가 「기록」 규칙의 사건 이름을 읽으므로, 글을 그 이름으로 시작하지 않습니다 | 없음 | 0 적었음, 1 글에 제어 문자(줄바꿈 · 탭)가 있거나 로그에 쓰지 못함 |
| `vmq_with_role <역할>` | 그 역할의 대상을 이름 순으로 한 줄에 하나씩 | stdout. 없으면 출력 없음 | 항상 0 |
| `vmq_has <목록> <낱말>` | `${VMQ_ROLES[$target]}` 처럼 공백으로 이은 목록에 그 낱말이 있는지 | 없음 | 0 있음, 1 없음(stderr 에 아무것도 없음) |
| `vmq_ssh <주소> [<ssh 선택 사항>…] [<명령>…]` | `vmq_ssh_opts` 의 선택 사항으로 Mac 에 ssh 를 실행하고, 배너 교환에서 끝난 연결은 다시 시도합니다 | 그 명령의 stdout | ssh 의 것: 원격 명령의 종료 코드, 연결 실패는 255 |
| `vmq_ssh_opts <주소>` | `vmq_ssh` 가 아닌 명령에 줄 Mac 의 ssh 선택 사항: `vmq_ssh_opts $mac; scp "${reply[@]}" …` | `reply`. 1 이어도 채웁니다 | 0, 1 `hosts.tsv` 의 주소가 모두 답하지 않음(stderr 에 아무것도 없음. 이 선택 사항으로 실행한 ssh 가 실패를 알립니다) |
| `vmq_ssh_retry <로그 이름> <함수> [<인자>…]` | `vmq_ssh` 의 다시 시도를 다른 명령에 씁니다. 시도마다 `<함수> <인자>…` 를 부르고, 그 함수는 실행할 명령 전체를 `reply` 에 넣습니다. 그 명령은 ssh 의 진단을 `$VMQ_SSH_ERR` 파일로 보냅니다: ssh 는 `-E "$VMQ_SSH_ERR"`, scp 는 `-S "$VMQ_ROOT/bin/vmq-ssh-e"` | 그 명령의 stdout | 그 명령의 종료 코드. 진단 파일을 만들지 못해도 255 |
| `peek_allowed '<명령 한 줄>'`(`lib/peek.zsh`) | 그 읽기를 차례 없이 실행해도 되는지 | 없음 | 0 됨, 1 안 됨 |

`VM_QUEUE_INTERNAL=1` 이면 `vmq_require` · `vmq_keepalive` · `vmq_keepalive_or_exit` · `vmq_chain_mark` 는 큐를 읽지 않고 0 을 돌려줍니다.

`vmq_proc_id` 와 `vmq_procs_alive` 는 부를 때마다 프로세스 목록을 읽으므로, 프로세스가 끝났는지 알려면 다시 부릅니다. 종료 코드 2 는 프로세스가 있는지 없는지를 말하지 않습니다. 1 일 때 프로세스를 끝내거나 목록에서 지우는 스크립트는 2 일 때 그렇게 하면 안 됩니다. 이유가 같은 읽기 실패는 셸마다 stderr 에 한 번만 적습니다.

| 변수 | 값 |
|---|---|
| `VMQ_HOST` | 연관 배열: 대상 이름마다 그 Mac(`resources.tsv` 의 둘째 칸). `vmq_ssh` 가 받는 주소입니다 |
| `VMQ_ROLES` | 연관 배열: 대상 이름마다 역할을 공백으로 이은 값. `vmq_has` 로 읽습니다 |
| `VMQ_SSH_BASE` | 배열: 모든 연결이 함께 쓰는 ssh 선택 사항. 게스트 VM 으로 가는 ssh 에 씁니다 |
| `VMQ_SSH_ERR` | `vmq_ssh_retry` 가 도는 동안에만 있습니다: ssh 의 진단을 받는 파일 |
| `VMQ_KEEPALIVE` | `vmq_keepalive` 를 부르는 간격(초). `VM_QUEUE_HOLD_MAX` 의 6분의 1(기본 600) |
| `VMQ_ROOT` | 읽은 vmq 의 폴더 |

스크립트는 이 변수를 읽기만 하고 바꾸지 않습니다. 스크립트가 정할 수 있는 변수는 「환경 변수」 에 있습니다.

`vmq_proc_id` 와 `vmq_procs_alive` 는 두 번 바뀌었습니다. 0.5.0 전에는 결과를 출력했습니다. 0.5.0 부터는 `REPLY` 에 넣으므로 `$(vmq_proc_id $pid)` 는 빈 값이고, 그 판을 낼 때 이 변경을 여기 적지 않았습니다. 0.5.0 에서 0.5.4 까지는 큐와 함께 읽어 둔 프로세스 목록으로 답하기도 해서, 같은 셸에서 다시 부르면 이미 끝난 프로세스를 살아 있다고 했습니다.

## 규칙

| 항목 | 규칙 |
|---|---|
| 차례 | 대상을 바꾸는 명령(켜기 · 끄기 · 스냅숏 · 되돌리기 · 설치 · 화면 조작 · 화면 캡처 · 시험 실행)은 그 대상의 차례를 잡은 소유자만 실행합니다. 프로젝트 도구가 명령마다 `vmq_require <대상>…` 를 부르고, 거절되면 종료 코드 1 로 끝납니다 |
| 요청 | 소유자마다 요청 하나입니다. 묶음마다 대상 하나를 받고, 후보 가운데 먼저 비는 것을 받고, `+` 로 이은 후보는 그 대상이 모두 빌 때 받습니다. 대상을 한꺼번에 받으므로 하나를 쥔 채 다른 것을 기다리는 일(교착)이 없습니다. 잡은 뒤 더 받으려면 놓고 함께 다시 받습니다. 기다리는 동안 다른 묶음으로 `acquire` 하면 같은 일련번호로 요청이 바뀝니다. 요청은 그것을 만들거나 바꾸거나 넘겨받은 `acquire` · `run` 하나에 속합니다. 그 명령이 실행 중이면 같은 소유자의 다른 `acquire` · `run` 은 무엇을 요청하든 종료 코드 1 로 끝납니다. 그렇게 하지 않으면 뒤의 명령이 같은 대상이나 바뀐 대상을 받고, `run` 은 끝날 때 차례를 놓기 때문입니다. 그 `run` 의 명령이 시작한 `acquire` · `run` 은 그 차례를 씁니다(`VM_QUEUE_RUN`). 대상이 필요한 명령을 동시에 돌리려면 소유자를 나눕니다(`VM_QUEUE_OWNER`). 그 명령이 차례를 놓지 않고 끝났으면(시간이 다 된 `acquire -w`, 신호로 끝난 `acquire`, KILL 로 끝난 `run`) 다음 `acquire` · `run` 이 요청을 넘겨받고, `run` 은 끝날 때 놓습니다. `acquire` 가 잡은 차례는 그것을 부른 쪽의 것이라 뒤의 명령은 쓰기만 하고 놓지 않습니다 |
| 배정 | 기다리는 차례를 일련번호 순으로 보며 묶음마다 빈 후보를 고릅니다. 채워지지 않는 차례는 건너뛰므로 뒤 차례가 빈 대상을 씁니다. `VM_QUEUE_STARVE` 보다 오래 기다린 차례는 자기 후보 중 빈 대상을 맡아 둡니다 |
| 기다림 | 기다리는 `acquire` · `run` 은 다른 vmq 명령이 차례 파일을 쓰거나 지운 뒤(놓기 · 끝난 `run` · 차례를 잡음) 약 0.1초 안에 큐를 다시 읽습니다. 그 명령이 큐 잠금을 놓을 때 `$VM_QUEUE_DIR/.gen` 의 번호를 올리고, 기다리는 명령은 프로세스를 시작하지 않고 그 파일을 0.1초마다 읽습니다. vmq 명령이 쓰지 않는 변화(쥔 프로세스가 끝남 · 차례의 만료 · 읽기 실패)는 마지막으로 읽은 지 2초 뒤 큐를 다시 읽을 때 봅니다. 0.5.2 전에는 2초마다 큐를 읽어서, 놓인 대상을 다음 소유자가 최대 2초 늦게 받았습니다. 0.5.2 전의 vmq 는 번호를 올리지 않으므로 그 변화는 2초마다 읽을 때 봅니다 |
| 만료 | `VM_QUEUE_LEASE` 초 동안 활동이 없는 차례는 지워집니다. Windows(Git Bash)에서는 Cygwin 이 exec 때 시작 시각을 새로 정하므로, 시작 시각 대신 프로세스 그룹과 세션 번호로 프로세스를 가립니다. `vmq_require` 는 부른 셸의 PID 와 시작 시각을 차례에 적고, 그 프로세스가 살아 있는 동안은 마지막 제어 명령 또는 `vmq_keepalive` 에서 `VM_QUEUE_HOLD_MAX` 초까지 차례를 지우지 않습니다. 시작 시각은 `LC_ALL=C TZ=UTC` 로 읽으므로 다시 쓰인 PID 를 살아 있는 것으로 보지 않습니다 |
| 끝난 사슬 | 사슬은 차례를 한 번 받아 대상을 다루고 끝나는 셸입니다. `vmq_chain_mark <pid> <대상>…` 가 그 셸을 차례에 적습니다. 사슬이 끝난 차례는 그 뒷정리가 놓거나 만료될 때까지 같은 소유자의 다음 `acquire` 에도 넘기지 않으므로, 뒷정리가 다음 사슬의 대상을 다루지 않습니다 |
| 차례 고정 | `VM_QUEUE_TICKET=<키>` 를 주면 `vmq_require` · `vmq_keepalive` · `vmq_chain_of` · `vmq_chain_mark` · `vmq release` · `vmq mine` 이 그 차례에만 동작하므로, 뒷정리가 같은 소유자의 새 차례에 적용되지 않습니다 |
| 도구의 판 | 부른 스크립트가 있는 git 작업 트리의 `main` 에 `.vmq-required`(줄 형식 `<커밋>\t<경로>\t<설명>`)가 있으면, HEAD 가 줄마다 그 커밋을 포함하거나 그 경로가 `main` 과 같을 때만 `vmq_require` 가 통과합니다. 오래된 작업 트리의 도구는 `main` 에 들어간 고침 없이 대상을 다루지 못합니다. git 명령이 실패하면(종료 코드가 0 · 1 이 아님) 한 번 더 실행하고, 다시 실패하면 `vmq_require` 가 `git could not read` 와 git 의 stderr 를 내고 거절합니다. 0.5.5 까지는 이런 실패로 커밋이 있는 도구를 거절하거나 오래된 도구를 통과시켰습니다 |
| 차례 없는 읽기 | `lib/peek.zsh` 가 읽기 명령과 인자 규칙을 갖습니다. 명령을 잇거나 파일에 쓰는 문법(`;` · `&` · `>` · `<` · 역따옴표 · `$(` · 줄바꿈)과 목록에 없는 명령은 접속하기 전에 거절합니다. 다른 소유자가 잡은 대상에서 읽은 값은 그 소유자가 다루는 도중의 상태이므로 시험 근거로 쓰지 않습니다 |
| 읽기 실패 | 차례 파일이나 프로세스 목록(`ps`)을 읽지 못하면 vmq 는 큐를 바꾸지 않고 이유를 stderr 에 한 번 적습니다. 기다리는 `acquire` · `run` 은 2초 뒤 다시 읽고(기다림이 다 되면 종료 코드 75), `vmq_keepalive` 는 75 를, 다른 명령은 1 을 돌려줍니다. 0.5.0 전에는 읽지 못한 값을 빈 값으로 보았고, 빈 `procs` 줄 때문에 살아 있는 차례를 만료로 지웠습니다 |
| 차례 파일의 값 | 차례 파일은 한 줄에 `이름=값` 하나이므로, 라벨(`-l` · `VM_QUEUE_LABEL`) · `CLAUDE_CODE_SESSION_ID` 와 다른 모든 줄에 제어 문자(줄바꿈 · 탭)를 받지 않습니다. `acquire` · `run` 은 아무것도 쓰지 않고 종료 코드 1 로 끝납니다. vmq 는 라벨과 다른 값을 적힌 그대로(`print -r`, 백슬래시 포함) 출력합니다. 두 차례가 한 대상을 잡은 큐는 위의 읽기 실패로 다루고 두 차례 파일을 적습니다. 그때 `vmq force-release <대상>` 은 그 대상을 잡은 차례를 모두 지웁니다. 같은 줄이 두 번 든 차례 파일도 읽기 실패로 다루고 그 파일을 적으며, 그 파일을 지우면 큐를 다시 읽습니다. 0.5.4 전에는 줄바꿈이 든 라벨이 줄을 더 썼고(`acquire -l $'x\nheld=T1'` 이 다른 차례가 잡은 T1 을 기다리는 차례도 잡은 것으로 만들었습니다), 0.5.0 전의 vmq 는 라벨의 `\n` 을 줄바꿈으로 썼으며, `vmq status` 는 `\u` 를 NUL 바이트로 바꿨습니다 |
| 큐 형식 | `$VM_QUEUE_DIR/.format` 에 큐의 형식 번호가 있습니다. 0.5.0 부터 1 입니다(없으면 형식 0 이고, vmq 0.5.0 이 1 을 적습니다). 파일의 형식보다 낮은 형식만 아는 vmq 는 큐를 바꾸지 않고 종료 코드 1 로 끝나며, 두 형식 번호와 세션을 다시 시작하라는 문장을 적습니다. 차례 파일마다 그 파일을 마지막에 쓴 vmq 의 판이 `vmq=<판>` 줄로 있고, `vmq status` 는 이 줄이 없는 차례에 0.5.0 전의 vmq 가 마지막에 썼다고 표시합니다 |
| 설치된 판 | Claude Code 세션은 시작할 때의 plugin 폴더를 PATH 에 두므로, `claude plugin update` 뒤에도 그 세션의 `vmq` 는 plugin 캐시의 옛 사본입니다. `<설정 폴더>/plugins/cache/` 아래의 vmq 가 `installed_plugins.json`(scope `user`)이 가리키는 사본이 아니면 설치된 사본을 실행합니다. `bin/vmq` · `bin/vmq-main` 은 같은 인자로 그것을 exec 하고, `lib/vmq.zsh` 는 설치된 `lib/vmq.zsh` 를 읽습니다. `VMQ_HOME` 이 있거나 vmq 가 plugin 캐시 밖(git checkout)에 있으면 하지 않습니다. 0.5.0 전의 vmq 에는 이 단계가 없으므로, 0.4.x 로 시작한 세션은 다시 시작할 때까지 0.4.x 를 실행합니다 |
| 기록 | `$VM_QUEUE_DIR/log` 에 `registered` · `changed` · `held` · `released` · `expired` · `force-released` · `chain` · `target-added` · `target-removed` 를 한 줄씩 적습니다. 도구는 이 파일을 직접 읽지 않고 `vmq ended` 로 읽습니다 |

## status --json

`vmq status --json [<대상>…]` 은 `vmq status` 와 같은 잠금 · 만료 · 배정을 거친 뒤 JSON 객체 한 개를 찍습니다. 프로그램은 문장 출력이 아니라 이것을 읽습니다.

| 필드 | 값 |
|---|---|
| `version` | 이 JSON 형식의 판. 지금 1 |
| `format` | 큐의 형식 번호(`.format`, 「규칙」) |
| `now` · `lease` · `holdMax` · `starve` | 판정한 시각(epoch 초)과 상한(초) |
| `owner` | 부른 쪽의 소유자, 없으면 `null` |
| `targets[]` | 대상마다 `name` · `host` · `roles[]` · `os`(`-` 이면 `null`) · `holder`(키 또는 `null`) · `assigned` · `reserved` · `waiting[]` |
| `requests[]` | 준 대상에 파일이 있는 차례마다 `key`(`<일련번호>-<소유자>`) · `seq` · `owner` · `session`(차례를 등록한 셸의 `CLAUDE_CODE_SESSION_ID`, Claude Code 밖이면 `null`) · `isMine` · `label` · `need[]` · `targets[]` · `held[]` · `assigned[]` · `created` · `active` · `procs[]` · `alive[]` · `expiry` · `host`(그 차례를 쓰는 Mac, 큐가 있는 Mac 이면 `null`) · `vmq`(그 차례를 마지막에 쓴 vmq 의 판, 0.5.0 전이면 `null`) |
| `expiry` | `basis` 가 `holdMax`(쥔 프로세스가 살아 있어 `active` 에서 `holdMax` 초에 만료) 또는 `lease`(마지막 활동에서 `lease` 초에 만료), `seconds` 는 남은 초, `since` 는 그 기준에서 지난 초 |

## 예약

데이터 폴더의 `reservations.tsv` 에 예약 · 우선순위를 둡니다. `vmq` 명령은 이 파일을 읽지 않습니다. 각 세션이 대상을 고르기 전에 읽고, mod 가 차례를 이 파일과 대조하고, `vmq-main` 이 적습니다. 줄마다 탭으로 나눈 일곱 칸이고 `#` 으로 시작하는 줄과 빈 줄은 읽지 않습니다.

| 칸 | 값 |
|---|---|
| 1 종류 | `only`: 그 대상은 프로젝트 경로 아래 세션만 잡고 기다립니다. `max`: 프로젝트 경로 아래 세션이 그 대상 가운데 동시에 잡는 수가 넷째 칸 이하입니다 |
| 2 대상 | 대상 이름을 `,` 로 이은 것 |
| 3 프로젝트 경로 | 절대 경로. 작업 폴더가 이 경로이거나 그 아래인 세션이 그 프로젝트입니다 |
| 4 수 | `max` 의 상한. `only` 는 `-` |
| 5 시작 · 6 끝 | UTC 의 ISO 8601(`2026-11-11T15:00Z`). 끝이 지난 줄은 `vmq-main` 이 지웁니다 |
| 7 근거 | 누가 언제 정했나 |

Claude Code 밖에서 등록한 차례(`CLAUDE_CODE_SESSION_ID` 가 없는 셸, 예: cron 작업의 `VM_QUEUE_OWNER=build-1`)는 세션이 없어 프로젝트를 알 수 없으므로 판정하지 않습니다. Claude Code 세션 안에서 `VM_QUEUE_OWNER` 로 등록한 차례는 `session` 으로 그 세션에 속합니다.

## 여러 Mac 이 큐 하나를 쓰기

두 Mac 의 세션이 같은 대상을 다루면 큐는 하나여야 합니다. Mac 마다 큐를 두면 양쪽이 같은 대상을 동시에 내줍니다. 대상 목록과 큐는 Mac 한 대(큐가 있는 Mac)에만 두고, 나머지 Mac 을 거기에 연결합니다. 다른 Mac 에서:

```sh
vmq connect 10.10.10.2 --name mini   # 큐가 있는 Mac 의 ssh 주소와 이 Mac 의 이름
vmq connect                          # 이 Mac 이 쓰는 큐를 보여 줍니다
vmq connect --off                    # 자기 큐로 되돌립니다
```

연결한 뒤 그 Mac 의 `vmq` 와 `vmq_require` · `vmq_keepalive` · `vmq_chain_mark` · `vmq_chain_of` · `vmq_log` 는 ssh 로 큐가 있는 Mac 에서 실행됩니다. `vmq run` 은 차례를 거기서 받고 명령은 이 Mac 에서 실행합니다. 스크립트는 고치지 않아도 됩니다. 명령마다 0.2 ~ 0.5초가 더 걸립니다(2026-12-25 에 두 Mac 사이에서 측정).

- **필요한 것:** 그 Mac 에서 큐가 있는 Mac 으로 묻지 않고 되는 ssh 접속, 그리고 양쪽의 vmq 0.6.0 이상. 설치한 plugin 이 아닌 `bin/vmq` 를 쓰려면 `--bin <경로>` 를 줍니다. 자기 대상이 등록된 Mac 에서는 `vmq connect` 가 거절합니다.
- **주소:** 대상 목록의 둘째 열은 연결한 모든 Mac 에서 쓰이므로 `localhost` 가 아니라 어느 Mac 에서나 되는 주소를 적습니다.
- **연결이 안 될 때:** 명령은 1 로 끝나고 `vmq_require` 는 거절합니다. 이 Mac 에 큐를 만들지 않습니다. 기다리는 `acquire` 와 `run` 은 정한 시간까지 다시 시도합니다. `vmq_keepalive` 는 큐가 있는 Mac 이 그 셸의 `vmq_require` 나 `vmq_keepalive` 를 마지막으로 받아들인 때부터 `VM_QUEUE_LEASE` 초까지 75, 그 뒤에는 다른 소유자가 대상을 받았을 수 있으므로 1 입니다.
- **쥔 프로세스:** 차례에 `<Mac 이름>:<PID>@<시작 시각>` 으로 적습니다. 살아 있는 동안 그 Mac 의 감시 프로세스가 60초마다 알리고, 끝나면 한 번 더 알립니다. 180초 동안 알림이 없으면 살아 있다고 보지 않고, 차례는 마지막 알림에서 `VM_QUEUE_LEASE` 초 뒤에 만료됩니다. 연결만 끊긴 프로세스는 그때도 실행 중일 수 있으므로, `vmq_require` 나 `vmq_keepalive` 가 거절하면 멈춰야 합니다.
- **소유자:** `VM_QUEUE_OWNER` 뒤에 `.<Mac 이름>` 을 붙입니다. 두 Mac 에서 같은 이름을 써도 소유자가 다릅니다.
- **vmq-main 과 예약** 은 큐가 있는 Mac 에만 있습니다. `vmq reservations` 는 어느 Mac 에서나 예약 줄을 출력합니다.

큐 형식은 1 그대로이므로 업데이트하는 동안 차례를 쥔 세션은 차례를 잃지 않습니다. 큐가 있는 Mac 의 0.6.0 이전 vmq 는 모르는 줄을 그대로 두고, 그런 차례를 마지막 활동으로 판정합니다. 알림마다 마지막 활동이 적힙니다.

### Codex 와 다른 프로그램

`VM_QUEUE_OWNER` 와 `CLAUDE_CODE_SESSION_ID` 가 둘 다 없으면 `CODEX_THREAD_ID` 를 소유자로 씁니다. 다른 프로그램에는 `VM_QUEUE_OWNER` 를 줍니다. Claude Code 밖에서는 `vmq` 가 PATH 에 없으므로 plugin 폴더(`vmq paths` 의 `root`)의 `bin/vmq` 를 부릅니다. Codex sandbox 는 vmq 에 필요한 것(큐 폴더 쓰기와 `ps`, 연결한 Mac 에서는 네트워크)을 막으므로 vmq 명령은 sandbox 밖에서 실행해야 합니다. vmq 는 sandbox 설정을 바꾸지 않습니다.

## mod

mod 는 30초마다 `vmq status --json` · `claude agents --json --all` · `reservations.tsv` 를 읽어 차례마다 세션 이름 · 프로젝트 · 판정을 붙입니다. 큐는 바꾸지 않습니다. 두 명령의 stdout 은 `$VMQ_CACHE/status.json` 에 25초 동안 캐시해 세션들이 함께 씁니다. `vmq status` 가 큐 잠금을 약 2초 쥐기 때문입니다.

| 자리 | 보이는 것 |
|---|---|
| status line | `vmq held <n> · waiting <n> · violations <n>`, 해당하는 차례가 있으면 `no process` · `expiring` · `ended reservations` 수 |
| pane(`/vmq`) | 차례마다 상태 · 세션 · 프로젝트 · 대상 · 운영체제 · 만료 · 판정 한 줄과 그 아래 설명. 예약 위반은 빨강, 프로세스 없음은 노랑, 만료 임박은 청록 |
| pane-grid 칸 | [pane-grid](https://github.com/hwanyong/pane-grid) 가 설치되어 있으면 grid 칸에 `vmq` 를 놓을 수 있습니다 |
| toast | 새 판정을 8초 동안 |

| 판정 | 조건 |
|---|---|
| `violation` | `only` 줄의 대상을 그 프로젝트 밖 세션이 잡거나 기다림, 또는 `max` 줄의 상한을 넘음(일련번호 순으로 뒤쪽 차례) |
| `dead` | 대상을 잡았고, 살아 있는 쥔 프로세스가 없고, 기준이 `lease` 이고, 120초 넘게 활동이 없고, 주인 세션(`session`, 없으면 `owner` 안의 UUID)이 `claude agents` 에 있고 busy 도 아니고 권한 프롬프트를 기다리는 중도 아님. 세션이 목록에 없는 차례(Codex, 다른 Mac)는 판정하지 않고 lease 로 만료됩니다 |
| `expiring` | 대상을 잡았고, 기준이 `lease` 이고, 300초 이하로 남았고, `dead` 가 아님 |

mod 를 로드한 뒤 첫 읽기는 목록만 채웁니다. 그 뒤 새 판정은 toast 로 보이고, 이름이 `vmq-main` 인 세션에서는 `[vmq]` 프롬프트로 모델에도 넘깁니다. 그 프롬프트에는 mod 가 만든 값(판정 종류 · 일련번호)만 넣습니다. 설명 · 세션 이름 · 예약 근거는 다른 세션이 적은 글이라, 넣으면 `vmq force-release` 를 실행할 수 있는 `vmq-main` 에 지시로 들어가기 때문입니다.

## 세션 vmq-main

`vmq-main` 은 큐를 지켜보는 background 세션 한 개입니다. 큐는 이 세션 없이도 돕니다. 이 세션은 예약을 적고, 예약에 어긋난 차례를 그 프로젝트의 관리 세션에 알리고, 만료가 가까운 차례를 알리고, 쥔 프로세스가 끝난 차례를 놓습니다. 역할 지시문은 `VMQ-MAIN.md` 이고, mod 가 이름이 `vmq-main` 인 세션의 시스템 프롬프트에 요청마다 넣으므로 `/clear` · compact 뒤에도 남습니다.

자동(`autoStartMain`) · `/vmq-main` · 셸의 `vmq-main` 으로 엽니다. `bin/vmq-main` 은 잠금 안에서 살아 있는 `vmq-main` 을 확인하므로, 세션 여럿이 함께 시작해도 하나만 열립니다. 이름 `vmq-main`(다른 세션이 이 이름으로 보냅니다) · 권한 모드 `bypassPermissions`(권한 모드가 다른 세션의 메시지는 승인을 기다립니다) · 작업 폴더 `$VMQ_DATA` 로 엽니다. 같은 이름의 세션이 둘이 되면 나중 세션은 역할 대신 경고를 받습니다.

`vmq-main --restart` 는 살아 있는 background `vmq-main` 을 멈추고(`claude stop`), 그 프로세스가 끝날 때까지(최대 60초) 기다린 뒤 같은 id 로 이어 엽니다. 세션은 시작할 때의 plugin 판을 그대로 쓰므로, `claude plugin update` 뒤에 이것을 실행해야 `vmq-main` 이 설치된 판을 실행합니다. 셸이나 다른 세션에서 실행합니다. `vmq-main` 이 자기에게 실행하면 이어 여는 프로세스가 함께 끝납니다. 이어 열기가 그래도 새 id 의 사본을 열면 `bin/vmq-main` 은 그 사본을 멈추고 지운 뒤(`claude stop` · `claude rm`) 종료 코드 1 로 끝납니다.

데이터 폴더를 아직 신뢰하지 않았으면 `claude --bg` 가 거절하고, `bin/vmq-main` 은 그 폴더와 실행할 명령을 stderr 한 줄로 적습니다(「설정」). mod 는 마지막 실패 줄을 `$VMQ_CACHE/vmq-main-failed.txt` 에 두고 줄이 새로울 때만 toast 를 보이므로, 같은 실패가 세션마다 보이지 않습니다.

## 시험

시험은 준 폴더 아래에 자기 큐와 대상 목록을 만듭니다.

```sh
zsh tests/peek.zsh                                        # 읽기 판별: 읽기 18가지 통과, 거절 33가지
zsh tests/targets.zsh bin/vmq "$TMPDIR/vmq-t"              # vmq paths 와 대상 목록 명령(23가지)
zsh tests/main.zsh bin/vmq-main "$TMPDIR/vmq-m"           # vmq-main 열기 · 이어 열기 · --restart(15가지)
zsh tests/lock.zsh bin/vmq "$TMPDIR/vmq-l"                 # 큐 잠금(4가지)
zsh tests/stress.zsh bin/vmq "$TMPDIR/vmq-s" "$TMPDIR/vmq-s.out"   # 소유자 10개 동시: 대상마다 최대 1, server 2개 동시
zsh tests/pair.zsh bin/vmq "$TMPDIR/vmq-p"                 # 같은 Mac 의 server+client 짝(16가지)
zsh tests/keepalive.zsh bin/vmq "$TMPDIR/vmq-k"            # 쥔 프로세스와 만료(11가지, 약 70초)
zsh tests/run-signal.zsh bin/vmq "$TMPDIR/vmq-r"           # TERM · KILL 로 끝난 vmq run, 큐 잠금을 쥔 동안 포함(9가지)
zsh tests/same-owner.zsh bin/vmq "$TMPDIR/vmq-o"           # 한 소유자가 동시에 돌린 명령들(13가지)
zsh tests/reads.zsh bin/vmq "$TMPDIR/vmq-d"                # 명령마다 시작하는 프로세스 수 · 읽기 실패 · 큐 형식(19가지, Git Bash 는 3번 · 4번을 건너뛰어 12가지)
zsh tests/handoff.zsh bin/vmq "$TMPDIR/vmq-h"              # 설치된 판으로 넘기기(11가지, Git Bash 에서 12가지)
zsh tests/wait.zsh bin/vmq "$TMPDIR/vmq-w"                 # 큐가 바뀌면 기다리는 acquire 가 깸(6가지, 약 20초)
zsh tests/values.zsh bin/vmq "$TMPDIR/vmq-v"               # 다른 세션이 적는 라벨과 차례 파일의 줄, print -r(25가지)
zsh tests/scripts.zsh bin/vmq "$TMPDIR/vmq-f"            # 스크립트용 함수와 두 README 의 표(36가지, Git Bash 는 3번을 건너뛰어 32가지)
zsh tests/tool-version.zsh bin/vmq "$TMPDIR/vmq-tv"       # .vmq-required 와 git 명령의 실패(35가지)
```

모든 항목이 맞으면 종료 코드 0 입니다. 큐를 바꾸면 바꾼 줄을 복사본에서 일부러 깨 시험이 실패하는 것을 본 뒤 믿습니다.

## 라이선스

MIT
