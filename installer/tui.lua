-- Setup screens for install.sh, in Korean and English. They only collect choices:
-- manager.lua describes the plan and performs the installation in a child
-- process, so every way of installing follows the same checks.

local api = vim.api
local uv = vim.uv
local NAMESPACE = api.nvim_create_namespace('tomori_setup')
local FOCUS = api.nvim_create_namespace('tomori_setup_focus')
local ITEMS = api.nvim_create_namespace('tomori_setup_items')
local MAX_WIDTH = 76
-- The step rail is shown if a full-width page still fits beside it.
local RAIL_WIDTH, RAIL_COLUMNS, RAIL_LINES = 28, 110, 24
local SCROLL_LINES = 3
local INSTALLER = vim.fs.dirname(uv.fs_realpath(debug.getinfo(1, 'S').source:sub(2)))
local SOURCE = vim.fs.dirname(INSTALLER)
local agreements = dofile(INSTALLER .. '/agreements.lua')

-- The names of the supported systems. macOS is supported only by native Apple
-- silicon builds of Neovim. An Intel build reports x86_64, also under Rosetta.
local SYSTEMS = { Linux = 'Linux', Darwin = 'macOS' }
local UNAME = uv.os_uname()
local SYSTEM = UNAME.sysname
local MACOS = SYSTEM == 'Darwin'

-- install.sh reads these exit codes.
local EXIT_CANCELLED, EXIT_FAILED, EXIT_INSTALLED = 0, 1, 10
-- Installed or unchanged, and the setup of missing system tools was chosen. The
-- shell shows that plan and asks again, because the screens never run it.
local EXIT_DEPENDENCIES = 42

-- Steps that show a file of this checkout, if there is one.
local DOCUMENTS = { terms = 'installer/legal/TERMS.md', license = 'LICENSE' }
-- Translations, used instead of the file above in the setup language if present.
local TRANSLATIONS = { terms = { ko = 'installer/legal/TERMS.ko.md' } }

local TOOLS = {
  python = { label = 'Python', commands = { 'ruff', 'ty' } },
  c = { label = 'C', commands = { 'clangd' } },
  cpp = { label = 'C++', commands = { 'clangd' } },
  swift = { label = 'Swift', commands = { 'sourcekit-lsp' } },
  rust = { label = 'Rust', commands = { 'rust-analyzer' } },
  go = { label = 'Go', commands = { 'gopls' } },
  typescript = { label = 'TypeScript', commands = { 'typescript-language-server' } },
}

