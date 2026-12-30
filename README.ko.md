# tomori.vim

[English](README.md)

tomori.vim은 Linux와 macOS용 Neovim 환경입니다. 어두운 테마, 파일 탐색기, 프로젝트 파일 검색, 플러그인 관리자, choco-pi 터미널 패널과 선택 기능인 인라인 AI 완성을 제공합니다. 기존 Neovim 설정과 따로 실행되며 `~/.config/nvim`을 읽거나 변경하지 않습니다. 아직 초기 단계의 프로젝트입니다.

## 미리 보기

![파일 탐색기, 파일 탭, 문제 패널이 열린 편집기](docs/images/workbench.png)

[홈 화면](docs/images/home.png), [소스 제어](docs/images/git.png), [설정 화면](docs/images/settings.png)도 볼 수 있습니다. 실제 Neovim 화면을 이미지로 렌더링한 것이며, 프로젝트와 진단은 예시입니다.

## 설치

Linux와 Apple Silicon Mac에서 실행됩니다. Mac에서는 터미널과 Neovim이 모두 네이티브 arm64로 실행되어야 하며, Intel Mac과 Rosetta는 지원하지 않습니다. Neovim 0.12 이상이 `PATH`에 `nvim`으로 있어야 합니다. 다른 도구는 선택 사항이며 대부분 설치 프로그램으로 [구성](#도구-구성)할 수 있습니다.

### 웹사이트에서 설치

공개용 `install.sh`는 편집기 전체를 담은 단일 파일입니다. **아래 주소는 아직 열리지 않았습니다.** 첫 릴리스가 이 주소에 올라오기 전에는 [저장소에서 설치](#저장소에서-설치)하십시오.

아래처럼 임시 디렉터리에 내려받습니다. 저장소에는 내용이 다른 `install.sh`가 있어, 그 디렉터리에서 내려받으면 원래 파일을 덮어씁니다.

```sh
dir=$(mktemp -d) && cd "$dir" &&
curl -fLO https://neovim.tomori.dev/install.sh &&
curl -fLO https://neovim.tomori.dev/install.sh.sha256 &&
sha256sum -c install.sh.sha256 &&
sh install.sh --verify
```

macOS에서는 `sha256sum` 줄을 `shasum -a 256 -c install.sh.sha256 &&`로 바꿉니다.

체크섬을 [GitHub 릴리스 페이지](https://github.com/TomoriLab/tomori.vim/releases)의 같은 버전에 첨부된 `install.sh.sha256`과 비교합니다. 모두 일치하면 같은 디렉터리에서 설치를 시작합니다.

```sh
sh install.sh
```

내려받은 파일에는 저장소의 `./install.sh`와 같은 옵션을 쓸 수 있고 `--verify`도 쓸 수 있습니다. 각 검사로 확인할 수 있는 범위는 [무결성 검사](#무결성-검사)에 설명합니다.

### 저장소에서 설치

저장소를 내려받은 디렉터리에서 실행합니다.

```sh
./install.sh --check
./install.sh
```

첫 번째 명령은 파일을 변경하지 않고 요구 사항과 충돌을 확인합니다. 두 번째 명령을 실행하면 설치 화면이 열립니다. 먼저 한국어 또는 영어를 선택하고 약관과 라이선스를 확인합니다. 그런 다음 프로필과 개발 언어, 선택 기능을 고릅니다. 마지막 확인 화면에서 **설치**를 선택하면 편집기만 설치하고, **설치 후 도구 구성**을 선택하면 필요한 도구도 설정할 수 있습니다. 설치 전에는 `q`로 취소할 수 있습니다.

약관은 선택한 언어([한국어](installer/legal/TERMS.ko.md) 또는 [영어](installer/legal/TERMS.md))로, [라이선스](LICENSE)는 영어 원문으로 표시합니다. `PgUp`·`PgDn`이나 마우스 휠로 읽고 `End`로 확인란에 이동합니다. 동의하려면 문서마다 `Space`를 누르거나 확인란을 클릭한 뒤 `Enter`로 넘어갑니다. `Enter`만 눌러서는 동의하지 않습니다.

| 프로필 | 언어 | choco-pi 패널 | AI 완성 |
| --- | --- | --- | --- |
| `minimal` | 없음 | 없음 | 없음 |
| `developer` | 전체 | 없음 | 없음 |
| `agentic`(기본값) | 전체 | 있음 | 있음 |

[설치 화면 미리보기](docs/images/installer.png) · 마우스로는 항목이나 화면 아래의 단축키 버튼을 클릭하고 휠로 스크롤합니다.

프로필은 사용할 수 있는 기능만 정합니다. choco-pi를 시작하거나 언어 서버와 AI 완성을 켜거나 API 키를 읽지 않습니다. 화면 없이 설치하려면 다음과 같이 실행합니다.

```sh
./install.sh --dry-run --profile developer --languages python,go
./install.sh --non-interactive --accept-terms --accept-license \
  --profile developer --languages python,go
```

언어 이름은 `python`, `c`, `cpp`, `swift`, `rust`, `go`, `typescript`이며 `none`은 언어를 선택하지 않습니다. 업데이트할 때 `--profile`을 생략하면 설치된 선택을 유지합니다.

| 옵션 | 제한 |
| --- | --- |
| `--tui`, `--check`, `--dry-run`, `--non-interactive` | 하나만 쓸 수 있습니다. `--tui`는 터미널이 필요합니다. |
| `--profile NAME` | `--install-deps`와 함께 쓸 수 없습니다. |
| `--languages LIST`, `--languages=LIST` | `--install-deps`를 포함한 모든 모드에서 쓸 수 있습니다. |
| `--accept-terms`, `--accept-license` | `--non-interactive`와만 함께 쓰며, 이때 둘 다 필요합니다. 문서를 읽은 뒤에만 사용하십시오. |
| `--install-deps` | `--dry-run`이 없으면 터미널이 필요합니다. 그 밖에는 `--languages`만 함께 쓸 수 있습니다. |
| `--verify` | 내려받은 단일 파일에서 단독으로만 쓸 수 있습니다. |

편집기를 설치하는 과정에서는 네트워크와 `sudo`를 사용하지 않으며, `--non-interactive`는 도구를 구성하지 않습니다. 편집기는 `$XDG_DATA_HOME/tomori-vim`(기본값 `~/.local/share/tomori-vim`)에, 실행 파일은 `~/.local/bin/tomorivictl`에 복사합니다. 같은 이름의 다른 파일이 이미 있으면 설치를 중단합니다. `~/.local/bin`이 `PATH`에 없으면 셸 설정에 직접 추가합니다.

### 도구 구성

macOS에서는 먼저 [Homebrew](https://brew.sh)를 설치하고, `PATH`에서 같은 도구가 있는 다른 디렉터리보다 `/opt/homebrew/bin`을 앞에 둡니다. 설치 프로그램은 이 Homebrew를 사용할 뿐 Homebrew 자체를 설치하지는 않습니다. `sudo`로 실행하지 마십시오. Mac에서는 설치 프로그램도 `sudo`를 사용하지 않습니다.

```sh
./install.sh --install-deps --dry-run
./install.sh --install-deps --languages python,go
```

첫 번째 명령은 미리보기이며 아무것도 설치하지 않습니다. 조건에 맞는 Neovim을 설치하기 전에는 언어 도구 목록을 보여 주지 못합니다.

두 번째 명령은 없는 도구를 최대 세 단계로 구성합니다. 먼저 Neovim, Git, ripgrep을, 다음으로 언어 도구와 키링 도구를, 마지막으로 choco-pi를 설치합니다. 단계마다 계획을 보여 주고 `install`을 입력해야 시작합니다. 이때 네트워크를 사용하며 Linux 시스템 패키지에는 `sudo`가 필요할 수 있습니다. `--languages`를 생략하면 설치된 프로필에 필요한 도구를, 설치된 프로필이 없으면 모든 도구를 대상으로 합니다. `none`은 언어 도구를 건너뜁니다.

설치 화면에서는 확인 화면의 **설치 후 도구 구성**이나 마지막 화면의 **도구 구성**을 선택합니다. 없는 도구가 있을 때만 나타나며, 이후 터미널에서 같은 확인 절차를 거칩니다. 터미널에서 모드 옵션 없이 `./install.sh`를 실행했을 때 Neovim이 없거나 너무 오래되었으면 Neovim 설치도 제안합니다. `--tui`, `--check`, `--dry-run`, `--non-interactive`에서는 제안하지 않습니다.

| 도구 | Linux | macOS |
| --- | --- | --- |
| Neovim, Git, ripgrep | 시스템 패키지 | Homebrew |
| `clangd` | 시스템 패키지 | 설치하지 않음. Xcode 또는 Xcode Command Line Tools에 포함 |
| `gopls` | 시스템 패키지 | Homebrew |
| `rust-analyzer` | `PATH`에 `rustup`이 있으면 `rustup`, 없으면 시스템 패키지 | `PATH`에 `rustup`이 있으면 `rustup`, 없으면 Homebrew |
| `ty`, `ruff` | Python 패키지 인덱스에서 받아 tomori.vim 전용으로 설치 | Homebrew |
| `typescript-language-server` | npm에서 `typescript`와 함께 받아 tomori.vim 전용으로 설치. 지원되는 Node.js 필요 | Homebrew |
| `sourcekit-lsp` | 이미 설정된 [Swiftly](https://www.swift.org/install/linux/)가 있을 때만 구성 | 설치하지 않음. Xcode 또는 Xcode Command Line Tools에 포함 |
| choco-pi | 없을 때만 고정 버전 설치 | 없을 때만 고정 버전 설치 |
| API 키용 키링 도구 | 프로필에 choco-pi 기능이 있으면 시스템 패키지로 설치 | 필요 없음. macOS에 포함된 키체인 사용 |

choco-pi는 별도로 확인을 받은 뒤 설치합니다. 로그인은 직접 해야 하며, 기존 `~/.choco-pi`는 바꾸지 않습니다.

Mac에서 `clangd`나 `sourcekit-lsp`가 없다고 나오면 `xcode-select --install`을 직접 실행합니다. Homebrew는 자체 업데이트, 의존성 설치, 기존 패키지 업그레이드를 함께 진행할 수 있습니다.

Linux 시스템 패키지는 Debian, Ubuntu, Fedora, Arch Linux에서만 지원하며 파생 배포판은 지원하지 않습니다. 배포판 버전에 따라 없는 패키지도 있습니다.

구성하지 못한 도구는 다음에 할 일과 함께 표시하고 오류로 종료합니다. 이미 끝난 단계는 되돌리지 않습니다.

Linux에서 tomori.vim 전용 도구는 `$XDG_DATA_HOME/tomori-vim/toolchain`에 저장하므로 tomori.vim을 먼저 설치해야 합니다. 셸 설정을 바꾸지 않아도 `tomorivictl`이 이 도구를 찾으며, 사용자의 `PATH`에 이미 있는 도구를 먼저 사용합니다.

선택한 언어의 서버가 하나라도 준비되면 마지막에 `enable`을 입력해 **Language servers** 설정을 켤 수 있습니다. 다른 답을 입력하면 설정을 바꾸지 않습니다. 켠 뒤에는 열려 있는 편집기를 다시 시작합니다. 언어 서버는 열어 둔 프로젝트의 코드를 실행할 수 있으므로 신뢰하는 프로젝트에서만 켜십시오.

패키지로 제공되는 Neovim이 0.12보다 낮거나, 오래된 `nvim`이 `PATH`에서 앞에 있을 수도 있습니다. 패키지를 설치한 뒤 버전을 다시 확인해 이런 경우를 알려 주므로, 그때는 `PATH`를 고치거나 Neovim 0.12 이상을 직접 설치해야 합니다.

### 무결성 검사

- `sha256sum -c install.sh.sha256`(macOS에서는 `shasum -a 256 -c install.sh.sha256`)은 내려받은 파일 전체를 검사합니다.
- 내려받은 파일에서 `sh install.sh --verify`를 실행하면 파일에 포함된 압축 파일과 그 안의 각 파일을 SHA-256 체크섬으로 검사합니다. 아무것도 설치하지 않으며 Neovim, 네트워크, 터미널이 필요 없습니다. 일반 실행에서도 설치를 시작하기 전에 같은 검사를 합니다.
- `tomorivictl doctor`는 라이선스와 약관을 포함한 설치된 릴리스, 실행 파일, 업데이트 보조 파일을 설치할 때 기록한 SHA-256 체크섬과 비교합니다. 바뀌거나 없어진 파일을 알려 주지만 복구하지는 않습니다.

이 검사는 손상되거나 바뀌거나 빠진 파일을 찾을 뿐, 누가 만든 파일인지는 증명하지 못합니다. 내려받는 파일이나 설치된 파일을 바꿔치기할 수 있는 사람은 체크섬도 바꿀 수 있습니다. GitHub 릴리스와 비교하는 방법도 그쪽 파일까지 바뀌지 않았을 때만 도움이 됩니다. `tomorivictl update`로 받는 업데이트는 서명된 태그로 보호합니다. [릴리스 신뢰 설정](#릴리스-신뢰-설정)을 참고하십시오.

## 사용

```sh
tomorivictl path/to/file
```

리더 키는 Space입니다. 인수는 Neovim에 그대로 전달하지만, 첫 인수가 `config`나 `update` 같은 명령이면 그 명령을 실행합니다. 명령 목록은 `tomorivictl help`로 볼 수 있습니다. 명령과 이름이 같은 파일을 열려면 앞에 `--`를 붙입니다.

```sh
tomorivictl -- config
```

`tomorivictl self update`처럼 `self`를 붙이는 이전 형식도 똑같이 작동합니다.

| 키 | 명령 | 동작 |
| --- | --- | --- |
| `F1` 또는 `Space p` | `:TomoriPalette` | 명령 검색과 실행 |
| `Space u h` | `:TomoriHome` | 홈 화면 열기 |
| `Space e` | `:TomoriExplorer` | 파일 탐색기 표시 또는 숨기기 |
| `Ctrl-p` 또는 `Space Space` | `:TomoriFiles` | 프로젝트 파일 열기 |
| `Space t t` | `:TomoriTerminal` | 터미널 표시 또는 숨기기 |
| `Space x d` | `:TomoriProblems` | 문제 목록 표시 또는 숨기기 |
| `Space g s` | `:TomoriGit` | 소스 제어 열기 |
| `Space u k` | `:TomoriHangul` | 현재 버퍼에서 두벌식 한글 입력 켜기·끄기 |
| `Space ,` | `:Settings` | 설정 변경 |
| `Space u p` | `:TomoriPlugins` | 플러그인 관리 |
| `Space u s` | `:TomoriSecrets` | API 키 관리 |
| `Space u v` | `:TomoriVersion` | 버전 확인과 업데이트 |
| `Space a a` | `:TomoriAgent` | choco-pi 표시 또는 숨기기 |
| `Space a i` | `:TomoriCompletion` | AI 완성 제어 |
| `Space c f` | `:TomoriFormat` | Ruff로 Python 버퍼 포맷 |

설정 화면에서도 이 도구 중 일부를 열 수 있습니다. `tomorivictl config`, `tomorivictl plugins`, `tomorivictl secrets`, `tomorivictl ai`는 해당 화면이 열린 상태로 편집기를 시작합니다.

터미널에서 파일이나 다른 인수 없이 `tomorivictl`을 실행하면 홈 화면이 열립니다. 화살표 키와 Enter로 작업을 고르거나, `i`를 눌러 빈 파일에 바로 입력합니다. 위쪽의 메뉴와 버튼은 키보드와 마우스로 모두 조작할 수 있고, 화면 배치는 터미널 크기에 맞춰 바뀝니다.

편집기에서는 탐색기나 `Ctrl-p` 검색 결과의 파일을 클릭해 엽니다. 이 검색 결과와 설정, 플러그인, API 키, AI 완성 화면에서는 휠로 선택 항목을 옮깁니다. 설정이나 AI 완성의 값을 클릭하면 편집 중인 값만 바뀌며 `s`를 눌러야 반영됩니다. 설정 화면의 도구는 클릭하면 열립니다. 플러그인의 켜짐/꺼짐 스위치는 클릭하는 즉시 저장되고 다음 시작부터 적용됩니다. API 키 화면에서 클릭은 제공자만 선택하며, 키를 다루는 작업은 모두 키보드로 합니다.

### 설정

설정 화면에서는 `j`와 `k`로 이동하고 Space로 값을 바꿉니다. 화면이 넓으면 선택한 설정의 설명과 저장된 값, 기본값이 옆에 표시됩니다. 아래쪽 버튼은 다음 키와 똑같이 작동합니다.

- `r`은 편집 중인 값을 기본값으로 되돌립니다.
- `s`는 저장한 뒤 닫습니다.
- `q`나 Esc는 변경을 버리고 닫습니다.

저장하지 않은 변경이 있으면 `×` 버튼으로는 화면이 닫히지 않습니다. `:q`로 닫으면 설정을 다시 열 때까지 변경을 메모리에 보관하며, Neovim을 종료하면 사라집니다.

설정은 `$XDG_CONFIG_HOME/tomori-vim/settings.json`(기본 위치는 `~/.config` 아래)에 저장됩니다. 이 파일이 올바르지 않으면 편집기는 기본값으로 시작합니다. 파일은 그대로 두며 덮어쓰는 저장도 거부합니다.

### 파일 탐색기

탐색기에서 Enter는 파일이나 폴더를 엽니다. `a`는 파일을, `A`는 폴더를 만들고, `r`은 이름을 바꾸며, `m`은 프로젝트 안에서 옮깁니다. `d`는 확인을 받은 뒤 항목을 데스크톱 휴지통으로 옮기고, `u`는 이번 세션에서 마지막으로 버린 항목을 복원합니다. `.`은 숨김 파일을 표시하거나 숨기며, `?`는 전체 키를 보여 줍니다.

macOS에서는 버린 항목을 Finder 휴지통이 아니라 XDG 휴지통 디렉터리(보통 `~/.local/share/Trash`)로 옮깁니다. 마지막 항목을 복원하려면 편집기를 닫기 전에 `u`를 누르십시오.

### 터미널과 문제 목록

터미널과 문제 목록은 아래쪽 패널을 함께 사용합니다. 탭을 클릭하거나 일반 모드에서 Tab을 눌러 전환하고, `q`로 패널을 숨깁니다. 터미널에 입력하는 중이라면 먼저 `Ctrl-\ Ctrl-n`을 눌러 일반 모드로 돌아옵니다. 패널을 숨겨도 셸은 계속 실행됩니다.

문제 목록에는 언어 서버의 진단처럼 Neovim이 불러온 진단이 표시됩니다. 프로젝트 전체를 검사하지는 않습니다. Enter를 누르거나 항목을 클릭하면 해당 위치로 이동합니다.

### 한글 입력

`Space u k`를 누르거나 `:TomoriHangul`을 실행하면 현재 버퍼에서만 Neovim 내장 두벌식 한글 입력이 켜집니다. 한글 입력이 켜져 있으면 상태줄에 **한**이 표시됩니다. 처음 한 번 전환한 뒤에는 입력 모드에서 `Ctrl-^`(`Ctrl+Shift+6`)로도 켜고 끌 수 있습니다.

입력한 키를 여러 방식으로 조합할 수 있으면 Neovim이 다음 키를 잠시 기다릴 수 있습니다. 모든 버퍼의 입력 방식이 자동으로 바뀌지는 않으며 시스템 입력기 설정에도 영향을 주지 않습니다.

### 소스 제어

소스 제어 화면은 Git 저장소의 변경된 파일을 보여 주며 `git`이 필요합니다. `Space g s`나 메뉴의 **View > Source Control**로 엽니다. 터미널 너비가 76칸 이상이면 파일 목록과 변경 내용을 나란히 표시합니다. 더 좁으면 Enter로 변경 내용을 보고 Esc로 목록에 돌아갑니다.

`s`는 파일을 스테이징하고 `u`는 스테이징을 취소합니다. `o`는 파일을 열고, `r`은 목록을 새로 고치며, `q`는 화면을 닫습니다.

### 플러그인

플러그인 관리자는 Neovim에 내장된 `vim.pack`을 사용하며 `git`이 필요합니다. `a`를 누르고 `https://` URL이나 로컬 Git 저장소 경로를 입력한 다음, 필요하면 브랜치, 태그, 커밋 또는 버전 범위를 지정합니다. 새 플러그인은 꺼진 상태로 설치됩니다. Space를 누르면 다음 시작부터 켜지고, `l`을 누르면 바로 불러옵니다. `u`는 업데이트를 가져와 검토 화면을 엽니다. `:write`로 적용하고 `:quit`으로 취소합니다. `x`는 확인을 받은 뒤 플러그인을 영구 삭제합니다.

네트워크는 설치, 업데이트, 복원을 확인한 뒤에만 사용하며 시작할 때는 사용하지 않습니다. 플러그인은 사용자 권한으로 실행되므로 신뢰하는 저장소만 추가하십시오. 켜 둔 플러그인은 `plugins.json`에, 설치된 버전은 `nvim-pack-lock.json`에 기록됩니다. 두 파일은 `settings.json`과 같은 디렉터리에 있습니다.

## API 키

`:TomoriSecrets`는 OpenAI와 Anthropic API 키를 시스템의 자격 증명 저장소에 저장, 교체, 삭제합니다. 키는 Neovim이 아니라 시스템 대화 상자에 입력합니다.

- **Linux**에서는 GNOME Keyring이나 호환되는 KWallet 같은 시스템 키링을 사용합니다. 실행 중인 Secret Service와 `/usr/bin`에 있는 `gdbus`, `secret-tool`, `timeout`이 필요합니다. 암호 입력 창은 `zenity` 또는 `kdialog`로 표시합니다. 두 프로그램이 모두 없거나 그래픽 세션이 아니면 다른 터미널에서 실행할 `secret-tool` 명령을 보여 줍니다.
- **macOS**에서는 기본 키체인에 `tomori.vim`이라는 서비스 이름으로 저장합니다. 추가 도구는 필요 없지만 대화 상자를 표시할 그래픽 세션이 필요합니다. 입력한 내용은 화면에 보이지 않으며, 터미널에서 대신 입력하는 방법은 없습니다.

저장소가 잠겨 있으면 API 키 화면에서 `u`를 눌러 잠금을 해제합니다. macOS에서는 이때 시스템이 키체인 암호를 묻습니다. AI 완성은 이 암호 창을 띄우지 않으며, 잠금을 해제하기 전에는 저장된 키를 사용할 수 없습니다.

키는 설정 파일에 기록하지 않으며, 저장소를 쓸 수 없을 때 평문으로 저장하지도 않습니다. 키링이나 키체인이 잠금 해제된 동안에는 같은 사용자로 실행되는 다른 프로그램이 키를 읽을 수도 있습니다. 여기에 저장해도 그런 프로그램으로부터 키가 격리되지는 않습니다.

## AI 완성

기본 인증 방식은 **choco-pi 로그인**입니다. 이미 choco-pi에 로그인했다면 tomori.vim에 API 키를 다시 등록할 필요가 없습니다. 새 편집기 세션에서는 자동완성이 꺼진 상태로 시작합니다.

1. 프로젝트의 파일을 열고 `Space a i` 또는 `:TomoriCompletion`으로 [자동완성 설정](docs/images/completion.png)을 엽니다. 모델 목록이 비어 있으면 choco-pi에서 `/login`을 실행한 뒤 설정 화면에서 `r`로 새로 고칩니다.
2. choco-pi에 저장한 기본 모델이 목록에 있으면 먼저 선택됩니다. 다른 모델을 쓰려면 **Provider** 또는 **Model ID**에서 `Enter`를 누릅니다. `/`로 검색하고 `Enter`나 클릭으로 선택합니다. 이 선택은 choco-pi 자체의 기본 모델을 바꾸지 않습니다.
3. **Suggestions**에서 `manual` 또는 `auto`를 선택한 뒤 `s`로 적용합니다. `q`로 변경을 취소하고, `:TomoriCompletion off`로 현재 프로젝트의 제안을 끕니다.

별도 API 키를 쓰려면 **Account**에서 API 키 방식으로 전환합니다. `:TomoriSecrets`에 저장한 OpenAI 또는 Anthropic 키와 해당 제공자의 모델 ID를 사용합니다. 로그인에 문제가 생겨도 API 키 방식으로 자동 전환하지 않습니다.

입력 모드에서 `Alt-Enter`(또는 `Ctrl-g Enter`)를 누르면 제안을 요청합니다. `auto`에서는 입력을 잠시 멈출 때도 요청합니다. `Tab`은 완성 메뉴나 스니펫이 이 키를 쓰고 있지 않을 때 제안을 적용합니다. `Alt-Enter`로도 적용할 수 있고 `Ctrl-]`로 제안을 닫습니다. 요청이 실패하면 직접 다시 요청할 때까지 `auto`가 멈춥니다.

**개인정보와 비용.** 요청할 때마다 커서 앞 최대 6,000바이트, 뒤 최대 2,000바이트와 파일 형식을 선택한 제공자에게 보내며 요금이 청구될 수 있습니다. 선택은 프로젝트 하나에만 적용되고 Neovim을 종료하면 사라집니다. 프로젝트 밖의 파일, 잘 알려진 자격 증명 파일, 비밀 값으로 보이는 텍스트는 보내지 않습니다. 이 검사가 비밀 값을 놓칠 수 있으므로 민감한 프로젝트에서는 AI 완성을 켜지 마십시오. 프로젝트가 홈 디렉터리나 `/`이면 작동하지 않습니다.

모델 목록을 불러올 때는 편집 중인 코드를 보내지 않습니다. 별도 프로세스에서 choco-pi의 모델 설정과 로그인 정보를 사용하며, Neovim은 인증 값을 받지 않습니다. 모델 요청 시 choco-pi가 로그인을 갱신할 수 있습니다. 자동완성은 대화 기록, 프로젝트 지침, 에이전트 도구나 확장 기능을 불러오지 않습니다. 별도 API 키 방식에서는 시스템 키링이나 macOS 키체인을 사용합니다.

## 선택 도구

이 도구의 대부분은 확인을 거쳐 설치 프로그램으로 [구성](#도구-구성)할 수 있습니다. 직접 설치해 `PATH`에서 찾을 수 있게 해도 됩니다.

- `choco-pi`는 터미널 패널을 열거나 자동완성 모델을 조회하거나 제안을 요청할 때 실행합니다.
- `git`은 소스 제어 화면에 사용하고, 플러그인을 설치하고 업데이트하며, tomori.vim 업데이트를 내려받습니다.
- `ruff`는 요청할 때 Python 코드를 포맷합니다. 저장할 때 포맷하는 **Format Python on save** 설정은 기본으로 꺼져 있습니다.
- `rg`(ripgrep)는 프로젝트 파일 목록을 만듭니다. 없으면 편집기가 디렉터리를 직접 탐색하며 `.gitignore`는 적용하지 않습니다.
- 언어 서버는 도구를 구성할 때나 설정 화면에서 켜기 전에는 꺼져 있습니다. **Language servers**를 켜고 다시 시작하면 `ty`, `clangd`, `sourcekit-lsp`, `rust-analyzer`, `gopls`, `typescript-language-server` 중 설치 시 선택한 언어에 맞고 실제로 있는 것을 사용합니다. 언어 서버는 빌드 스크립트처럼 열어 둔 프로젝트의 코드를 실행할 수 있으므로 신뢰하는 프로젝트에서만 켜십시오.

Tree-sitter 강조는 해당 언어의 파서와 강조 쿼리가 Neovim에 이미 있을 때 사용합니다. 그 밖의 파일에는 Neovim의 일반 구문 강조를 사용합니다.

## 버전

```sh
tomorivictl --version
tomorivictl version --json
```

두 명령은 설치된 릴리스를 보여 주며, 다음에 시작하는 편집기가 이 릴리스를 사용합니다. 이미 열려 있는 편집기는 시작할 때의 릴리스를 유지하므로 업데이트한 뒤에는 둘이 다를 수 있습니다. `:TomoriVersion`(`Space u v` 또는 설정 화면의 `v`)은 네트워크를 쓰지 않고 둘을 함께 보여 줍니다.

- **버전**은 `0.1.0` 같은 번호이며 `lua/tomori/VERSION`에서 읽습니다.
- **빌드**는 설치된 파일과 프로필로 계산한 12자리 해시입니다. 버전이 같아도 빌드는 다를 수 있습니다.
- **커밋**은 릴리스의 Git 커밋입니다. `tomorivictl update`로 설치할 때만 기록하며 `install.sh`는 기록하지 않습니다.

저장소에서 직접 실행한 편집기는 빌드 대신 `source checkout`을 표시하며 스스로 업데이트할 수 없습니다.

## 업데이트와 롤백

`tomorivictl self help`에 `channel`이 없으면 아래 명령을 지원하지 않는 이전 실행기이므로 `update`를 파일 이름으로 엽니다. 새로 받은 소스에서 `./install.sh`를 한 번 실행해 실행기를 교체합니다. 네트워크 없이 작동하고 기존 프로필을 유지하며, 약관과 라이선스에 동의해야 합니다. 이후에도 같은 방법으로 업데이트할 수 있습니다.

```sh
tomorivictl update --check
tomorivictl update
```

`--check`는 릴리스 태그 목록만 읽고 아무것도 설치하지 않습니다. 서명도 검증하지 않습니다. 이 옵션이 없으면 버전, 커밋, 출처를 보여 주고 `y`를 입력해야 내려받습니다. 편집기에서 `:TomoriUpdate`를 실행하면 바로 확인하며, 열린 화면에서 `u`를 눌러 내용을 검토하고 설치를 확정합니다. 설치한 뒤에는 열려 있는 편집기를 다시 시작합니다.

Tomori는 업데이트를 자동으로 확인하지 않습니다. 이 명령들은 `https://github.com/TomoriLab/tomori.vim.git`에만 접속하며 사용자의 Git 설정과 프록시 설정을 사용하지 않습니다.

| 옵션 | 동작 |
| --- | --- |
| `--channel NAME` | 이번 실행에만 지정한 [릴리스 채널](#릴리스-채널)을 사용합니다 |
| `--stage NAME` | 이번 실행에만 지정한 [프리뷰 단계](#프리뷰-단계)를 사용합니다 |
| `--version 0.2.0` | 채널과 관계없이 정확한 버전 하나를 선택합니다. `--channel`이나 `--stage`와 함께 쓸 수 없습니다 |
| `--commit ID` | 릴리스가 이 전체 커밋 ID와 다르면 중단합니다 |
| `--yes` | 확인 질문만 생략하고 서명은 그대로 검증합니다 |
| `--json` | JSON 객체 하나를 출력합니다. `--check`나 `--yes`가 필요합니다 |
| `--source DIRECTORY` | GitHub 대신 로컬 Git 저장소를 사용합니다 |

JSON의 `status`는 `available`, `current`, `ahead`, `no-releases` 중 하나이며 설치한 뒤에는 `updated`입니다. 프리뷰 채널에서는 `stage`도 포함합니다. 확인에 성공하면 업데이트가 있어도 종료 코드는 0입니다.

### 릴리스 채널

채널은 업데이트할 때 어떤 릴리스를 후보로 삼을지 정합니다. 각 채널은 표에서 위에 있는 채널의 릴리스를 모두 포함합니다.

| 채널 | 추가되는 릴리스 | 태그 예시 |
| --- | --- | --- |
| `stable`(기본값) | 정식 릴리스 | `v0.3.0` |
| `preview` | 첫 식별자가 `alpha`, `beta`, `preview`, `rc`인 사전 릴리스 | `v0.3.0-preview.10` |
| `snapshot` | 첫 식별자가 `snapshot`인 사전 릴리스 | `v0.4.0-snapshot.20261230.1` |

```sh
tomorivictl channel
tomorivictl channel set preview
tomorivictl update --channel snapshot --check
```

첫 명령은 저장된 채널을 출력하고, `channel set`은 이후 업데이트에 사용할 채널을 바꿉니다. 둘 다 `--json`을 지원하며 네트워크를 쓰지 않습니다. `update --channel`은 이번 실행에만 적용되고 저장된 채널은 바꾸지 않습니다. 편집기에서는 `:TomoriVersion`에서 `h`를 눌러 저장할 채널을 고릅니다. 채널을 바꿔도 새 릴리스를 자동으로 찾지는 않으므로 업데이트를 다시 확인해야 합니다.

#### 프리뷰 단계

프리뷰 채널의 단계는 업데이트 후보로 삼을 사전 릴리스의 최소 성숙도를 정합니다. 정식 릴리스는 항상 포함하고 스냅샷은 항상 제외합니다.

| 단계 | 후보가 되는 사전 릴리스 |
| --- | --- |
| `alpha`(기본값) | `alpha`, `beta`, `rc`, `preview` |
| `beta` | `beta`, `rc` |
| `rc` | `rc` |

```sh
tomorivictl channel set preview beta
tomorivictl update --channel preview --stage rc --check
```

첫 명령은 채널과 단계를 함께 저장하고, 두 번째 명령은 이번 실행에만 적용됩니다. 단계를 생략한 `channel set preview`와 `update --channel preview`는 저장된 단계와 관계없이 `alpha`를 사용합니다. `--channel` 없이 `--stage`만 쓰려면 저장된 채널이 `preview`여야 합니다. 다른 채널에는 단계가 없습니다.

`tomorivictl channel`은 `preview`만 출력합니다. 단계는 `tomorivictl status`나 `tomorivictl channel --json`으로 확인합니다. `:TomoriVersion`에서 `preview`를 고르면 단계를 선택하는 목록이 이어서 열리며, 여기서 취소하면 저장된 설정을 유지합니다.

채널 이름 `beta`는 `preview`의 이전 이름이며 베타 단계를 뜻하지 않습니다. `channel set beta`는 `preview` 채널의 `alpha` 단계를 선택합니다. 베타 이상만 받으려면 `channel set preview beta`를 사용합니다.

#### 버전 순서

업데이트는 날짜가 아니라 [유의적 버전](https://semver.org/lang/ko/) 순서로 채널과 단계에 맞는 가장 높은 버전을 선택합니다. 예를 들어 `0.4.0-rc.1`, `0.4.0-snapshot.20261230.1`, `0.4.0` 순으로 높아집니다. 더 낮은 버전은 설치하지 않습니다. 바꾼 채널이나 단계의 가장 높은 릴리스가 설치된 버전보다 낮으면 상태가 `ahead`로 표시되고, 조건에 맞는 더 높은 릴리스가 나올 때까지 현재 버전을 유지합니다.

스냅샷은 브랜치의 최신 상태가 아니라 고정된 릴리스 태그이며, 다른 릴리스와 마찬가지로 신뢰하는 서명이 필요합니다. 채널과 단계는 `$XDG_CONFIG_HOME/tomori-vim/update-channel`에 저장되고 재설치하거나 롤백해도 유지됩니다. 파일 내용이 잘못되었으면 직접 고치거나 삭제합니다. 파일이 없으면 `stable`을 사용합니다.

### 릴리스 신뢰 설정

GitHub에서 업데이트하려면 Git 2.34 이상과 GnuPG(`gpg`)가 `PATH`에 있어야 합니다. 도구 구성 기능은 GnuPG를 설치하지 않습니다. 배포자에게서 ASCII 형식으로 내보낸 OpenPGP 공개 키를 받고, 별도 경로로 키 지문 전체를 대조합니다. 확인한 공개 키를 `$XDG_CONFIG_HOME/tomori-vim/release-keys.asc`에 저장합니다. 기본 경로는 `~/.config/tomori-vim/release-keys.asc`입니다.

이 파일에 있는 키만 신뢰합니다. 개인 키링이나 SSH 서명은 사용하지 않습니다. **신뢰하는 키가 없거나 태그의 GPG 서명이 일치하지 않으면 `--yes`를 지정해도 설치가 중단됩니다.**

`--source`는 네트워크 없이 작동합니다. 디렉터리를 직접 지정하면 그 저장소를 신뢰하는 것으로 보고 서명을 검증하지 않습니다. 저장소에는 릴리스 태그가 있어야 합니다.

```sh
tomorivictl update --source path/to/tomori.vim
```

### 롤백

```sh
tomorivictl status
tomorivictl doctor
tomorivictl rollback
```

업데이트가 실패하면 이전 릴리스가 계속 사용됩니다. `tomorivictl rollback`은 프로필과 언어 선택을 포함해 이전 릴리스로 전환하며, 다시 실행하면 원래 릴리스로 돌아옵니다. 설정, 릴리스 채널, 플러그인, API 키, 신뢰하는 서명 키와 `tomorivictl` 명령 자체는 바꾸지 않습니다.

## 현재 제한

- Linux와 macOS만 지원합니다. macOS에서는 Apple Silicon이 필요하며 Rosetta는 지원하지 않습니다.
- 자동 테스트는 Homebrew, 키체인, choco-pi와 AI 제공자를 대체 프로그램으로 시험합니다. 사용자의 Mac에서 실제 서비스가 작동하는지는 확인하지 않습니다.
- choco-pi 로그인 방식은 독립 설치본의 SDK가 로컬에서 인식하는 모델을 지원합니다. 확장 기능 전용 모델은 표시되지 않을 수 있습니다. 목록에 있어도 계정의 사용 권한이나 잔여 한도까지 확인한 것은 아닙니다.
- 제거 명령은 없으며 업데이트는 자동으로 실행되지 않습니다.

## 개발

```sh
make test
```

`make test`는 GNU/Linux에서 실행합니다. 테스트에는 ShellCheck, Git, GNU coreutils, findutils, sed, tar, gzip과 Neovim 0.12가 필요합니다. 임시 디렉터리에 설치해 실행하고 choco-pi, Ruff, Homebrew와 시스템 자격 증명 저장소는 대체 프로그램을 사용하므로 네트워크와 API 키가 필요 없습니다. `sh tests/features.sh NAME`은 `tests/features`의 파일 하나를 실행합니다. 다른 Neovim 실행 파일로 테스트하려면 `make test NVIM_BIN=/path/to/nvim`을 실행합니다.

Apple Silicon Mac에서는 Rosetta를 사용하지 않는 터미널에서 `make macos`를 실행합니다. Neovim 0.12와 Git이 필요하며 GNU 도구는 필요 없습니다. 네트워크를 차단한 샌드박스에서 설치, 업데이트, 롤백을 시험하고, 도구 구성과 키체인 접근은 대체 프로그램으로 시험합니다. 키체인 테스트 중 하나는 작은 프로그램을 컴파일하므로 Xcode Command Line Tools가 없으면 건너뜁니다. `make test`를 대체하지는 않습니다.

GNU/Linux에서 `make web-installer`는 네트워크 없이 현재 소스로 공개용 단일 파일 `dist/install.sh`와 `dist/install.sh.sha256`을 만듭니다.

### 릴리스 배포

1. `lua/tomori/VERSION`을 새 버전으로 바꿉니다. `0.2.0`이나 `0.2.0-rc.1`처럼 `v` 없이 적습니다. 빌드 메타데이터(`+...`)는 사용할 수 없습니다. 소문자로 쓴 사전 릴리스의 첫 식별자가 [채널](#릴리스-채널)과 [프리뷰 단계](#프리뷰-단계)를 결정하며, 표에 없는 식별자를 쓴 버전은 `--version`으로만 선택할 수 있습니다.
2. GNU/Linux에서 `make test`를 실행하고 변경을 커밋합니다.
3. 같은 버전의 주석 태그를 만들고 GPG로 서명합니다.

   ```sh
   git -c gpg.format=openpgp tag -s v0.2.0 -m 'tomori.vim 0.2.0'
   ```

4. 이전 버전이 설치된 환경에서 `tomorivictl update --version 0.2.0 --source path/to/tomori.vim`으로 시험합니다. 이 방법으로는 서명을 시험할 수 없습니다.
5. 커밋과 태그를 푸시합니다. 공개한 태그는 옮기지 말고 새 버전을 배포합니다.
6. 해당 태그에서 릴리스 워크플로를 직접 실행합니다. 태그를 푸시하는 것만으로는 아무것도 배포되지 않습니다. 필요한 GitHub 설정, 워크플로, 웹사이트 배포는 [배포 안내서(영어)](docs/delivery.md)에 있습니다.

서명 키의 공개 키는 사용자가 이 저장소와 별개로 확인할 수 있는 곳에 공개합니다. 개인 키는 저장소에 넣지 않습니다.

## 라이선스

tomori.vim에는 [Apache License 2.0](LICENSE)이 적용됩니다. [이용 약관](installer/legal/TERMS.ko.md)은 라이선스에 제한을 추가하지 않습니다. 두 문서 모두 제3자의 이름, 상표, 캐릭터, 그림에 관한 권리를 부여하지 않습니다. 직접 추가하는 플러그인, 도구, 서비스에는 각각의 약관이 적용됩니다.