local TEXT = {
  -- On macOS, a text whose key ends in _macos replaces the one without the ending.
  title = { en = 'tomori.vim setup', ko = 'tomori.vim 설치' },
  steps = { en = 'Setup steps', ko = '설치 단계' },
  welcome = { en = 'Welcome', ko = '시작' },
  terms = { en = 'Terms of use', ko = '이용 약관' },
  license = { en = 'License', ko = '라이선스' },
  requirements = { en = 'Requirements', ko = '요구 사항' },
  profile = { en = 'Profile', ko = '프로필' },
  languages = { en = 'Languages', ko = '언어' },
  features = { en = 'Agent and AI', ko = '에이전트와 AI' },
  review = { en = 'Review', ko = '확인' },
  result = { en = 'Result', ko = '결과' },
  welcome_heading = { en = 'Set up tomori.vim', ko = 'tomori.vim 설치 준비' },
  requirements_heading = { en = 'Check your system', ko = '설치 환경 점검' },
  profile_heading = { en = 'Choose a starting profile', ko = '기본 프로필 선택' },
  languages_heading = { en = 'Choose your development languages', ko = '개발 언어 선택' },
  features_heading = { en = 'Choose optional AI features', ko = '에이전트와 AI 기능 선택' },
  review_heading = { en = 'Review your installation', ko = '설치 내용 확인' },
  result_heading = { en = 'Installation status', ko = '설치 결과' },
  -- Shorter names, used above the page if the full ones do not fit.
  terms_short = { en = 'Terms', ko = '약관' },
  requirements_short = { en = 'Checks', ko = '점검' },
  features_short = { en = 'Agent', ko = '에이전트' },

  keys_move = { en = 'Enter next  Esc back  q cancel  j/k move  l 한국어', ko = 'Enter 다음  Esc 이전  q 취소  j/k 이동  l English' },
  keys_document = {
    en = 'Enter next  Esc back  Space check  End checkbox  q cancel  PgUp/PgDn  l 한국어',
    ko = 'Enter 다음  Esc 이전  Space 선택  End 확인란  q 취소  PgUp/PgDn 이동  l English',
  },
  keys_toggle = {
    en = 'Enter next  Esc back  Space toggle  q cancel  j/k move  l 한국어',
    ko = 'Enter 다음  Esc 이전  Space 선택  q 취소  j/k 이동  l English',
  },
  keys_all = {
    en = 'Enter next  Esc back  Space toggle  a all  n none  q cancel  l 한국어',
    ko = 'Enter 다음  Esc 이전  Space 선택  a 전체  n 해제  q 취소  l English',
  },
  keys_review = {
    en = 'Enter select  y install  Esc back  q cancel  j/k move  l 한국어',
    ko = 'Enter 선택  y 설치  Esc 이전  q 취소  j/k 이동  l English',
  },
  keys_wait = { en = 'Installing. Please wait.', ko = '설치하고 있습니다. 잠시 기다려 주십시오.' },
  keys_done = { en = 'Enter select  q close  l 한국어', ko = 'Enter 선택  q 닫기  l English' },

  welcome_intro = {
    en = 'Choose the language for setup and the terms of use. You can review your choices before installing.',
    ko = '설치 화면과 이용 약관에 사용할 언어를 선택합니다. 설치하기 전에 선택 내용을 다시 확인할 수 있습니다.',
  },
  welcome_safe = {
    en = 'Only your account gets this installation. Your Neovim and shell settings stay unchanged. Downloading tools requires separate confirmation.',
    ko = '현재 사용자 계정에만 설치합니다. 기존 Neovim 설정과 셸 설정은 그대로 유지합니다. 도구를 내려받기 전에는 별도로 확인을 받습니다.',
  },
  apple_silicon_only = {
    en = 'macOS requires an Apple silicon Mac and an arm64 build of Neovim. Intel and Rosetta are not supported.',
    ko = 'macOS에서는 Apple Silicon Mac과 arm64용 Neovim이 필요합니다. Intel과 Rosetta는 지원하지 않습니다.',
  },
  choose_language = { en = 'Setup language', ko = '설치 화면 언어' },

  usage = { en = 'Privacy notes (not part of the terms)', ko = '개인정보 안내 · 약관과 별개입니다' },
  usage_services_note = {
    en = 'If enabled, AI completion sends nearby code to your provider and may incur charges. The choco-pi panel uses its own settings.',
    ko = 'AI 완성을 켜면 커서 주변 코드가 제공자에게 전송되며 요금이 발생할 수 있습니다. choco-pi 패널은 자체 설정을 사용합니다.',
  },
  usage_keys_note = {
    en = 'Setup never asks for or reads API keys. Keys saved in the editor go to the system keyring. Other apps under your account may read them while it is unlocked.',
    ko = '설치기는 API 키를 요청하거나 읽지 않습니다. 편집기에서 저장한 키는 시스템 키링에 보관합니다. 잠금이 풀리면 같은 계정의 다른 앱도 키를 읽을 수 있습니다.',
  },
  usage_keys_note_macos = {
    en = 'Setup never asks for or reads API keys. Keys saved in the editor go to the macOS Keychain. Other apps under your account may read them while it is unlocked.',
    ko = '설치기는 API 키를 요청하거나 읽지 않습니다. 편집기에서 저장한 키는 macOS 키체인에 보관합니다. 잠금이 풀리면 같은 계정의 다른 앱도 키를 읽을 수 있습니다.',
  },

  terms_absent = {
    en = 'This checkout has no TERMS.md, so there are no terms to show or accept. Checking the box only confirms that the information above was read.',
    ko = '이 체크아웃에는 TERMS.md가 없어 표시하거나 동의할 약관이 없습니다. 아래 항목은 위 정보를 읽었다는 확인일 뿐입니다.',
  },
  license_absent = {
    en = 'This checkout has no LICENSE file, so there is no license text to show or accept. Setup does not state what permission exists to use, copy or share this software. Checking the box only confirms that this page was read and records no license agreement.',
    ko = '이 체크아웃에는 LICENSE 파일이 없어 표시하거나 동의할 라이선스가 없습니다. 이 소프트웨어의 사용, 복제, 배포가 허용되는지는 설치 화면에서 안내하지 않습니다. 아래 항목은 이 화면을 읽었다는 확인일 뿐이며 라이선스 동의로 기록되지 않습니다.',
  },
  third_party = { en = 'Other software', ko = '다른 소프트웨어' },
  third_party_note = {
    en = 'Neovim, Git, ripgrep, language tools, plugins and choco-pi are separate software with their own licenses. This page does not cover them or accept their licenses.',
    ko = 'Neovim, Git, ripgrep, 언어 도구, 플러그인, choco-pi는 각각 라이선스가 있는 별도 소프트웨어입니다. 이 화면은 해당 라이선스를 다루지 않으며 동의를 대신하지 않습니다.',
  },
  document = { en = 'Full text of %s', ko = '%s 전문' },
  acknowledge = { en = 'I have read this page', ko = '이 내용을 읽었습니다' },
  accept_terms = { en = 'I accept these terms', ko = '이 약관에 동의합니다' },
  accept_license = { en = 'I accept this license', ko = '이 라이선스에 동의합니다' },
  check_to_continue = {
    en = 'Press Space or click to check. This choice is not saved.',
    ko = 'Space 키나 클릭으로 선택합니다. 선택은 저장되지 않습니다.',
  },
  document_changed = {
    en = 'The file changed after it was accepted. Read it again before installing.',
    ko = '확인한 뒤에 파일이 바뀌었습니다. 설치하기 전에 다시 읽어 주십시오.',
  },
  language_changed = {
    en = 'The setup language changed. Read and accept this page again.',
    ko = '설치 언어가 바뀌었습니다. 이 화면을 읽고 다시 확인해 주십시오.',
  },
  document_unsafe = {
    en = 'Setup cannot continue because %s cannot be shown:',
    ko = '%s 파일을 표시할 수 없어 계속할 수 없습니다.',
  },
  unsafe_type = { en = 'It is not a regular file.', ko = '일반 파일이 아닙니다.' },
  unsafe_size = { en = 'It is larger than 256 KiB.', ko = '256KiB보다 큽니다.' },
  unsafe_empty = { en = 'It is empty.', ko = '내용이 없습니다.' },
  unsafe_encoding = {
    en = 'It is not valid UTF-8 or contains control characters.',
    ko = '올바른 UTF-8이 아니거나 제어 문자가 들어 있습니다.',
  },
  unsafe_read = { en = 'It could not be read.', ko = '읽을 수 없습니다.' },
  decline = { en = 'Decline and cancel', ko = '거부하고 취소' },

  required = { en = 'Required', ko = '필수' },
  optional = { en = 'Optional tools', ko = '선택 도구' },
  ok = { en = 'ok', ko = '정상' },
  problem = { en = 'problem', ko = '문제' },
  found = { en = 'found', ko = '있음' },
  missing = { en = 'not found', ko = '없음' },
  location = { en = 'Install location', ko = '설치 위치' },
  installed_release = { en = 'Installed release', ko = '설치된 릴리스' },
  none = { en = 'none', ko = '없음' },
  choco_pi = { en = 'agent panel and AI completion', ko = '에이전트 패널과 AI 완성에 사용' },
  git = { en = 'source control, plugins and updates', ko = '소스 제어, 플러그인, 업데이트에 사용' },
  rg = { en = 'faster file search', ko = '빠른 파일 검색에 사용' },
  optional_note = {
    en = 'Missing optional tools do not block setup. On the review screen you can choose to install them separately.',
    ko = '선택 도구가 없어도 설치할 수 있습니다. 필요한 도구는 마지막 확인 화면에서 추가로 구성할 수 있습니다.',
  },
  optional_note_macos = {
    en = 'Missing optional tools do not block setup. On the review screen you can choose to install them separately with an existing Homebrew in /opt/homebrew. Git, clangd and sourcekit-lsp in /usr/bin need the Xcode Command Line Tools (xcode-select --install).',
    ko = '선택 도구가 없어도 설치할 수 있습니다. 필요한 도구는 마지막 확인 화면에서 /opt/homebrew에 이미 설치된 Homebrew로 추가할 수 있습니다. /usr/bin의 Git, clangd, sourcekit-lsp를 사용하려면 Xcode Command Line Tools가 필요합니다(xcode-select --install).',
  },
  blocked = {
    en = 'Setup cannot continue until this problem is resolved:',
    ko = '다음 문제를 해결해야 계속할 수 있습니다.',
  },
  continue = { en = 'Continue', ko = '계속' },
  check_again = { en = 'Check again', ko = '다시 확인' },

  profile_intro = {
    en = 'You can change languages and features in the next two steps.',
    ko = '다음 두 단계에서 언어와 기능을 개별적으로 바꿀 수 있습니다.',
  },
  minimal = { en = 'Editor only. No language tools, agent or AI.', ko = '편집기만 사용합니다. 언어 도구, 에이전트, AI가 없습니다.' },
  developer = { en = 'All languages. No agent or AI.', ko = '모든 언어를 지원합니다. 에이전트와 AI는 없습니다.' },
  agentic = { en = 'All languages, agent panel and AI completion.', ko = '모든 언어, 에이전트 패널, AI 완성을 제공합니다.' },
  profile_note = {
    en = 'No profile starts an agent, calls an AI service or reads credentials.',
    ko = '어떤 프로필도 에이전트를 시작하거나 AI 서비스를 호출하거나 자격 증명을 읽지 않습니다.',
  },
  selection_problem = {
    en = 'The installed selection could not be read, so the defaults are shown.',
    ko = '설치된 선택 내용을 읽을 수 없어 기본값을 표시합니다.',
  },

  languages_intro = {
    en = 'Select languages for formatting and language server support.',
    ko = '코드 서식과 언어 서버를 사용할 언어를 선택합니다.',
  },
  languages_note = {
    en = 'You can add missing tools at review. Language servers may run project code. For trusted projects, type enable when prompted or turn them on in settings.',
    ko = '없는 도구는 확인 화면에서 추가할 수 있습니다. 언어 서버는 프로젝트 코드를 실행할 수 있으므로 신뢰하는 프로젝트에서만 켜십시오. 도구 구성 중 enable을 입력하거나 편집기 설정에서 켤 수 있습니다.',
  },

  features_intro = {
    en = 'Selected features stay off until you use them in the editor.',
    ko = '기능을 선택해도 편집기에서 직접 켜기 전에는 실행되지 않습니다.',
  },
  agent = { en = 'choco-pi agent panel', ko = 'choco-pi 에이전트 패널' },
  agent_note = {
    en = 'A terminal panel. choco-pi starts only when the panel is opened.',
    ko = '터미널 패널입니다. 패널을 열 때만 choco-pi를 시작합니다.',
  },
  completion = { en = 'Inline AI completion', ko = '인라인 AI 완성' },
  completion_note = {
    en = 'Off until enabled in the editor. When used, code near the cursor is sent to the chosen AI provider.',
    ko = '편집기에서 켤 때까지 꺼져 있습니다. 사용하면 커서 주변 코드를 선택한 AI 제공자에게 보냅니다.',
  },
  features_note = {
    en = 'Setup never asks for API keys.',
    ko = '설치 과정에서 API 키를 묻지 않습니다.',
  },

  customized = { en = '%s (customized)', ko = '%s (변경됨)' },
  review_selection = { en = 'Selection', ko = '선택 내용' },
  review_target = { en = 'Release and files', ko = '릴리스와 파일' },
  on_request = { en = 'available on request', ko = '요청할 때 사용' },
  not_included = { en = 'not included', ko = '포함하지 않음' },
  release = { en = 'Release', ko = '릴리스' },
  replaces = { en = 'Replaces', ko = '교체할 릴리스' },
  files = { en = 'Files', ko = '파일' },
  launcher = { en = 'Launcher', ko = '실행 파일' },
  create = { en = 'new', ko = '새로 만듦' },
  update = { en = 'updated', ko = '업데이트' },
  keep = { en = 'unchanged', ko = '변경 없음' },
  settings = { en = 'Settings', ko = '설정' },
  settings_kept = { en = '%s (not modified)', ko = '%s (변경 없음)' },
  up_to_date = {
    en = 'This release and selection are already installed. There is nothing to do.',
    ko = '같은 릴리스와 선택 내용이 이미 설치되어 있습니다. 변경할 내용이 없습니다.',
  },
  back = { en = 'Back to change', ko = '이전 화면으로' },
  install = { en = 'Install', ko = '설치' },
  install_tools = { en = 'Install and set up tools', ko = '설치 후 도구 구성' },
  install_tools_note = {
    en = 'The first install option sets up only the editor. Tool downloads require separate confirmation.',
    ko = '‘설치’를 선택하면 편집기만 설치합니다. 도구는 별도 확인 후 내려받습니다.',
  },
  missing_tools = { en = 'Tools not found', ko = '없는 도구' },
  cancel = { en = 'Cancel', ko = '취소' },
  close = { en = 'Close', ko = '닫기' },
  back_to_review = { en = 'Back to review', ko = '확인 화면으로' },
  dependencies_note = {
    en = 'Tools not found: %s. Setting them up closes these screens, and the terminal asks before installing anything. Turning on language servers requires separate confirmation.',
    ko = '없는 도구: %s\n도구 구성을 선택하면 이 화면을 닫고, 설치하기 전에 터미널에서 확인을 받습니다. 언어 서버를 켤 때는 별도로 확인을 받습니다.',
  },
  dependencies_note_macos = {
    en = 'Tools not found: %s. Setting them up closes these screens, and the terminal asks before installing anything. Installing choco-pi and turning on language servers each require separate confirmation. Homebrew must already be in /opt/homebrew and on PATH; setup does not install it.',
    ko = '없는 도구: %s\n도구 구성을 선택하면 이 화면을 닫고, 설치하기 전에 터미널에서 확인을 받습니다. choco-pi를 설치할 때와 언어 서버를 켤 때는 각각 별도로 확인을 받습니다. Homebrew는 /opt/homebrew에 미리 설치되어 있고 PATH에 있어야 합니다. 설치기는 Homebrew를 설치하지 않습니다.',
  },
  dependencies = { en = 'Set up tools', ko = '도구 구성' },

  installing = {
    en = 'Copying files and testing that the editor starts.',
    ko = '파일을 복사하고 편집기가 시작되는지 검사하고 있습니다.',
  },
  installed = { en = 'Installation complete.', ko = '설치를 마쳤습니다.' },
  start_with = { en = 'Start the editor with:', ko = '편집기 실행 명령:' },
  not_on_path = {
    en = '%s is not on PATH. Add it to the shell configuration to use the short command.',
    ko = 'PATH에 다음 디렉터리가 없습니다: %s\n짧은 명령을 사용하려면 셸 설정에 추가하십시오.',
  },
  rollback_note = {
    en = 'The previous release can be restored with: tomorivictl self rollback',
    ko = '이전 릴리스로 되돌리는 명령: tomorivictl self rollback',
  },
  failed = {
    en = 'Installation failed. Changes made by this attempt were undone.',
    ko = '설치하지 못했습니다. 이번 시도에서 바꾼 내용은 되돌렸습니다.',
  },
  interrupted = {
    en = 'The installer stopped unexpectedly. Run ./install.sh --check before trying again.',
    ko = '설치 프로그램이 예기치 않게 중단되었습니다. 다시 시도하기 전에 ./install.sh --check를 실행하십시오.',
  },
}

local STEPS = { 'welcome', 'terms', 'license', 'requirements', 'profile', 'languages', 'features', 'review', 'result' }

local state = {
  language = 'en',
  step = 1,
  focus = 1,
  -- The options given to install.sh apply until the first successful check.
  options = {},
  -- Results of looking up commands on PATH, kept while a screen is open.
  tools = {},
  -- The files behind the terms and license screens as last read, and the ones
  -- that were accepted. Both are kept in memory only.
  documents = {},
  accepted = {},
  -- Text keys that tell why an accepted document has to be accepted again.
  reasons = {},
  items = {},
  buttons = {},
  margin = 0,
  width = 0,
  -- Clicks count only after the current screen has started waiting for input.
  ready = false,
  pressed = nil,
}

local screens = {}
-- The footer keys that can also be clicked. Installing is not one of them.
local footer_actions = {}
local buffer, render, go

local function tr(key, ...)
  local text = (MACOS and TEXT[key .. '_macos'] or TEXT[key])[state.language]
  return select('#', ...) > 0 and text:format(...) or text
end

-- Documents -------------------------------------------------------------------

-- Reads a document again. Acceptance is valid only for the text that was shown.
local function refresh_document(name)
  local file = (TRANSLATIONS[name] or {})[state.language]
  local document = file and agreements.read(SOURCE .. '/' .. file)
  -- Only a missing translation is replaced. An unsafe one stops the setup.
  if not document or document.status == 'absent' then
    file = DOCUMENTS[name]
    document = agreements.read(SOURCE .. '/' .. file)
  end
  document.file = file
  local accepted = state.accepted[name]
  if accepted and not vim.deep_equal(accepted, document) then
    state.accepted[name] = nil
    state.reasons[name] = 'document_changed'
  end
  state.documents[name] = document
  return state.accepted[name] ~= nil
end

-- Consent given in one language does not carry over to the text of another.
local function set_language(language)
  if language == state.language then
    return false
  end
  state.language = language
  for name in pairs(state.accepted) do
    state.reasons[name] = 'language_changed'
  end
  state.accepted = {}
  local step = STEPS[state.step]
  if DOCUMENTS[step] then
    refresh_document(step)
    state.reminded, state.opened, state.focus = false, true, 1
  end
  return true
end

-- Returns the first step whose document has not been accepted as it is now.
local function unaccepted_step()
  for index, name in ipairs(STEPS) do
    if DOCUMENTS[name] and not refresh_document(name) then
      return index
    end
  end
end

-- Manager ---------------------------------------------------------------------

local function manager_command(mode, options)
  local command = { vim.v.progpath, '-n', '-i', 'NONE', '-u', 'NONE', '-l', INSTALLER .. '/manager.lua', 'install', mode, SOURCE }
  return vim.list_extend(command, options)
end

local function selection_options()
  local choice = state.choice
  if not choice then
    return state.options
  end
  return {
    'profile=' .. choice.profile,
    'languages=' .. (#choice.languages > 0 and table.concat(choice.languages, ',') or 'none'),
    'agent=' .. (choice.agent and 'on' or 'off'),
    'completion=' .. (choice.completion and 'on' or 'off'),
  }
end

local function error_text(result)
  local detail = vim.trim((result.stderr or ''):gsub('\r', '')):gsub('^tomori%.vim: ', '')
  return detail ~= '' and detail or ('exit status %d, signal %d'):format(result.code, result.signal)
end

-- Refreshes the plan. On failure the plan is nil and state.problem has details.
local function refresh_plan()
  local result = vim.system(manager_command('describe', selection_options()), { text = true, timeout = 20000 }):wait()
  local ok, plan = pcall(vim.json.decode, result.stdout or '')
  if result.code ~= 0 or not ok then
    state.plan, state.problem = nil, error_text(result)
    return false
  end
  state.plan, state.problem = plan, nil
  if not state.choice then
    state.choice = plan.selection
    state.selection_problem = plan.selection_problem ~= nil
  end
  return true
end

-- With tools, a successful installation closes the screens and hands over to the
-- shell, which asks again before it sets up any tool.
local function start_installation(tools)
  local plan = state.plan
  if state.process or not plan or plan.up_to_date then
    return
  end
  local unaccepted = unaccepted_step()
  if unaccepted then
    go(unaccepted)
    return
  end
  local options = selection_options()
  -- The release identifier covers the source and the selection, so the manager
  -- can refuse anything that differs from the reviewed plan.
  table.insert(options, 'release=' .. plan.id)
  state.outcome = nil
  state.process = vim.system(manager_command('non-interactive', options), { text = true }, function(result)
    vim.schedule(function()
      state.process = nil
      state.outcome = {
        ok = result.code == 0 and result.signal == 0,
        interrupted = result.signal ~= 0,
        detail = error_text(result),
      }
      state.focus = 1
      if state.outcome.ok and tools then
        vim.cmd.cquit(EXIT_DEPENDENCIES)
      end
      render()
    end)
  end)
  go(#STEPS)
end

local function quit()
  -- An installation in progress is left to finish or to undo its own changes.
  if state.process then
    return
  end
  if state.outcome then
    vim.cmd.cquit(state.outcome.ok and EXIT_INSTALLED or EXIT_FAILED)
  elseif STEPS[state.step] == 'review' and state.plan and state.plan.up_to_date then
    vim.cmd.cquit(EXIT_INSTALLED)
  end
  vim.cmd.cquit(EXIT_CANCELLED)
end

local function set_up_dependencies()
  local unchanged = STEPS[state.step] == 'review' and state.plan and state.plan.up_to_date
  if not state.process and (state.outcome and state.outcome.ok or unchanged) then
    vim.cmd.cquit(EXIT_DEPENDENCIES)
  end
end

-- Drawing ---------------------------------------------------------------------

local function define_highlights()
  local groups = {
    Normal = { fg = '#c7d2e2', bg = '#10151f', ctermfg = 252, ctermbg = 233 },
    EndOfBuffer = { fg = '#10151f', ctermfg = 233 },
    TomoriSetupCursor = { fg = '#10151f', bg = '#74c9ff', bold = true, ctermfg = 233, ctermbg = 117 },
    TomoriSetupBar = { fg = '#91a4bd', bg = '#0c111a', ctermfg = 109, ctermbg = 232 },
    TomoriSetupBarStrong = { fg = '#e3ebf6', bg = '#0c111a', bold = true, ctermfg = 255, ctermbg = 232 },
    TomoriSetupBrand = { fg = '#ffffff', bg = '#397bd8', bold = true, ctermfg = 231, ctermbg = 25 },
    -- Footer entries that can be clicked, with the key set apart from its action.
    TomoriSetupButton = { fg = '#c7d2e2', bg = '#1b2637', ctermfg = 252, ctermbg = 236 },
    TomoriSetupKey = { fg = '#74c9ff', bg = '#1b2637', bold = true, ctermfg = 117, ctermbg = 236 },
    -- Buttons on a page: resting, resting main action and focused.
    TomoriSetupAction = { fg = '#c7d2e2', bg = '#1b2637', ctermfg = 252, ctermbg = 236 },
    TomoriSetupPrimary = { fg = '#74c9ff', bg = '#1b2637', bold = true, ctermfg = 117, ctermbg = 236 },
    TomoriSetupActive = { fg = '#ffffff', bg = '#397bd8', bold = true, ctermfg = 231, ctermbg = 25 },
    -- Steps as underlined labels, or as plain segments if the labels do not fit.
    TomoriSetupStepDone = { fg = '#82d5bb', sp = '#82d5bb', underline = true, ctermfg = 115 },
    TomoriSetupStepNow = { fg = '#e3ebf6', sp = '#74c9ff', bold = true, underline = true, ctermfg = 255 },
    TomoriSetupStepTodo = { fg = '#91a4bd', sp = '#34445c', underline = true, ctermfg = 109 },
    TomoriSetupStepFailed = { fg = '#fc8697', sp = '#fc8697', bold = true, underline = true, ctermfg = 210 },
    TomoriSetupBarDone = { bg = '#82d5bb', ctermbg = 115 },
    TomoriSetupBarNow = { bg = '#74c9ff', ctermbg = 117 },
    TomoriSetupBarTodo = { bg = '#34445c', ctermbg = 238 },
    TomoriSetupBarFailed = { bg = '#fc8697', ctermbg = 210 },
    TomoriSetupRail = { fg = '#91a4bd', bg = '#0c111a', ctermfg = 109, ctermbg = 232 },
    TomoriSetupRailRow = { fg = '#e3ebf6', bg = '#253c55', bold = true, ctermfg = 255, ctermbg = 24 },
    TomoriSetupRailText = { fg = '#c7d2e2', ctermfg = 252 },
    TomoriSetupRailRule = { fg = '#34445c', ctermfg = 238 },
    TomoriSetupChipDone = { fg = '#82d5bb', bg = '#1b2637', bold = true, ctermfg = 115, ctermbg = 236 },
    TomoriSetupChipNow = { fg = '#ffffff', bg = '#397bd8', bold = true, ctermfg = 231, ctermbg = 25 },
    TomoriSetupChipFailed = { fg = '#10151f', bg = '#fc8697', bold = true, ctermfg = 233, ctermbg = 210 },
    TomoriSetupHeading = { fg = '#e3ebf6', bold = true, ctermfg = 255 },
    TomoriSetupSection = { fg = '#74c9ff', bold = true, ctermfg = 117 },
    TomoriSetupTitle = { fg = '#f2f7ff', bg = '#20334b', bold = true, ctermfg = 231, ctermbg = 24 },
    TomoriSetupMuted = { fg = '#aabbd1', ctermfg = 250 },
    TomoriSetupChoice = { fg = '#dbe6f6', ctermfg = 254 },
    TomoriSetupDocument = { fg = '#dae4f2', bg = '#161f2e', ctermfg = 254, ctermbg = 235 },
    TomoriSetupChapter = { fg = '#80d7ff', bg = '#161f2e', bold = true, ctermfg = 117, ctermbg = 235 },
    TomoriSetupFocus = { bg = '#253c55', ctermbg = 24 },
    TomoriSetupOk = { fg = '#82d5bb', ctermfg = 115 },
    TomoriSetupWarn = { fg = '#ffb183', ctermfg = 216 },
    TomoriSetupError = { fg = '#fc8697', ctermfg = 210 },
  }
  for name, definition in pairs(groups) do
    api.nvim_set_hl(0, name, definition)
  end
end

-- Wraps by display width. Text without spaces, such as a path, is split anywhere.
local function wrap(text, width)
  local lines, line = {}, ''
  for word in text:gmatch('%S+') do
    local joined = line == '' and word or line .. ' ' .. word
    if vim.fn.strdisplaywidth(joined) <= width then
      line = joined
    else
      if line ~= '' then
        table.insert(lines, line)
      end
      line = ''
      for _, character in ipairs(vim.fn.split(word, '\\zs')) do
        if line ~= '' and vim.fn.strdisplaywidth(line .. character) > width then
          table.insert(lines, line)
          line = ''
        end
        line = line .. character
      end
    end
  end
  table.insert(lines, line)
  return lines
end

local function pad(text, width)
  return text .. (' '):rep(math.max(1, width - vim.fn.strdisplaywidth(text)))
end

local function item_label(item)
  return (item.mark and item.mark() or '') .. item.label
end

-- The padding lets the focus cover the width of the page.
local function item_text(item)
  return pad((item.index == state.focus and ' > ' or '   ') .. item_label(item), state.width)
end

local function new_page(width)
  local page = { lines = {}, marks = {}, items = {} }

  function page.line(text, group)
    table.insert(page.lines, text or '')
    if group then
      table.insert(page.marks, { line = #page.lines, from = 0, to = #text, group = group })
    end
  end

  function page.heading(text)
    for _, line in ipairs(wrap(text, math.max(2, width - 4))) do
      page.line(pad('  ' .. line, width), 'TomoriSetupTitle')
      table.insert(page.marks, { line = #page.lines, from = 0, to = 1, group = 'TomoriSetupBarNow' })
    end
  end

  function page.text(text, group, indent)
    local prefix = (' '):rep(indent or 1)
    for paragraph in vim.gsplit(text, '\n', { plain = true }) do
      for _, line in ipairs(wrap(paragraph, math.max(2, width - #prefix - 1))) do
        page.line(prefix .. line, group)
      end
    end
  end

  -- Reflow only the simple title and numbered paragraphs used by the bundled
  -- terms. An unfamiliar structure must still be readable as a literal file.
  function page.terms(text)
    local blocks = vim.split(vim.trim(text), '\n\n', { plain = true })
    local title = blocks[1]:match('^# ([^\n]+)$')
    if not title or #blocks < 2 then
      return false
    end
    local sections = {}
    for i = 2, #blocks do
      local heading, prose = blocks[i]:match('^(%d+%. [^\n]+)\n(.+)$')
      if not heading or prose:find('\n%s') or prose:find('\n%d+%. ') then
        return false
      end
      table.insert(sections, { heading, prose })
    end
    page.heading(title)
    local function paragraph(text, group)
      for _, line in ipairs(wrap(text, math.max(2, width - 4))) do
        page.line(pad('  ' .. line, width), group)
      end
    end
    for _, section in ipairs(sections) do
      paragraph('', 'TomoriSetupDocument')
      paragraph(section[1], 'TomoriSetupChapter')
      paragraph(section[2], 'TomoriSetupDocument')
    end
    paragraph('', 'TomoriSetupDocument')
    return true
  end

  -- Licenses and other documents keep their line breaks and relative indentation.
  function page.document(text)
    local inner = math.max(2, width - 2)
    local function add(line)
      local chapter = line:match('^%s*%d+%.%s') or line:match('^%s*Apache License%s*$')
      page.line(pad(' ' .. line, width), chapter and 'TomoriSetupChapter' or 'TomoriSetupDocument')
    end
    local rows, shared = {}, math.huge
    for line in vim.gsplit(text:gsub('%s+$', ''), '\n', { plain = true }) do
      line = line:gsub('%s+$', '')
      while line:find('\t', 1, true) do
        local before, after = line:match('^([^\t]*)\t(.*)$')
        line = before .. (' '):rep(8 - vim.fn.strdisplaywidth(before) % 8) .. after
      end
      table.insert(rows, line)
      if line ~= '' then
        shared = math.min(shared, #line:match('^ *'))
      end
    end
    add('')
    for _, line in ipairs(rows) do
      line = line:sub(shared + 1)
      if vim.fn.strdisplaywidth(line) <= inner then
        add(line)
      else
        local indent = (' '):rep(math.min(#line:match('^ *'), math.floor(inner / 3)))
        for _, part in ipairs(wrap(line, inner - #indent)) do
          add(indent .. part)
        end
      end
    end
    add('')
  end

  -- Stack long values instead of reducing a path to a few characters per row.
  function page.row(label, value, group)
    local column = math.min(26, math.floor(width * 0.38))
    if vim.fn.strdisplaywidth(label) + 4 > column or (width < 52 and vim.fn.strdisplaywidth(value) >= width - column) then
      page.text(label, 'TomoriSetupMuted', 2)
      page.text(value, group, 4)
      return
    end
    for index, line in ipairs(wrap(value, math.max(2, width - column - 1))) do
      local before = index == 1 and pad('   ' .. label, column) or (' '):rep(column)
      page.line(before .. line)
      if index == 1 then
        table.insert(page.marks, { line = #page.lines, from = 0, to = #before, group = 'TomoriSetupMuted' })
      end
      table.insert(page.marks, { line = #page.lines, from = #before, to = #before + #line, group = group or 'Normal' })
    end
  end

  -- Actions: enter runs on Enter, toggle on Space, focused whenever focus moves.
  -- focused returns true if the whole page has to be drawn again. mark returns
  -- the current check mark, so that a change needs only the line of the item.
  -- next is set if enter does nothing but open the next screen.
  -- An item without a mark is a button, and primary sets off the main one. spans
  -- colors parts of a label, given as byte offsets.
  function page.item(label, item)
    item.label = label
    table.insert(page.items, item)
    item.index = #page.items
    page.line(item_text(item))
    item.line = #page.lines
  end

  return page
end

local function escape_statusline(text)
  return (text:gsub('%%', '%%%%'))
end

local function clamp(value, low, high)
  return math.max(low, math.min(value, high))
end

local function write_lines(first, last, lines)
  vim.bo[buffer].modifiable = true
  api.nvim_buf_set_lines(buffer, first, last, false, lines)
  vim.bo[buffer].modifiable = false
  vim.bo[buffer].modified = false
end

-- Colors exactly the cells that react to a click, apart from the focused row.
local function decorate(item)
  local row, column = item.line - 1, state.margin + 3
  api.nvim_buf_clear_namespace(buffer, ITEMS, row, row + 1)
  local function color(from, to, group)
    api.nvim_buf_set_extmark(buffer, ITEMS, row, column + from, { end_col = column + to, hl_group = group })
  end
  local mark = item.mark and item.mark()
  if not mark then
    local resting = item.primary and 'TomoriSetupPrimary' or 'TomoriSetupAction'
    color(0, #item.label, item.index == state.focus and 'TomoriSetupActive' or resting)
    return
  end
  local chosen = mark:find('[*x]') ~= nil
  color(0, #mark, chosen and 'TomoriSetupSection' or 'TomoriSetupMuted')
  local name = item.spans and item.spans[1] and item.spans[1].from or #item.label
  color(#mark, #mark + name, chosen and 'TomoriSetupHeading' or 'TomoriSetupChoice')
  for _, span in ipairs(item.spans or {}) do
    color(#mark + span.from, #mark + span.to, span.group)
  end
end

local function draw_item(item)
  local text = (' '):rep(state.margin) .. item_text(item)
  if api.nvim_buf_get_lines(buffer, item.line - 1, item.line, false)[1] ~= text then
    -- Replacing a line moves its marks, so they have to be removed first.
    api.nvim_buf_clear_namespace(buffer, ITEMS, item.line - 1, item.line)
    write_lines(item.line - 1, item.line, { text })
    decorate(item)
  end
end

-- The window height without the title bar, and the last useful top line.
local function view_limits()
  local height = math.max(1, api.nvim_win_get_height(0) - 1)
  return height, math.max(1, api.nvim_buf_line_count(buffer) - height + 1)
end

-- Scrolls to a top line. The cursor stays on the focused item while that is
-- visible. Otherwise it has to be on a visible line, or Neovim would scroll back.
local function set_view(top)
  local item = state.items[state.focus]
  local line = item and item.line or 1
  -- Keep the cursor at the beginning of the visible text while reading. At
  -- the bottom edge Neovim scrolls past the opening paragraphs on resize.
  local visible = line >= top and line < top + view_limits() and line or top
  api.nvim_win_set_cursor(0, { visible, item and visible == line and state.margin + 1 or 0 })
  vim.fn.winrestview({ topline = top })
end

-- Tells whether the focused item is above (-1), on (0) or below (1) the screen.
local function focus_side()
  local item = state.items[state.focus]
  local top = vim.fn.line('w0')
  if not item or item.line >= top and item.line < top + view_limits() then
    return 0
  end
  return item.line < top and -1 or 1
end

-- Highlights the focused item. Without reveal the page must not move, because a
-- clicked item has to stay under the pointer. It then keeps the given top line.
local function show_focus(reveal, top)
  local item = state.items[state.focus]
  local line = item and item.line or 1
  if item then
    local text = api.nvim_buf_get_lines(buffer, line - 1, line, false)[1]
    api.nvim_buf_set_extmark(buffer, FOCUS, line - 1, state.margin, {
      id = 1,
      end_col = #text,
      hl_group = 'TomoriSetupFocus',
      priority = 100,
    })
  else
    api.nvim_buf_clear_namespace(buffer, FOCUS, 0, -1)
  end
  top = top or vim.fn.line('w0')
  if reveal then
    local height, last = view_limits()
    local last_control = state.items[#state.items]
    if item and (not item.mark or DOCUMENTS[STEPS[state.step]]) and last_control.line - line < height then
      -- Treat the review actions as one group. Seeing only the safe default
      -- ("Back" or "Close") can make it look like there is no way forward.
      top = math.max(1, last_control.line - height + 1)
    elseif line <= height then
      -- Show the top of the page whenever everything up to the focus fits.
      top = 1
    elseif line >= top + height - 1 then
      -- Show the items that follow as well, such as the other buttons.
      top = clamp(state.items[#state.items].line - height + 2, line - height + 2, line - 1)
    elseif line <= top then
      top = line - 1
    end
    top = clamp(top, 1, math.min(line, last))
  end
  set_view(top)
end

-- The footer names a key and its action, separated from the next by two spaces.
local function draw_footer(text)
  local buttons, parts, column = {}, {}, 2
  for _, hint in ipairs(vim.split(text, '  ', { plain = true })) do
    local width = vim.fn.strdisplaywidth(hint)
    -- A partial button is neither legible nor safe to click.
    if column + width - 1 > vim.o.columns then
      break
    end
    local key = hint:match('^%S+')
    local action = footer_actions[key]
    if key == 'Enter' and not (state.items[1] and state.items[1].next) or key == 'Esc' and state.step == 1 then
      action = nil
    end
    if action then
      table.insert(buttons, { from = column, to = column + width - 1, click = action, repeats = key == 'Enter' })
      local filled = key == 'Enter' and 'TomoriSetupActive'
      table.insert(parts, ('%%#%s#%s%%#%s#%s'):format(
        filled or 'TomoriSetupKey', escape_statusline(key),
        filled or 'TomoriSetupButton', escape_statusline(hint:sub(#key + 1))
      ))
    else
      table.insert(parts, '%#TomoriSetupBar#' .. escape_statusline(hint))
    end
    column = column + width + 2
  end
  state.buttons = buttons
  vim.o.statusline = '%#TomoriSetupBar# ' .. table.concat(parts, '%#TomoriSetupBar#  ') .. '%#TomoriSetupBar#%<'
end

-- Returns Done, Now, Failed or Todo, which end the names of highlight groups.
local function step_state(index)
  if index == state.step and STEPS[index] == 'result' and state.outcome then
    return state.outcome.ok and 'Done' or 'Failed'
  end
  return index < state.step and 'Done' or index == state.step and 'Now' or 'Todo'
end

-- The steps only show progress. They use no block or line characters, because
-- some terminals draw those two cells wide in Korean fonts.
local function step_strip(width)
  local strip, labels, spare = {}, nil, nil
  for _, suffix in ipairs({ '', '_short' }) do
    labels, spare = {}, width - 2 - 2 * (#STEPS - 1)
    for index, name in ipairs(STEPS) do
      labels[index] = tr(TEXT[name .. suffix] and name .. suffix or name)
      spare = spare - vim.fn.strdisplaywidth(labels[index])
    end
    if spare >= 0 then
      break
    end
  end
  local cell = math.max(1, math.floor((width - 2) / #STEPS) - 1)
  for index, name in ipairs(labels) do
    if spare >= 0 then
      local label = name .. (' '):rep(math.floor(spare / #STEPS))
      table.insert(strip, { label, 'TomoriSetupStep' .. step_state(index) })
      table.insert(strip, { '  ' })
    else
      table.insert(strip, { (' '):rep(cell), 'TomoriSetupBar' .. step_state(index) })
      table.insert(strip, { ' ' })
    end
  end
  return strip
end

-- Draws the steps beside the page in a wide terminal and returns the columns
-- they take. A separate window keeps them in place while the page scrolls. It
-- ignores the mouse, so clicks there reach the empty margin of the page.
local function draw_rail()
  if vim.o.columns < RAIL_COLUMNS or vim.o.lines < RAIL_LINES then
    if state.rail then
      api.nvim_win_close(state.rail, true)
      state.rail = nil
    end
    return 0
  end
  state.rail_buffer = state.rail_buffer or api.nvim_create_buf(false, true)
  local lines, marks = { '', '  ' .. tr('steps'), '' }, {}
  local function mark(from, to, group, priority)
    table.insert(marks, { #lines - 1, from, { end_col = to, hl_group = group, priority = priority } })
  end
  for index, name in ipairs(STEPS) do
    local status = step_state(index)
    table.insert(lines, pad(('   %d   %s'):format(index, tr(name)), RAIL_WIDTH))
    if index == state.step then
      mark(0, #lines[#lines], 'TomoriSetupRailRow', 100)
    elseif status == 'Done' then
      mark(5, #lines[#lines], 'TomoriSetupRailText', 100)
    end
    if status ~= 'Todo' then
      mark(2, 5, 'TomoriSetupChip' .. status)
    end
    if index < #STEPS then
      table.insert(lines, '   |')
      mark(3, 4, status == 'Done' and 'TomoriSetupOk' or 'TomoriSetupRailRule')
    end
  end
  api.nvim_buf_set_lines(state.rail_buffer, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(state.rail_buffer, NAMESPACE, 0, -1)
  for _, item in ipairs(marks) do
    api.nvim_buf_set_extmark(state.rail_buffer, NAMESPACE, item[1], item[2], item[3])
  end
  local config = {
    relative = 'editor', row = 1, col = 0, width = RAIL_WIDTH, height = vim.o.lines - 2,
    style = 'minimal', border = 'none', focusable = false, mouse = false, zindex = 10,
  }
  if state.rail then
    api.nvim_win_set_config(state.rail, config)
  else
    state.rail = api.nvim_open_win(state.rail_buffer, false, config)
    vim.wo[state.rail].winhighlight = 'Normal:TomoriSetupRail,NormalFloat:TomoriSetupRail,EndOfBuffer:TomoriSetupRail'
    vim.wo[state.rail].winbar = ''
    vim.wo[state.rail].wrap = false
  end
  return RAIL_WIDTH
end

function render()
  local rail = draw_rail()
  local columns = vim.o.columns - rail
  local width = math.max(4, math.min(MAX_WIDTH, columns - 2))
  state.width = width
  local name = STEPS[state.step]
  -- A document that is being read stays where it is when it is drawn again.
  local opened = state.opened
  local reading = DOCUMENTS[name] ~= nil and (opened or focus_side() ~= 0)
  local position = opened and 0 or (vim.fn.line('w0') - 1) / api.nvim_buf_line_count(buffer)
  state.opened = false
  local page = new_page(width)
  page.line()
  local compact_review = name == 'review' and vim.o.lines < 28
  if vim.o.lines >= 20 and rail == 0 and not compact_review then
    page.line()
  end
  if not DOCUMENTS[name] then
    page.heading(tr(name .. '_heading'))
    if not compact_review then
      page.line()
    end
  end
  local keys = screens[name](page)

  -- Beside the step rail, a page starts a third into the space left by one of
  -- usual length, so that headings stay in place between screens. A page that
  -- needs the space gets it back.
  if rail > 0 then
    local height = vim.o.lines - 2
    local above = clamp(math.min(math.floor((height - 18) / 3), height - #page.lines), 0, 10)
    for _ = 1, above do
      table.insert(page.lines, 1, '')
    end
    for _, entry in ipairs(vim.list_extend(vim.list_slice(page.marks), page.items)) do
      entry.line = entry.line + above
    end
  end

  local margin = rail + math.max(0, math.floor((columns - width) / 2))
  local lines = vim.tbl_map(function(line)
    return line == '' and '' or (' '):rep(margin) .. line
  end, page.lines)
  write_lines(0, -1, lines)
  api.nvim_buf_clear_namespace(buffer, NAMESPACE, 0, -1)
  for _, mark in ipairs(page.marks) do
    api.nvim_buf_set_extmark(buffer, NAMESPACE, mark.line - 1, margin + mark.from, {
      end_col = margin + mark.to,
      hl_group = mark.group,
    })
  end

  if rail == 0 then
    local strip = vim.list_extend({ { (' '):rep(margin + 1) } }, step_strip(width))
    api.nvim_buf_set_extmark(buffer, NAMESPACE, 0, 0, { virt_text = strip, virt_text_pos = 'overlay' })
  end

  state.items = page.items
  state.margin = margin
  state.focus = clamp(state.focus, 1, math.max(1, #page.items))
  vim.tbl_map(decorate, page.items)
  if reading then
    local _, last = view_limits()
    show_focus(false, clamp(math.floor(position * #lines + 0.5) + 1, 1, last))
  else
    -- A new page does not keep the position of the previous one.
    show_focus(true, opened and 1 or nil)
  end

  vim.wo.winbar = ('%%#TomoriSetupBrand# %s %%#TomoriSetupBar#  %d/%d  %%#TomoriSetupBarStrong#%s%%#TomoriSetupBar#'):format(
    escape_statusline(tr('title')), state.step, #STEPS, escape_statusline(tr(name))
  )
  if DOCUMENTS[name] or #lines > view_limits() then
    -- How much of the page has been scrolled, kept up to date by Neovim.
    vim.wo.winbar = vim.wo.winbar .. '%=%P '
  end
  draw_footer(tr(keys))
end

-- Screens ---------------------------------------------------------------------
-- Each function fills a page and returns the key of its footer text.

local function next_step()
  go(state.step + 1)
end

function screens.welcome(page)
  page.text(tr('choose_language'), 'TomoriSetupSection')
  for _, choice in ipairs({ { 'ko', '한국어' }, { 'en', 'English' } }) do
    page.item(choice[2], {
      mark = function()
        return state.language == choice[1] and '(*) ' or '( ) '
      end,
      focused = function()
        return set_language(choice[1])
      end,
      enter = next_step,
      next = true,
    })
  end
  page.line()
  page.text(tr('welcome_intro'))
  page.line()
  page.text(tr('welcome_safe'), 'TomoriSetupMuted')
  return 'keys_move'
end

local function available(command)
  if state.tools[command] == nil then
    state.tools[command] = vim.fn.executable(command) == 1
  end
  return state.tools[command]
end

-- Returns the names of the tools that the selection can use but that are missing.
local function missing_dependencies()
  local choice, names = state.choice, {}
  local function need(command, name)
    name = name or command
    if not available(command) and not vim.list_contains(names, name) then
      table.insert(names, name)
    end
  end
  need('git', 'Git')
  need('rg', 'ripgrep')
  for _, language in ipairs(choice.languages) do
    for _, command in ipairs(TOOLS[language] and TOOLS[language].commands or {}) do
      need(command)
    end
    if language == 'typescript' then
      -- The language server needs the compiler package as well.
      need('tsc', 'typescript')
    end
  end
  if choice.agent or choice.completion then
    need('choco-pi')
  end
  if choice.completion and not MACOS then
    -- API keys are kept in the system keyring. macOS has its own, the Keychain.
    need('secret-tool')
  end
  return #names > 0 and table.concat(names, ', ') or nil
end

-- The offer follows the button that closes the screens, so that the usual way out
-- never starts the setup of tools.

local function dependency_note(page, missing)
  if missing then
    page.text(tr('dependencies_note', missing), 'TomoriSetupMuted')
    page.line()
  end
end

local function dependency_item(page, missing)
  if missing then
    page.item(tr('dependencies'), { enter = set_up_dependencies })
  end
end

-- Enter never checks the box, so holding it cannot accept anything.
local function document_consent(page, name, document)
  local present = document.status == 'present'
  local function continue()
    if state.accepted[name] then
      next_step()
    elseif not state.reminded then
      state.reminded = true
      render()
    end
  end
  page.item(tr(present and 'accept_' .. name or 'acknowledge'), {
    mark = function()
      return state.accepted[name] and '[x] ' or '[ ] '
    end,
    toggle = function()
      state.accepted[name] = not state.accepted[name] and document or nil
      state.reasons[name] = nil
      local button = state.items[2]
      button.primary = state.accepted[name] ~= nil
      decorate(button)
    end,
    enter = continue,
    next = true,
  })
  page.text(tr('check_to_continue'), state.reminded and 'TomoriSetupWarn' or 'TomoriSetupMuted', 7)
  page.line()
  page.item(tr('continue'), { enter = continue, next = true, primary = state.accepted[name] ~= nil })
  page.item(tr(present and 'decline' or 'cancel'), { enter = quit })
  return 'keys_document'
end

-- Put the actual document before the supplementary notes. Keep untrusted files
-- out of the UI and never offer an agreement without the corresponding text.
local function document_page(page, name, notes)
  if state.reasons[name] then
    page.text(tr(state.reasons[name]), 'TomoriSetupWarn')
    page.line()
  end
  local document = state.documents[name]
  if document.status ~= 'unsafe' then
    local present = document.status == 'present'
    if present then
      if name == 'terms' and page.terms(document.text) then
        page.text(tr('document', document.file), 'TomoriSetupMuted')
      else
        page.heading(tr('document', document.file))
        page.document(document.text)
      end
      page.line()
    end
    notes()
    if not present then
      page.line()
      page.text(tr(name .. '_absent'), 'TomoriSetupWarn')
    end
    page.line()
    return document_consent(page, name, document)
  end
  page.text(tr('document_unsafe', document.file), 'TomoriSetupError')
  page.text(tr('unsafe_' .. document.reason), 'TomoriSetupWarn', 3)
  page.line()
  page.item(tr('check_again'), {
    enter = function()
      go(state.step)
    end,
  })
  page.item(tr('cancel'), { enter = quit })
  return 'keys_move'
end

function screens.terms(page)
  return document_page(page, 'terms', function()
    page.text(tr('usage'), 'TomoriSetupSection')
    page.text(tr('usage_services_note'), 'TomoriSetupMuted')
    page.line()
    page.text(tr('usage_keys_note'), 'TomoriSetupMuted')
  end)
end

function screens.license(page)
  return document_page(page, 'license', function()
    page.text(tr('third_party'), 'TomoriSetupSection')
    page.text(tr('third_party_note'), 'TomoriSetupMuted')
  end)
end

local function tool_row(page, command, note)
  local found = available(command)
  page.row(command, ('%s, %s'):format(tr(found and 'found' or 'missing'), note), found and 'TomoriSetupOk' or 'TomoriSetupWarn')
end

function screens.requirements(page)
  local plan = state.plan
  page.text(tr('required'), 'TomoriSetupSection')
  page.row('Neovim 0.12+', ('%s (%s)'):format(tr('ok'), tostring(vim.version())), 'TomoriSetupOk')
  local supported = SYSTEMS[SYSTEM] ~= nil
  page.row(SYSTEMS[SYSTEM] or SYSTEM, tr(supported and 'ok' or 'problem'), supported and 'TomoriSetupOk' or 'TomoriSetupError')
  page.row(tr('location'), tr(plan and 'ok' or 'problem'), plan and 'TomoriSetupOk' or 'TomoriSetupError')
  if plan then
    page.row(tr('installed_release'), plan.current or tr('none'))
  end
  page.line()
  page.text(tr('optional'), 'TomoriSetupSection')
  tool_row(page, 'choco-pi', tr('choco_pi'))
  tool_row(page, 'git', tr('git'))
  tool_row(page, 'rg', tr('rg'))
  page.line()
  if plan then
    page.text(tr('optional_note'), 'TomoriSetupMuted')
    page.line()
    page.item(tr('continue'), { enter = next_step, next = true, primary = true })
  else
    page.text(tr('blocked'), 'TomoriSetupError')
    page.text(state.problem, 'TomoriSetupWarn', 3)
    page.line()
    page.item(tr('check_again'), {
      enter = function()
        go(state.step)
      end,
    })
    page.item(tr('cancel'), { enter = quit })
  end
  return 'keys_move'
end

function screens.profile(page)
  page.text(tr('profile_intro'))
  page.line()
  if state.selection_problem then
    page.text(tr('selection_problem'), 'TomoriSetupWarn')
    page.line()
  end
  for _, name in ipairs({ 'minimal', 'developer', 'agentic' }) do
    page.item(name, {
      mark = function()
        return state.profile == name and '(*) ' or '( ) '
      end,
      focused = function()
        state.profile = name
      end,
      enter = function()
        -- Going through this screen again must not discard customized choices.
        if state.choice.profile ~= name then
          state.choice = vim.tbl_extend('force', { profile = name }, vim.deepcopy(state.plan.profiles[name]))
        end
        next_step()
      end,
      next = true,
    })
    page.text(tr(name), 'TomoriSetupMuted', 7)
    page.line()
  end
  page.text(tr('profile_note'), 'TomoriSetupMuted')
  return 'keys_move'
end

local function set_languages(accept)
  state.choice.languages = vim.tbl_filter(accept, state.plan.languages)
end

function screens.languages(page)
  if vim.o.lines >= 18 then
    page.text(tr('languages_intro'))
    page.line()
  end
  for _, name in ipairs(state.plan.languages) do
    local tool = TOOLS[name] or { label = name, commands = {} }
    local label, spans, details = pad(tool.label, state.width < 52 and 8 or 13), {}, {}
    for index, command in ipairs(tool.commands) do
      local found = available(command)
      local from = #label
      local detail = command .. ' ' .. tr(found and 'found' or 'missing')
      label = label .. (index > 1 and ', ' or '') .. detail
      table.insert(details, detail)
      table.insert(spans, { from = from, to = #label, group = found and 'TomoriSetupOk' or 'TomoriSetupWarn' })
    end
    local stacked = vim.fn.strdisplaywidth(label) + 8 > state.width
    page.item(stacked and tool.label or label, {
      spans = not stacked and spans or nil,
      mark = function()
        return vim.list_contains(state.choice.languages, name) and '[x] ' or '[ ] '
      end,
      toggle = function()
        local wanted = vim.deepcopy(state.choice.languages)
        set_languages(function(other)
          return vim.list_contains(wanted, other) ~= (other == name)
        end)
      end,
      enter = next_step,
      next = true,
    })
    if stacked then
      local indent = state.width >= 34 and 7 or 3
      if #details == 2 and spans[1].group == spans[2].group then
        page.text(table.concat(details, ', '), spans[1].group, indent)
      else
        for i, detail in ipairs(details) do
          page.text(detail, spans[i].group, indent)
        end
      end
    end
  end
  page.line()
  page.text(tr('languages_note'), 'TomoriSetupMuted')
  return 'keys_all'
end

function screens.features(page)
  page.text(tr('features_intro'))
  page.line()
  for _, name in ipairs({ 'agent', 'completion' }) do
    page.item(tr(name), {
      mark = function()
        return state.choice[name] and '[x] ' or '[ ] '
      end,
      toggle = function()
        state.choice[name] = not state.choice[name]
      end,
      enter = next_step,
      next = true,
    })
    page.text(tr(name .. '_note'), 'TomoriSetupMuted', 7)
    page.line()
  end
  tool_row(page, 'choco-pi', tr('choco_pi'))
  page.line()
  page.text(tr('features_note'), 'TomoriSetupMuted')
  return 'keys_toggle'
end

local function profile_label()
  local choice = state.choice
  local defaults = state.plan.profiles[choice.profile]
  local same = choice.agent == defaults.agent
    and choice.completion == defaults.completion
    and vim.deep_equal(choice.languages, defaults.languages)
  return same and choice.profile or tr('customized', choice.profile)
end

function screens.review(page)
  local plan, choice = state.plan, state.choice
  local previous = {
    enter = function()
      go(state.step - 1)
    end,
  }
  if not plan then
    page.text(tr('blocked'), 'TomoriSetupError')
    page.text(state.problem, 'TomoriSetupWarn', 3)
    page.line()
    page.item(tr('back'), previous)
    page.item(tr('cancel'), { enter = quit })
    return 'keys_done'
  end
  local labels = vim.tbl_map(function(name)
    return TOOLS[name] and TOOLS[name].label or name
  end, choice.languages)
  -- In a short terminal the buttons matter more than the section titles.
  local sections = vim.o.lines >= 28
  if sections then
    page.text(tr('review_selection'), 'TomoriSetupSection')
  end
  page.row(tr('profile'), profile_label())
  page.row(tr('languages'), #labels > 0 and table.concat(labels, ', ') or tr('none'))
  page.row(tr('agent'), tr(choice.agent and 'on_request' or 'not_included'))
  page.row(tr('completion'), tr(choice.completion and 'on_request' or 'not_included'))
  local missing = missing_dependencies()
  if missing and not plan.up_to_date then
    page.row(tr('missing_tools'), missing, 'TomoriSetupWarn')
  end
  page.line()
  if sections then
    page.text(tr('review_target'), 'TomoriSetupSection')
  end
  page.row(tr('release'), plan.id)
  page.row(tr('replaces'), plan.current or tr('none'))
  local function short(path)
    local display = vim.fn.fnamemodify(path, ':~')
    for _, name in ipairs({ 'XDG_DATA_HOME', 'XDG_CONFIG_HOME' }) do
      local base = vim.env[name]
      if base and #base > #name + 1 and vim.startswith(path, base .. '/') and display == path then
        return '$' .. name .. path:sub(#base + 1)
      end
    end
    return display
  end
  page.row(tr('files'), short(plan.files))
  page.row(tr('launcher'), ('%s (%s)'):format(short(plan.launcher), tr(plan.launcher_action)))
  page.row(tr('settings'), tr('settings_kept', short(plan.settings)))
  page.line()
  if plan.up_to_date then
    page.text(tr('up_to_date'), 'TomoriSetupOk')
    page.line()
    dependency_note(page, missing)
    page.item(tr('close'), { enter = quit })
    page.item(tr('back'), previous)
    dependency_item(page, missing)
    return 'keys_done'
  end
  -- Install is not focused first, so holding Enter cannot start it.
  if missing then
    page.text(tr('install_tools_note'), 'TomoriSetupMuted')
    if sections then
      page.line()
    end
  end
  page.item(tr('back'), previous)
  page.item(tr('install'), {
    enter = function()
      start_installation(false)
    end,
    primary = true,
  })
  if missing then
    page.item(tr('install_tools'), {
      enter = function()
        start_installation(true)
      end,
      primary = true,
    })
  end
  page.item(tr('cancel'), { enter = quit })
  return 'keys_review'
end

function screens.result(page)
  local outcome, plan = state.outcome, state.plan
  if not outcome then
    page.text(tr('installing'))
    return 'keys_wait'
  end
  if outcome.ok then
    page.text(tr('installed'), 'TomoriSetupOk')
    page.line()
    page.row(tr('release'), plan.id)
    page.row(tr('profile'), profile_label())
    page.line()
    page.text(tr('start_with'))
    page.text(plan.bin_on_path and 'tomorivictl' or vim.fn.fnamemodify(plan.launcher, ':~'), 'TomoriSetupHeading', 3)
    if not plan.bin_on_path then
      page.line()
      page.text(tr('not_on_path', vim.fn.fnamemodify(plan.bin, ':~')), 'TomoriSetupWarn')
    end
    if plan.current and plan.current ~= plan.id then
      page.line()
      page.text(tr('rollback_note'), 'TomoriSetupMuted')
    end
  else
    page.text(tr(outcome.interrupted and 'interrupted' or 'failed'), 'TomoriSetupError')
    page.line()
    page.text(outcome.detail, 'TomoriSetupWarn', 3)
  end
  page.line()
  local missing = outcome.ok and missing_dependencies() or nil
  dependency_note(page, missing)
  page.item(tr('close'), { enter = quit, primary = true })
  dependency_item(page, missing)
  if not outcome.ok then
    page.item(tr('back_to_review'), {
      enter = function()
        go(#STEPS - 1)
      end,
    })
  end
  return 'keys_done'
end

-- Navigation ------------------------------------------------------------------

function go(step)
  local name = STEPS[step]
  if not name then
    return
  end
  -- Checking the plan takes a moment. Clicks made in the meantime were aimed at
  -- the previous screen and must not reach an item of the next one.
  state.ready, state.pressed = false, nil
  state.tools = {}
  if name == 'requirements' or name == 'review' then
    refresh_plan()
  end
  state.reminded, state.opened = false, true
  if DOCUMENTS[name] then
    refresh_document(name)
  end
  state.step = step
  state.focus = 1
  if name == 'welcome' then
    state.focus = state.language == 'ko' and 1 or 2
  elseif name == 'profile' then
    state.profile = state.choice.profile
    state.focus = ({ minimal = 1, developer = 2, agentic = 3 })[state.profile]
  elseif name == 'review' then
    state.outcome = nil
  end
  render()
end

local function focus(index, reveal)
  local previous, item = state.items[state.focus], state.items[index]
  state.focus = index
  if item.focused and item.focused() then
    render()
    return
  end
  draw_item(previous)
  draw_item(item)
  show_focus(reveal)
end

local function move(offset)
  if DOCUMENTS[STEPS[state.step]] and focus_side() ~= 0 then
    show_focus(true)
  elseif #state.items > 0 then
    focus((state.focus - 1 + offset) % #state.items + 1, true)
  end
end

local function activate(action)
  local item = state.items[state.focus]
  if not item then
    return
  end
  -- Nobody can accept a document with a box that is not on the screen.
  if DOCUMENTS[STEPS[state.step]] and focus_side() ~= 0 then
    show_focus(true)
  elseif action == 'enter' then
    item.enter()
  elseif item.toggle then
    item.toggle()
    draw_item(item)
    show_focus(true)
  end
end

local function back()
  local name = STEPS[state.step]
  if name ~= 'welcome' and name ~= 'result' then
    go(state.step - 1)
  end
end

local function switch_language()
  set_language(state.language == 'ko' and 'en' or 'ko')
  if STEPS[state.step] == 'welcome' then
    state.focus = state.language == 'ko' and 1 or 2
  end
  render()
end

local function select_all(wanted)
  if STEPS[state.step] == 'languages' then
    set_languages(function()
      return wanted
    end)
    vim.tbl_map(draw_item, state.items)
    show_focus(false)
  end
end

-- Mouse -----------------------------------------------------------------------

function footer_actions.Enter()
  local item = state.items[state.focus]
  if item and item.next then
    activate('enter')
  end
end

function footer_actions.Space()
  activate('toggle')
end

footer_actions.Esc = back
footer_actions.q = quit
footer_actions.l = switch_language
function footer_actions.a()
  select_all(true)
end
function footer_actions.n()
  select_all(false)
end

-- Returns the item or footer button whose text is under the pointer. The line is
-- taken from the screen row, because getmousepos() reports the last line for the
-- empty rows below the page.
local function pointed()
  local position = vim.fn.getmousepos()
  if position.screenrow == vim.o.lines then
    for _, button in ipairs(state.buttons) do
      if position.screencol >= button.from and position.screencol <= button.to then
        return button
      end
    end
    return nil
  end
  if position.winrow < 2 or position.winrow > api.nvim_win_get_height(0) then
    return nil
  end
  local line = vim.fn.line('w0') + position.winrow - 2
  local column = position.wincol - state.margin - 3
  for _, item in ipairs(state.items) do
    if item.line == line and column >= 1 and column <= vim.fn.strdisplaywidth(item_label(item)) then
      return item
    end
  end
end

local function press()
  state.pressed = state.ready and pointed() or nil
end

-- Neovim reports a press soon after another one at the same place as a repeated
-- press. Ignoring it makes a double-click the same as a click. Only the button
-- for the next screen accepts it, and the review screen does not have that button.
local function press_again()
  press()
  if state.pressed and not state.pressed.repeats then
    state.pressed = nil
  end
end

local function drag()
  if state.pressed and state.pressed ~= pointed() then
    state.pressed = nil
  end
end

-- A click counts when the button is released on the target that was pressed.
-- Drawing a page creates new targets, so a click never spans two pages.
local function release()
  drag()
  local target = state.pressed
  state.pressed = nil
  if not target then
    return
  elseif target.click then
    target.click()
  elseif target.toggle then
    target.toggle()
    focus(target.index, false)
  elseif target.focused then
    if target.index ~= state.focus then
      focus(target.index, false)
    end
  else
    target.enter()
  end
end

-- Moves the page only. The focus stays, because moving it changes the choice on
-- some screens.
local function scroll(offset)
  local _, last = view_limits()
  local top = vim.fn.line('w0')
  local wanted = clamp(top + offset, 1, last)
  if wanted ~= top then
    set_view(wanted)
  end
end

-- Up and down read a document line by line until they reach its items.
local function step_line(offset)
  if DOCUMENTS[STEPS[state.step]] then
    local side = focus_side()
    if side == 1 or offset < 0 and (side == -1 or state.focus == 1) then
      scroll(offset)
      return
    end
  end
  move(offset)
end

local function scroll_page(direction)
  scroll(direction * math.max(1, view_limits() - 1))
end

function footer_actions.End()
  if DOCUMENTS[STEPS[state.step]] and state.items[1] and state.items[1].toggle then
    focus(1, true)
  else
    scroll(api.nvim_buf_line_count(buffer))
  end
end

local function set_keymaps()
  local function map(keys, action)
    for _, key in ipairs(keys) do
      vim.keymap.set({ 'n', 'x' }, key, action, { buffer = buffer, nowait = true, silent = true })
    end
  end
  -- Editor commands have no use here and could open or change other files.
  local ignored = {
    '<C-w>', '<C-o>', '<C-]>', '<C-^>', '<C-r>', '<C-v>', '<C-g>', '<C-q>', '<Del>', '<Insert>', '<F1>', '<Bar>',
    '<RightMouse>', '<MiddleMouse>', '<S-LeftMouse>', '<C-LeftMouse>', '<M-LeftMouse>', '<S-RightMouse>', '<C-RightMouse>',
    '<ScrollWheelLeft>', '<ScrollWheelRight>',
  }
  for code = 0x21, 0x7e do
    local character = string.char(code)
    if character ~= '<' and character ~= '|' then
      table.insert(ignored, character)
    end
  end
  table.insert(ignored, '<lt>')
  map(ignored, '<Nop>')

  -- The jamo are the same physical keys while a Korean input method is active.
  map({ 'j', 'ㅓ', '<Down>' }, function()
    step_line(1)
  end)
  map({ 'k', 'ㅏ', '<Up>' }, function()
    step_line(-1)
  end)
  map({ '<Tab>' }, function()
    move(1)
  end)
  map({ '<S-Tab>' }, function()
    move(-1)
  end)
  map({ '<PageDown>', '<C-f>', '<C-d>' }, function()
    scroll_page(1)
  end)
  map({ '<PageUp>', '<C-b>', '<C-u>' }, function()
    scroll_page(-1)
  end)
  map({ '<Home>' }, function()
    scroll(-api.nvim_buf_line_count(buffer))
  end)
  map({ '<End>' }, footer_actions.End)
  map({ '<CR>', '<Right>' }, function()
    activate('enter')
  end)
  map({ '<Space>' }, footer_actions.Space)
  map({ '<Esc>', '<BS>', '<Left>', 'h', 'ㅗ' }, back)
  map({ 'q', 'ㅂ', '<C-c>' }, quit)
  map({ 'l', 'ㅣ' }, switch_language)
  map({ 'y', 'ㅛ' }, function()
    if STEPS[state.step] == 'review' then
      start_installation(false)
    end
  end)
  for key, wanted in pairs({ a = true, ['ㅁ'] = true, n = false, ['ㅜ'] = false }) do
    map({ key }, function()
      select_all(wanted)
    end)
  end

  map({ '<LeftMouse>' }, press)
  map({ '<2-LeftMouse>', '<3-LeftMouse>', '<4-LeftMouse>' }, press_again)
  map({ '<LeftDrag>', '<2-LeftDrag>', '<3-LeftDrag>', '<4-LeftDrag>' }, drag)
  map({ '<LeftRelease>', '<2-LeftRelease>', '<3-LeftRelease>', '<4-LeftRelease>' }, release)
  map({ '<ScrollWheelDown>', '<S-ScrollWheelDown>', '<C-ScrollWheelDown>' }, function()
    scroll(SCROLL_LINES)
  end)
  map({ '<ScrollWheelUp>', '<S-ScrollWheelUp>', '<C-ScrollWheelUp>' }, function()
    scroll(-SCROLL_LINES)
  end)
end

-- Startup ---------------------------------------------------------------------

local function start()
  local locale = ''
  for _, name in ipairs({ 'LANG', 'LC_MESSAGES', 'LC_ALL' }) do
    local value = vim.env[name]
    locale = value and value ~= '' and value or locale
  end
  state.language = locale:match('^ko') and 'ko' or 'en'
  if MACOS and UNAME.machine ~= 'arm64' then
    io.stderr:write('tomori.vim: ', tr('apple_silicon_only'), '\n')
    vim.cmd.cquit(EXIT_FAILED)
  end
  for _, key in ipairs({ 'profile', 'languages' }) do
    local variable = 'TOMORI_SETUP_' .. key:upper()
    local value = vim.env[variable]
    if value and value ~= '' then
      table.insert(state.options, key .. '=' .. value)
    end
    vim.env[variable] = nil
  end

  buffer = api.nvim_get_current_buf()
  vim.bo[buffer].buftype = 'nofile'
  vim.bo[buffer].swapfile = false
  vim.bo[buffer].undolevels = -1
  vim.o.laststatus = 2
  vim.o.cmdheight = 0
  vim.o.showmode = false
  vim.o.fillchars = 'eob: '
  vim.o.mouse = 'a'
  vim.o.guicursor = 'a:block-TomoriSetupCursor'
  vim.wo.wrap = false
  -- The context around the focus is added by show_focus().
  vim.wo.scrolloff = 0
  vim.o.background = 'dark'
  define_highlights()
  set_keymaps()

  api.nvim_create_autocmd('VimResized', { callback = function()
    render()
  end })
  api.nvim_create_autocmd('SafeState', { callback = function()
    -- Input that arrived during a check is still queued at this point.
    if not state.ready then
      state.ready = vim.fn.getchar(1) == 0
    end
  end })
  -- If the terminal closes, the manager undoes an unfinished installation.
  api.nvim_create_autocmd('VimLeavePre', { callback = function()
    if state.process then
      state.process:kill('sigterm')
      state.process:wait(5000)
    end
  end })
  go(1)
end

api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
  local ok, err = xpcall(start, debug.traceback)
  if not ok then
    io.stderr:write('tomori.vim: ', tostring(err), '\n')
    vim.cmd.cquit(EXIT_FAILED)
  end
end })
