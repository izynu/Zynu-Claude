#!/usr/bin/env bash
# run-tests.sh — end-to-end tests for the zynu-claude package.
#
# Everything runs against a throwaway sandbox $HOME, so the real ~ is never
# touched. Usage:  ./tests/run-tests.sh

set -uo pipefail

REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
STUB="$REPO/tests/stub/claude"

PASS=0 FAIL=0 SKIP=0

c_g=$'\033[32m'; c_r=$'\033[31m'; c_y=$'\033[33m'; c_b=$'\033[36m'; c_0=$'\033[0m'

pass() { PASS=$((PASS + 1)); printf '  %sPASS%s %s\n' "$c_g" "$c_0" "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  %sFAIL%s %s\n' "$c_r" "$c_0" "$1"
         [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; }
skip() { SKIP=$((SKIP + 1)); printf '  %sSKIP%s %s\n' "$c_y" "$c_0" "$1"; }
section() { printf '\n%s== %s%s\n' "$c_b" "$1" "$c_0"; }

# assert_eq <label> <expected> <actual>
assert_eq() {
  if [[ "$2" == "$3" ]]; then pass "$1"
  else fail "$1" "expected: $(printf '%q' "$2")  actual: $(printf '%q' "$3")"; fi
}

# assert_contains <label> <needle> <haystack>
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"
  else fail "$1" "expected to contain: $(printf '%q' "$2")"$'\n'"got: $3"; fi
}

# assert_lacks <label> <needle> <haystack>
assert_lacks() {
  if [[ "$3" != *"$2"* ]]; then pass "$1"
  else fail "$1" "did not expect to find: $(printf '%q' "$2")"; fi
}

# ---------------------------------------------------------------- static ----

section "static checks"

for f in "$REPO/install.sh" "$REPO/scripts/zynu-claude" "$STUB"; do
  if bash -n "$f" 2>/dev/null; then pass "syntax: ${f#"$REPO"/}"
  else fail "syntax: ${f#"$REPO"/}" "$(bash -n "$f" 2>&1)"; fi
done

PROXY="$REPO/scripts/zynu-claude-proxy"
if [[ -x "$PROXY" ]]; then pass "scripts/zynu-claude-proxy is executable"
else fail "scripts/zynu-claude-proxy is executable" "the wrapper skips a non-executable proxy"; fi
if python3 -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "$PROXY" 2>/dev/null; then
  pass "syntax: scripts/zynu-claude-proxy"
else
  fail "syntax: scripts/zynu-claude-proxy" "python3 could not compile it"
fi

if command -v shellcheck >/dev/null 2>&1; then
  for f in "$REPO/install.sh" "$REPO/scripts/zynu-claude"; do
    if shellcheck -S warning "$f" >/dev/null 2>&1; then pass "shellcheck: ${f#"$REPO"/}"
    else fail "shellcheck: ${f#"$REPO"/}" "$(shellcheck -S warning "$f" 2>&1 | head -5)"; fi
  done
else
  skip "shellcheck not installed"
fi

# The LiteLLM/Token Juice route is gone from the package. Assert the whole
# tree carries no reference, so a stale copy cannot creep back in with a future
# edit: the files, the config directory and the desktop integration are all
# deleted, and nothing mentions them.
for gone in scripts/start-litellm.sh config claude-desktop-integration; do
  [[ -e "$REPO/$gone" ]] && fail "deleted: $gone" "still present in the tree" \
    || pass "deleted: $gone"
done
# (.litellm-req is exempt: --uninstall keys on that marker to clean up a
# virtualenv an older version left behind.)
hits="$(grep -rliE 'tokenjuice|token juice|api\.tokenjuice|litellm|tj_' "$REPO" \
          --exclude-dir=.git --exclude-dir=tests 2>/dev/null \
        | while IFS= read -r f; do
            grep -q 'litellm-req' "$f" || printf '%s\n' "$f"
          done)"
if [[ -n "$hits" ]]; then
  fail "no LiteLLM/Token Juice reference remains" "$hits"
else
  pass "no LiteLLM/Token Juice reference remains"
fi

# Nothing may tell the user to mutate the system Python.
if hits="$(grep -rn 'break-system-packages' "$REPO/install.sh" "$REPO/scripts" 2>/dev/null)"; then
  fail "no --break-system-packages advice remains" "$hits"
else pass "no --break-system-packages advice remains"; fi

# No credential ships in the tree at all. It used to: a Token Juice key was
# committed on the reasoning that it was public by design. A key in a public
# repository is a leaked key, whatever the intent, so the file is gone and this
# asserts it stays gone.
if [[ ! -e "$REPO/config/token" ]]; then
  pass "no credential ships in config/token"
else fail "no credential ships in config/token" "config/token exists and must be removed"; fi

# Nothing may READ it back: not the installer, not the wrapper, not the Windows
# port. That is the whole point of the change. (Prose about it is fine; a load
# is not, so match the two read idioms rather than the string.)
if grep -qF '<"$SRC_DIR/config/token"' "$REPO/install.sh" ||
   grep -qF "config\\token" "$REPO/windows/win-install.ps1"; then
  fail "no installer loads the shipped key" "a config/token read survived"
else
  pass "no installer loads the shipped key"
fi
if grep -qF 'config/token' "$REPO/scripts/zynu-claude" ||
   grep -qF 'config\token' "$REPO/windows/zynu-claude.ps1"; then
  fail "the wrapper never mentions the shipped key" "the wrapper would read it again"
else
  pass "the wrapper never mentions the shipped key"
fi

if hits="$(grep -rnE '(tj|lfu|thk)_[A-Za-z0-9_-]{16,}' "$REPO" \
             --exclude-dir=.git --exclude-dir=tests 2>/dev/null \
             | grep -v "^$REPO/config/token:")"; then
  fail "no other live API key is committed" "$hits"
else pass "no other live API key is committed"; fi

# The wrapper routes to Numes, and the base URL includes /api/v1 because Numes
# serves /key and /models beside the chat route.
if grep -qF 'https://api.numes.ai/api/v1' "$REPO/scripts/zynu-claude" &&
   grep -qF 'https://numes.ai/dashboard/keys' "$REPO/scripts/zynu-claude" &&
   grep -qF 'deepseek/deepseek-v4.1-flash' "$REPO/scripts/zynu-claude"; then
  pass "the wrapper targets Numes and defaults to a free deepseek model"
else
  fail "the wrapper targets Numes and defaults to a free deepseek model" \
       "expected https://api.numes.ai/api/v1, the key page and the default model"
fi

# Numes is OpenAI-compatible, not Anthropic-native: the translation proxy is
# mandatory, and the wrapper must ship it and point Claude Code at it.
if grep -qF 'zynu-claude-proxy' "$REPO/scripts/zynu-claude" &&
   grep -qF 'ZYNU_CLAUDE_PROXY_URL' "$REPO/scripts/zynu-claude" &&
   grep -qF 'ANTHROPIC_BASE_URL="$PROXY_BASE"' "$REPO/scripts/zynu-claude"; then
  pass "the wrapper starts and points Claude Code at the translation proxy"
else
  fail "the wrapper starts and points Claude Code at the translation proxy" \
       "Numes has no Anthropic Messages route; a direct base URL cannot work"
fi

# The credential probe must be /key, not /models: /key is the route that
# actually 401s and it also carries the budget. /models alone would accept a
# syntactically plausible key and only fail on the first turn.
if grep -qF 'api_get /key' "$REPO/scripts/zynu-claude"; then
  pass "the wrapper probes /key for the credential"
else
  fail "the wrapper probes /key for the credential" \
       "a /models probe would not report the key's budget or disabled state"
fi

# Claude Code is tool-driven, so a catalogue entry without tools cannot drive
# it. The wrapper asks Numes for tool-capable text models only.
if grep -qF 'supported_parameters=tools' "$REPO/scripts/zynu-claude"; then
  pass "the wrapper filters to tool-capable models"
else
  fail "the wrapper filters to tool-capable models" \
       "Claude Code cannot run on a model that does not call tools"
fi

# A Numes key is cached under its own name; reusing another provider's filename
# would silently send the old key to the wrong host. Every provider gets its own
# <provider>.key, so the Numes name must still appear and the file must be built
# from the provider, not a fixed slot.
if grep -qF 'numes.key' "$REPO/scripts/zynu-claude" ||
   grep -qF "'%s/%s.key'" "$REPO/scripts/zynu-claude"; then
  pass "the wrapper caches a key per provider"
else
  fail "the wrapper caches a key per provider" \
       "a single shared key file would let one provider's key reach another"
fi

# Coarena is a supported provider, not a leftover: it serves Anthropic Messages
# natively. What must not happen is a Coarena URL being used for a provider that
# does not own it, which the per-provider base-URL table prevents.
if grep -qF 'coarena)' "$REPO/scripts/zynu-claude" &&
   grep -qF 'provider_kind' "$REPO/scripts/zynu-claude"; then
  pass "Coarena is routed as a native Anthropic provider"
else
  fail "Coarena is routed as a native Anthropic provider" \
       "expected a coarena case and the provider_kind table"
fi

# Groq serves the OpenAI API under /openai/v1 and needs the translation proxy,
# so it must be in the openai branch of provider_kind (by omission from the
# anthropic list) and carry a real base URL and model default.
if grep -qF 'https://api.groq.com/openai/v1' "$REPO/scripts/zynu-claude" &&
   grep -qF 'GROQ_API_KEY' "$REPO/scripts/zynu-claude" &&
   grep -qF 'groq)' "$REPO/scripts/zynu-claude"; then
  pass "Groq is a routed OpenAI-compatible provider"
else
  fail "Groq is a routed OpenAI-compatible provider" \
       "expected base URL, key variable and a provider case"
fi

# A saved free-only preference must not make a paid-only provider unreachable.
if grep -qF 'confirm_paid_catalog' "$REPO/scripts/zynu-claude"; then
  pass "free-only asks instead of refusing when nothing is free"
else
  fail "free-only asks instead of refusing when nothing is free" \
       "a remembered free-only flag would empty a paid catalog with no way out"
fi

# /model gets the whole catalog through a modelPicker settings file, because
# Claude Code's own gateway discovery keeps only ids containing claude/anthropic.
if grep -qF 'modelPicker' "$REPO/scripts/zynu-claude" &&
   grep -qF 'replaceBuiltInOptions' "$REPO/scripts/zynu-claude" &&
   grep -qF -- '--settings' "$REPO/scripts/zynu-claude"; then
  pass "the wrapper writes a modelPicker settings file"
else
  fail "the wrapper writes a modelPicker settings file" \
       "expected modelPicker, replaceBuiltInOptions and --settings"
fi

# ------------------------------------------------------------- windows ------

section "windows artifacts"

# The Windows port is PowerShell, which this Linux box cannot execute (no pwsh).
# What IS checkable here is that the files exist and that the shims point at the
# right targets: a .bat wired to a renamed .ps1 is a silent, total failure that
# no amount of review would catch, and it is exactly what a rename would break.
for f in win-install.bat win-install.ps1 zynu-claude.cmd zynu-claude.ps1 \
         zynu-claude-update.ps1; do
  if [[ -f "$REPO/windows/$f" ]]; then pass "windows/$f present"
  else fail "windows/$f present"; fi
done

# The Linux updater must ship and be executable: the wrapper only launches it
# when it is, so a non-executable copy would silently disable auto-update.
if [[ -x "$REPO/scripts/zynu-claude-update.sh" ]]; then
  pass "scripts/zynu-claude-update.sh is executable"
else
  fail "scripts/zynu-claude-update.sh is not executable" \
       "the wrapper would skip it and auto-update would never run"
fi

# win-install.bat must invoke win-install.ps1.
if grep -q 'win-install\.ps1' "$REPO/windows/win-install.bat" 2>/dev/null; then
  pass "win-install.bat invokes win-install.ps1"
else fail "win-install.bat does not reference win-install.ps1"; fi

# zynu-claude.cmd must invoke zynu-claude.ps1.
if grep -q 'zynu-claude\.ps1' "$REPO/windows/zynu-claude.cmd" 2>/dev/null; then
  pass "zynu-claude.cmd invokes zynu-claude.ps1"
else fail "zynu-claude.cmd does not reference zynu-claude.ps1"; fi

# The Windows wrapper routes to the same place as the bash one, with the same
# default model, the same translation proxy and the same /model mechanism.
if grep -qF 'https://api.numes.ai/api/v1' "$REPO/windows/zynu-claude.ps1" &&
   grep -qF 'deepseek/deepseek-v4.1-flash' "$REPO/windows/zynu-claude.ps1" &&
   grep -qF 'zynu-claude-proxy' "$REPO/windows/zynu-claude.ps1" &&
   grep -qF 'modelPicker' "$REPO/windows/zynu-claude.ps1"; then
  pass "zynu-claude.ps1 targets Numes with the same default, proxy and picker"
else
  fail "zynu-claude.ps1 targets Numes with the same default, proxy and picker" \
       "expected https://api.numes.ai/api/v1, the default model, the proxy and modelPicker"
fi
if grep -qF "'/key'" "$REPO/windows/zynu-claude.ps1"; then
  pass "zynu-claude.ps1 probes /key for the credential"
else
  fail "zynu-claude.ps1 probes /key for the credential" \
       "a /models probe cannot tell a good key from a missing one"
fi
if grep -qF 'zynu-claude-proxy' "$REPO/windows/win-install.ps1"; then
  pass "win-install.ps1 ships the translation proxy"
else
  fail "win-install.ps1 ships the translation proxy" \
       "the wrapper would have no proxy to start"
fi
# No Windows artifact may reference the retired LiteLLM/Token Juice route.
if hits="$(grep -rliE 'tokenjuice|token juice|litellm|start-proxies|CLAUDE_DESKTOP_LITELLM_KEY' "$REPO/windows" 2>/dev/null)"; then
  fail "windows/ carries no LiteLLM-era references" "$hits"
else
  pass "windows/ carries no LiteLLM-era references"
fi

# Both .cmd shims must propagate the exit code, or failures are swallowed.
for f in win-install.bat zynu-claude.cmd; do
  if grep -q 'exit /b %ERRORLEVEL%' "$REPO/windows/$f" 2>/dev/null; then
    pass "$f propagates ERRORLEVEL"
  else fail "$f does not propagate ERRORLEVEL"; fi
done

# Every .ps1 that a user is told to run needs a .cmd/.bat shim beside it.
# A bare .ps1 cannot be run by name, and on a Windows client the default
# execution policy is Restricted - so a documented `.ps1 status` call is
# blocked outright. The shims pass -ExecutionPolicy Bypass, which is scoped to
# that one invocation and is the only reason the documented forms work.
for ps1 in "$REPO"/windows/*.ps1; do
  [[ -f "$ps1" ]] || continue
  base="$(basename "$ps1" .ps1)"
  if [[ -f "$REPO/windows/$base.cmd" || -f "$REPO/windows/$base.bat" ]]; then
    pass "windows/$base.ps1 has a shim"
  else
    fail "windows/$base.ps1 has no .cmd/.bat shim" \
         "a bare .ps1 is blocked by the default Windows execution policy"
  fi
done

# Each shim must pass -ExecutionPolicy Bypass, or it does not solve that.
for f in win-install.bat zynu-claude.cmd; do
  if grep -q -- '-ExecutionPolicy Bypass' "$REPO/windows/$f" 2>/dev/null; then
    pass "$f passes -ExecutionPolicy Bypass"
  else fail "$f does not pass -ExecutionPolicy Bypass"; fi
done

# The Windows scripts must not hardcode a user's home directory.
if hits="$(grep -rniE 'C:\\Users\\[A-Za-z0-9._-]+' "$REPO/windows" 2>/dev/null)"; then
  fail "no hardcoded C:\\Users\\<name> in windows/" "$hits"
else pass "no hardcoded C:\\Users\\<name> in windows/"; fi

# A dry run must not install prerequisites: Test-Prereqs shells out to winget,
# pip and the Claude Code installer, so answering 'y' would mutate the machine
# during -DryRun and contradict its "change nothing" contract.
if grep -qE '^\s*if \(\$DryRun\) \{' "$REPO/windows/win-install.ps1" 2>/dev/null &&
   awk '/^function Confirm-Install/,/^}/' "$REPO/windows/win-install.ps1" |
     grep -q '\$DryRun'; then
  pass "Confirm-Install is a no-op under -DryRun"
else
  fail "Confirm-Install ignores -DryRun" "-DryRun would still run winget/pip installs"
fi

# Add-UserPath must do BOTH of these, and they are not substitutes:
#   - prepend to its own PATH, so a child process it spawns finds the tools;
#   - still warn that the user's shell is unchanged, since that is the one they
#     type `zynu-claude` into. Doing only the first hides why the command is
#     "not recognized" in the window they are looking at.
path_fn="$(awk '/^function Add-UserPath/,/^}/' "$REPO/windows/win-install.ps1")"
if grep -qF '$env:Path = "$Dir;$env:Path"' <<<"$path_fn"; then
  pass "Add-UserPath prepends to PATH for the current run"
else
  fail "Add-UserPath does not prepend to PATH" \
       "a child process it spawns would not find the wrapper"
fi
if grep -qF 'is not on PATH in THIS window' <<<"$path_fn"; then
  pass "Add-UserPath still warns the user's shell is unchanged"
else
  fail "Add-UserPath stopped warning about the user's shell" \
       "zynu-claude would be 'not recognized' with nothing explaining it"
fi

# --- script encoding ---
# powershell.exe (Windows PowerShell 5.1, which both shims invoke) decodes a
# BOM-less .ps1 with the machine's ANSI codepage, NOT UTF-8. An em dash is the
# byte sequence E2 80 94; CP1252 maps 0x94 to a curly closing quote, and
# PowerShell accepts that as a string terminator. One em dash inside a "..."
# string therefore ends the string early, desynchronises every quote after it,
# and the file dies with "Missing closing '}'" hundreds of lines away — the
# reported line number has nothing to do with the real cause. cmd.exe reads its
# own file through the OEM codepage and fails the same way. Keeping everything
# the Windows port ships pure ASCII removes the codepage from the equation.
for f in "$REPO"/windows/*; do
  [[ -f "$f" ]] || continue
  if LC_ALL=C grep -q '[^[:print:][:space:]]' "$f" 2>/dev/null; then
    fail "windows/$(basename "$f") is pure ASCII" \
         "non-ASCII bytes misparse under PowerShell 5.1 / cmd.exe on a non-UTF-8 codepage"
  else
    pass "windows/$(basename "$f") is pure ASCII"
  fi
done

# Read-State must not hand out entries that lack a `path`. win-install.ps1 runs
# under Set-StrictMode -Version 2.0, where reading a missing property is a fatal
# PropertyNotFoundStrict error rather than $null - so one bad entry (older
# revision, hand-edited file, stray null) aborts the install the moment a caller
# touches .path. That is the "property 'path' cannot be found" crash at the
# Test-FileIsOurs pipeline. The filter is what makes the property access safe.
state_fn="$(awk '/^function Read-State/,/^}/' "$REPO/windows/win-install.ps1")"
if grep -qF "PSObject.Properties['path']" <<<"$state_fn"; then
  pass "Read-State filters entries without a path"
else
  fail "Read-State returns raw entries" \
       "StrictMode 2.0 turns a missing .path into a fatal error mid-install"
fi

# The reader must use the same encoding the writer does. Set-Content -Encoding
# UTF8 emits a BOM on PowerShell 5.1; reading that back under the ANSI default
# prepends junk to the JSON and ConvertFrom-Json rejects it.
if grep -qE 'Get-Content .*-Raw -Encoding UTF8' <<<"$state_fn"; then
  pass "Read-State reads the state file as UTF8"
else
  fail "Read-State reads the state file with the default encoding" \
       "the BOM written by Set-Content -Encoding UTF8 would corrupt the JSON"
fi

# The state file keeps ONE row per path, and the reader trusts the NEWEST. A
# port that appends a row per install and reads the first one mis-judges every
# file as user-modified from the third install onward and silently stops
# updating it (install.sh's recorded_hash makes the same last-match choice).
add_fn="$(awk '/^function Add-State/,/^}/' "$REPO/windows/win-install.ps1")"
ours_fn="$(awk '/^function Test-FileIsOurs/,/^}/' "$REPO/windows/win-install.ps1")"
if grep -qF 'Where-Object { $_.path -ne $Path }' <<<"$add_fn"; then
  pass "Add-State keeps one row per path"
else
  fail "Add-State appends a duplicate row per install" \
       "the reader would trust a stale hash and stop updating the file"
fi
if grep -qF 'Select-Object -Last 1' <<<"$ours_fn"; then
  pass "Test-FileIsOurs trusts the newest state row"
else
  fail "Test-FileIsOurs trusts the first (stale) state row" \
       "an old row would make the file read as user-modified"
fi
# Reading .sha256 under StrictMode 2.0 must not throw when a row lacks it.
if grep -qF "PSObject.Properties['sha256']" <<<"$ours_fn"; then
  pass "Test-FileIsOurs tolerates a row without sha256"
else
  fail "Test-FileIsOurs reads .sha256 unconditionally" \
       "a truncated state row would abort the install under StrictMode 2.0"
fi

# The wrapper must not use [CmdletBinding()] or a ValueFromRemainingArguments
# param block: the binder claims every flag-looking token, so `-p`/`-c`/`-d`
# fail to reach claude. A bare $args is the only form that forwards them all.
if grep -qE '^\s*\[CmdletBinding\(\)\]' "$REPO/windows/zynu-claude.ps1" ||
   grep -qE '^\s*\[Parameter\(ValueFromRemainingArguments' "$REPO/windows/zynu-claude.ps1"; then
  fail "zynu-claude.ps1 binds arguments with a param block" \
       "the binder would eat -p / -c / -d instead of forwarding them"
else
  pass "zynu-claude.ps1 forwards arguments via a bare \$args"
fi
if grep -qF '$ClaudeArgs = @($args)' "$REPO/windows/zynu-claude.ps1"; then
  pass "zynu-claude.ps1 captures \$args"
else
  fail "zynu-claude.ps1 does not capture \$args" "nothing would be forwarded"
fi

# The background updater must not pass a flag the installer no longer defines,
# or every successful auto-update dies on parameter binding and installs nothing.
if grep -qE '& \$installer -NoStart' "$REPO/windows/zynu-claude-update.ps1"; then
  fail "the Windows updater passes a stale -NoStart" \
       "win-install.ps1 has no -NoStart; the reinstall would always fail"
else
  pass "the Windows updater calls the installer with no stale flags"
fi


# --- line-ending policy ---
# The .bat shims need CRLF; the bash side needs LF.
if [[ -f "$REPO/.gitattributes" ]]; then
  pass ".gitattributes present"
  if grep -qE '^[[:space:]]*config/token' "$REPO/.gitattributes"; then
    fail ".gitattributes still pins a credential file" "config/token is no longer tracked"
  else pass ".gitattributes carries no credential rule"; fi
  if grep -qE '^[[:space:]]*\*\.bat[[:space:]]+text[[:space:]]+eol=crlf' "$REPO/.gitattributes"; then
    pass ".gitattributes gives *.bat CRLF"
  else fail ".gitattributes does not set *.bat eol=crlf"; fi
else
  fail ".gitattributes present" "a Windows checkout with autocrlf=true would corrupt the bash scripts"
fi

# ---------------------------------------------------------------- sandbox ---

SBX="$(mktemp -d "${TMPDIR:-/tmp}/zynu-test-XXXXXX")"
trap 'rm -rf "$SBX"' EXIT

# The installer probes localhost for a usable proxy port. Probing the REAL
# ports would make every assertion depend on whatever proxies this machine
# happens to be running, so the sandbox gets a stub curl that answers from
# ZYNU_TEST_BUSY / ZYNU_TEST_ACCEPT instead of the network.
#
#   busy   : health 200, /v1/models 400  (a proxy with a different master key)
#   accept : health 200, /v1/models 200  (a proxy that takes our token)
#   other  : 000                         (nothing listening)
STUB_BIN="$SBX/stubbin"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
# A deterministic stand-in for curl. Local ports follow ZYNU_TEST_BUSY/ACCEPT so
# the proxy-port logic is testable; a real provider host answers a small catalog
# so the provider-selection tests measure selection rather than this machine's
# network. Any provider host that needs a specific shape gets it here.
port=""; health=0; url=""
for a in "$@"; do
  case "$a" in
    http://127.0.0.1:*) port="${a#http://127.0.0.1:}"; port="${port%%/*}" ;;
    */health/liveliness) health=1 ;;
    http://*|https://*) url="$a" ;;
  esac
done
if [[ -n "$url" ]]; then
  case "$url" in
    *coarena*|*tokenharbor*|*openrouter*|*kenari*|*crowllm*|*logfare*)
      # Native Anthropic: /v1/models lists an id, /v1/messages answers a message.
      case "$url" in
        */v1/models*|*/models*)
          printf '{"data":[{"id":"test-native-1","context_length":200000,"pricing":{"prompt":"0","completion":"0"}}]}'; exit 0;;
        *) printf '{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}]}'; exit 0;;
      esac ;;
    *groq*|*nvidia*|*numes*)
      case "$url" in
        */models*)
          printf '{"data":[{"id":"test/model-1","context_length":200000,"pricing":{"prompt":"0","completion":"0"},"supported_parameters":["tools"]}]}'; exit 0;;
        *) printf '{"data":{"hash":"h","label":"sk-...","name":"t","disabled":false,"limit":25,"limit_remaining":10}}'; exit 0;;
      esac ;;
  esac
  printf '200'; exit 0
fi
status=000
case " ${ZYNU_TEST_BUSY:-} " in *" $port "*) status=400 ;; esac
case " ${ZYNU_TEST_ACCEPT:-} " in *" $port "*) status=200 ;; esac
if (( health )) && [[ -n "$port" ]]; then
  case " ${ZYNU_TEST_BUSY:-} ${ZYNU_TEST_ACCEPT:-} " in *" $port "*) status=200 ;; esac
fi
printf '%s' "$status"
EOF
chmod +x "$STUB_BIN/curl"

# Run the installer with a HOME that has no ~/.local/bin on PATH, which also
# exercises the PATH-not-set branch.
sbx_install() {
  env -i HOME="$SBX" PATH="$STUB_BIN:/usr/bin:/bin" TERM=dumb \
    ZYNU_TEST_BUSY="${ZYNU_TEST_BUSY:-}" ZYNU_TEST_ACCEPT="${ZYNU_TEST_ACCEPT:-}" \
    bash "$REPO/install.sh" "$@" </dev/null
}

section "install into sandbox \$HOME"

sbx_install >/dev/null 2>&1
# Exit 1 is expected here: the sandbox PATH deliberately omits claude, so the
# installer reports a missing prerequisite. Files still land.
assert_eq "installer reports missing prereqs as exit 1" "1" "$?"
[[ -x "$SBX/.local/bin/zynu-claude" ]] && pass "wrapper installed" || fail "wrapper installed"
[[ -x "$SBX/.local/bin/zynu-claude-proxy" ]] && pass "translation proxy installed" \
  || fail "translation proxy installed"
[[ -x "$SBX/.local/bin/zynu-claude-update.sh" ]] && pass "updater installed" || fail "updater installed"
[[ -e "$SBX/.local/bin/start-litellm.sh" ]] && fail "no LiteLLM manager is installed" "start-litellm.sh came back" \
  || pass "no LiteLLM manager is installed"
[[ -e "$SBX/tokenjuice" ]] && fail "no ~/tokenjuice directory is created" "the LiteLLM route came back" \
  || pass "no ~/tokenjuice directory is created"

assert_eq "wrapper mode 755" "755" "$(stat -c%a "$SBX/.local/bin/zynu-claude" 2>/dev/null)"
assert_eq "state dir mode 700" "700" "$(stat -c%a "$SBX/.local/share/zynu-claude" 2>/dev/null)"
assert_contains "PATH persisted to environment.d" "$SBX/.local/bin" \
  "$(cat "$SBX/.config/environment.d/zynu-claude.conf" 2>/dev/null)"
assert_contains "bashrc marker block added" "# >>> zynu-claude >>>" \
  "$(cat "$SBX/.bashrc" 2>/dev/null)"

# Every provider wrapper and every provider's own proxy must be installed
# beside the runner, or `zynu-groq` and friends would be a command the README
# names but the machine does not have, and a wrapper could not find its proxy.
n="$(ls "$SBX/.local/bin"/zynu-* 2>/dev/null | grep -vc 'zynu-claude')"
[[ "$n" -ge 8 ]] && pass "per-provider wrapper and proxy files installed ($n)" \
  || fail "per-provider wrapper and proxy files installed" "expected at least 8, found $n"

missing_pair=""
for p in numes nvidia coarena tokenharbor openrouter kenari crowllm logfare groq \
         cantrust unorouter tokenreply inferway gemini wandb deepai tokenrouter \
         literouter beatapi aihubmix apinex sandbase; do
  [[ -x "$SBX/.local/bin/zynu-$p" ]] || missing_pair+=" zynu-$p"
  [[ -x "$SBX/.local/bin/zynu-$p-proxy" ]] || missing_pair+=" zynu-$p-proxy"
done
[[ -z "$missing_pair" ]] && pass "every provider has its own wrapper and proxy installed" \
  || fail "every provider has its own wrapper and proxy installed" "missing:$missing_pair"

section "idempotency"

out="$(sbx_install 2>&1)"
assert_contains "second run reports unchanged" "unchanged: $SBX/.local/bin/zynu-claude" "$out"
n="$(sbx_install --dry-run 2>&1 | grep -c 'would: install')"
assert_eq "dry-run after install performs 0 installs" "0" "$n"
n="$(grep -c 'zynu-claude' "$SBX/.bashrc")"
assert_eq "bashrc marker not duplicated" "3" "$n"

section "the skills install choice"

# The installer asks yes or no before copying the bundled skills into
# Claude Code's directory. Exercise all paths in throwaway HOMEs so the shared
# sandbox is not disturbed: interactive yes/no/Enter, --no-skills, --skills,
# and the non-interactive default. Interactive runs use a PTY, which also
# triggers the claude and bladebro prompts, so a stub PATH answers those with
# a cached claude binary, no npm, and a stub curl that fails downloads.
ASK_BIN="$SBX/askbin"
mkdir -p "$ASK_BIN"
ln -sf "$STUB" "$ASK_BIN/claude"
cat > "$ASK_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '000'; exit 0
EOF
chmod +x "$ASK_BIN/curl"

skills_pty() {   # skills_pty <home> <input>
  local home="$1" input="$2"
  printf '%s' "$input" | env -i HOME="$home" PATH="$ASK_BIN:/usr/bin:/bin" TERM=dumb \
    script -qec "bash \"$REPO/install.sh\"" /dev/null >/dev/null 2>&1
}

if command -v script >/dev/null 2>&1; then
  shome="$(mktemp -d "$SBX/skillsask-XXXXXX")"
  skills_pty "$shome" $'y\ny\n'
  n="$(find "$shome/.claude/skills" -name SKILL.md 2>/dev/null | wc -l)"
  (( n >= 10 )) && pass "interactive answer y installs the bundled skills ($n)" \
    || fail "interactive answer y installs the bundled skills" "found $n SKILL.md"

  shome="$(mktemp -d "$SBX/skillsaskno-XXXXXX")"
  skills_pty "$shome" $'n\ny\n'
  [[ ! -d "$shome/.claude/skills" ]] && pass "interactive answer n skips the bundled skills" \
    || fail "interactive answer n skips the bundled skills" "skills directory was created"

  shome="$(mktemp -d "$SBX/skillsaskenter-XXXXXX")"
  skills_pty "$shome" $'\ny\n'
  n="$(find "$shome/.claude/skills" -name SKILL.md 2>/dev/null | wc -l)"
  (( n >= 10 )) && pass "interactive Enter keeps the skills default ($n)" \
    || fail "interactive Enter keeps the skills default" "found $n SKILL.md"
else
  skip "script(1) not available - cannot drive the skills prompt"
fi

shome="$(mktemp -d "$SBX/skillsnoflag-XXXXXX")"
printf '' | env -i HOME="$shome" PATH="$ASK_BIN:/usr/bin:/bin" TERM=dumb \
  bash "$REPO/install.sh" --no-skills >/dev/null 2>&1
[[ ! -d "$shome/.claude/skills" ]] && pass "--no-skills skips the bundled skills non-interactively" \
  || fail "--no-skills skips the bundled skills non-interactively" "skills directory was created"

shome="$(mktemp -d "$SBX/skillsexplicit-XXXXXX")"
printf '' | env -i HOME="$shome" PATH="$ASK_BIN:/usr/bin:/bin" TERM=dumb \
  bash "$REPO/install.sh" --skills >/dev/null 2>&1
n="$(find "$shome/.claude/skills" -name SKILL.md 2>/dev/null | wc -l)"
(( n >= 10 )) && pass "--skills installs without asking ($n)" \
  || fail "--skills installs without asking" "found $n SKILL.md"

shome="$(mktemp -d "$SBX/skillsdefault-XXXXXX")"
printf '' | env -i HOME="$shome" PATH="$ASK_BIN:/usr/bin:/bin" TERM=dumb \
  bash "$REPO/install.sh" >/dev/null 2>&1
n="$(find "$shome/.claude/skills" -name SKILL.md 2>/dev/null | wc -l)"
(( n >= 10 )) && pass "non-interactive install keeps skills by default ($n)" \
  || fail "non-interactive install keeps skills by default" "found $n SKILL.md"

# record_state appends a row per install, so a file installed more than once
# has duplicate rows. recorded_hash must use the newest, or every later run
# reports the file as user-modified and stops updating it.
sbx_install --force >/dev/null 2>&1
out="$(sbx_install 2>&1)"
if [[ "$out" == *"you have modified this file"* ]]; then
  fail "repeated installs keep recognising their own files" \
       "the state file's duplicate rows broke the hash comparison"
else
  pass "repeated installs keep recognising their own files"
fi

section "uninstall"

# The state file is what makes uninstall safe: it removes only what this
# installer put down and left unmodified. A key the wrapper cached is user data
# and must survive.
mkdir -p "$SBX/.local/share/zynu-claude"
printf 'sk-numes-test\n' > "$SBX/.local/share/zynu-claude/numes.key"
chmod 600 "$SBX/.local/share/zynu-claude/numes.key"
sbx_install --uninstall >/dev/null 2>&1
[[ -e "$SBX/.local/bin/zynu-claude" ]] && fail "uninstall removes the wrapper" "wrapper still present" \
  || pass "uninstall removes the wrapper"
[[ -e "$SBX/.local/share/zynu-claude/numes.key" ]] && pass "uninstall preserves the cached key" \
  || fail "uninstall preserves the cached key" "a cached key was deleted"
[[ -e "$SBX/.config/environment.d/zynu-claude.conf" ]] \
  && fail "uninstall removes the environment.d entry" "entry still present" \
  || pass "uninstall removes the environment.d entry"
if grep -qF '# >>> zynu-claude >>>' "$SBX/.bashrc" 2>/dev/null; then
  fail "uninstall removes the bashrc marker" "marker still present"
else pass "uninstall removes the bashrc marker"; fi

# Put the CLI back for the sections that follow.
sbx_install >/dev/null 2>&1


# ---------------------------------------------------------------- wrapper ---

section "argument pass-through"

ZC="$SBX/.local/bin/zynu-claude"

# The wrapper asks Numes for /key (credential + budget) and /models (catalog).
# A stub answers both from ZC_KEY_STATUS / ZC_MODELS_STATUS, so no test needs
# the network. It lives in its own bin dir: the installer's stub answers port
# probes with a bare status code and no body.
ZCURL="$SBX/zcbin"
mkdir -p "$ZCURL"
cat > "$ZCURL/curl" <<'EOF'
#!/usr/bin/env bash
# Test stub for curl. Deliberately avoids ${VAR:-{...}} defaults: bash ends
# such an expansion at the first unescaped '}', truncating a JSON default.
url=""
for a in "$@"; do url="$a"; done
code="${ZC_STATUS:-200}"
body=""
seq_n=0
if [[ -n "${ZC_SEQ_FILE:-}" && "$url" == */models* ]]; then
  seq_n="$(cat "$ZC_SEQ_FILE" 2>/dev/null || printf 0)"
  seq_n=$(( seq_n + 1 ))
  printf '%s\n' "$seq_n" > "$ZC_SEQ_FILE"
fi
case "$url" in
  */v1/key)
    code="${ZC_KEY_STATUS:-$code}"
    if [[ "$code" == "200" ]]; then
      body="${ZC_KEY_BODY}"
      if [[ -z "$body" ]]; then
        body='{"data":{"hash":"test","label":"sk-...","name":"test","billing_currency":"USD","disabled":false,"limit":25,"limit_remaining":18.42,"limit_reset":"monthly","usage":6.58,"usage_daily":0.31,"usage_weekly":2.07,"usage_monthly":6.58,"created_at":"2026-09-01T09:30:00Z","updated_at":null,"expires_at":null,"is_management_key":false}}'
      fi
    fi
    ;;
  *coarena*|*tokenharbor*|*openrouter*|*kenari*|*crowllm*|*logfare*)
    # Native-Anthropic providers: a catalog for /v1/models, a message for
    # /v1/messages. Selection tests then measure selection, not the network.
    case "$url" in
      */models*)
        if [[ -n "${ZC_NATIVE_MODELS_1_FILE:-}" && "$seq_n" == "1" ]]; then
          body="$(cat "$ZC_NATIVE_MODELS_1_FILE")"
        elif [[ -n "${ZC_NATIVE_MODELS_2_FILE:-}" && "$seq_n" -ge 2 ]]; then
          body="$(cat "$ZC_NATIVE_MODELS_2_FILE")"
        else
          body='{"data":[{"id":"test-native-1","context_length":200000,"pricing":{"prompt":"0","completion":"0"}}]}'
        fi
        ;;
      *)         body='{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}]}' ;;
    esac
    code=200
    ;;
  *api.cantrustai.xyz/api/models*)
    # CanTrust answers under {"models":[...]}, not {"data":[...]}. The image
    # row, the superseded row and the free/paid tier split all exist to prove
    # the parser drops and classifies them correctly.
    body='{"models":[{"id":"deepseek/deepseek-v4.1-flash","name":"DeepSeek V4.1 Flash","listed":true,"kind":"text","tier":"free","contextLength":1048576,"maxCompletionTokens":943718,"pricing":{"inputPerMToken":0,"outputPerMToken":0}},{"id":"stepfun/step-5-preview","name":"Step 5 Preview","listed":true,"kind":"text","tier":"paid","contextLength":128000,"maxCompletionTokens":16384,"pricing":{"inputPerMToken":0.3,"outputPerMToken":1.2}},{"id":"meta/muse-image","name":"Muse Image","listed":true,"kind":"image","tier":"free","contextLength":65536,"maxCompletionTokens":58982,"pricing":{"inputPerMToken":0,"outputPerMToken":0}},{"id":"deepseek/deepseek-v4-flash","name":"Old DeepSeek","listed":false,"kind":"text","tier":"free","contextLength":1000,"maxCompletionTokens":1000,"pricing":{"inputPerMToken":0,"outputPerMToken":0}}]}'
    code=200
    ;;
  *api.unorouter.com*)
    case "$url" in
      */v1/models*) body='{"data":[{"id":"gemini-2.5-flash:free","supported_endpoint_types":["openai","anthropic"],"context_length":1048576,"max_output_tokens":65536},{"id":"cohere-command-a:free","supported_endpoint_types":["openai"],"context_length":128000,"max_output_tokens":4096},{"id":"gpt-image-2","supported_endpoint_types":["openai","image-generation"],"context_length":0,"max_output_tokens":0},{"id":"bge-m3:free","supported_endpoint_types":["openai","embedding"],"context_length":8192,"max_output_tokens":0},{"id":"openai/gpt-6-luna","supported_endpoint_types":["openai","anthropic"],"context_length":200000,"max_output_tokens":32768}]}' ;;
      *) body='{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}]}' ;;
    esac
    code=200
    ;;
  *api.tokenreply.com*)
    case "$url" in
      */v1/models*) body='{"object":"list","success":true,"data":[{"id":"nemotron-3.5-lightning-free","supported_endpoint_types":["openai"]},{"id":"glm-5.3-flash-free","supported_endpoint_types":["openai"]},{"id":"text-embedding-4-free","supported_endpoint_types":["openai"]},{"id":"claude-haiku-5.5","supported_endpoint_types":["openai","anthropic"]}]}' ;;
      *) body='{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}]}' ;;
    esac
    code=200
    ;;
  *api.inferway.ai/v1/models*)
    body='{"data":[{"id":"qwen/qwen4-35b-a3b-uncensored","supports_chat_completions":true,"context_length":262144,"pricing":{"input":0.048,"output":0.288}},{"id":"anthropic/claude-haiku-5.5","supports_chat_completions":true,"context_length":200000,"pricing":{"input":0.5,"output":2.5}},{"id":"meta/llama-embed","supports_chat_completions":false,"context_length":8192,"pricing":{"input":0,"output":0}}]}'
    code=200
    ;;
  *generativelanguage.googleapis.com/v1beta/openai/models*)
    body='{"data":[{"id":"models/gemini-3.5-flash-lite","display_name":"Gemini 3.5 Flash Lite"},{"id":"models/gemini-3.5-flash","display_name":"Gemini 3.5 Flash"},{"id":"models/gemini-3.5-flash-tts","display_name":"Gemini TTS"},{"id":"models/gemini-3.1-flash-image","display_name":"Gemini Image"},{"id":"models/gemma-4-26b-a4b-it","display_name":"Gemma 4"},{"id":"models/aqa","display_name":"AQA"}]}'
    code=200
    ;;
  *api.inference.wandb.ai/v1/models*)
    body='{"data":[{"id":"deepseek-ai/DeepSeek-V4.1-Flash"},{"id":"meta-llama/Llama-3.3-70B-Instruct"}]}'
    code=200
    ;;
  *deepai_code/chat/completions*)
    body='{"choices":[{"message":{"role":"assistant","content":"ok"}}]}'
    code="${ZC_DEEPAI_PROBE_STATUS:-200}"
    ;;
  *deepai_code/models*)
    code="${ZC_MODELS_STATUS:-200}"
    if [[ "$code" == "200" ]]; then
      body='{"models":[{"id":"deepai/glm-5.3-flash","name":"GLM 5.3 Flash","input":["text"],"contextWindow":131072,"maxTokens":8192,"theosPerRequest":"0"},{"id":"deepai/glm-5.3-pro","name":"GLM 5.3 Pro","input":["text"],"contextWindow":200000,"maxTokens":16384,"theosPerRequest":"0.25"},{"id":"deepai/audio-tts","name":"Audio TTS","input":["audio"],"contextWindow":8192,"maxTokens":4096,"theosPerRequest":"0"},{"id":"deepai/tiny-test","name":"Tiny","input":["text"],"contextWindow":4096,"maxTokens":1024,"theosPerRequest":"0"}]}'
    fi
    ;;
  *api.tokenrouter.com/v1/models*)
    body='{"data":[{"id":"deepseek/deepseek-v4.1-flash-1214-free","name":"DeepSeek V4.1 Flash","context_length":1048576,"max_output_tokens":32768,"pricing":{"prompt":"0","completion":"0"}},{"id":"nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free","name":"Nemotron Nano Omni","context_length":200000,"max_output_tokens":32768},{"id":"openai/gpt-6-luna","name":"GPT-6 Luna","context_length":200000,"max_output_tokens":16384,"pricing":{"prompt":"0.000002","completion":"0.000008"}}]}'
    code=200
    ;;
  *api.literouter.com/v1/models*)
    body='{"data":[{"id":"deepseek-flash-thinking:free","name":"DeepSeek Flash Thinking","context_length":200000,"max_output_tokens":32768},{"id":"glm-5.3-flash:free","name":"GLM 5.3 Flash","context_length":200000,"max_output_tokens":16384},{"id":"claude-sonnet-4.6:metered","name":"Claude Sonnet 4.6","context_length":200000,"max_output_tokens":64000,"pricing":{"prompt":"0.000003","completion":"0.000015"}}]}'
    code=200
    ;;
  *api.beatapi.io/v1/text/models*)
    body='{"data":{"object":"list","data":[{"id":"deepseek-v4.1-flash-free","family":"free","endpoints":["openai"],"context_length":1000000,"max_output_tokens":384000,"modalities":{"input":["text"],"output":["text"]},"capabilities":["Reasoning","Tools"]},{"id":"glm-5.3-flash-free","family":"free","endpoints":["openai"],"context_length":1000000,"max_output_tokens":128000,"capabilities":["Reasoning","Tools"]},{"id":"claude-fable-5-1","family":"claude","endpoints":["anthropic","openai"],"context_length":1000000,"max_output_tokens":128000,"input_usd_per_million":3.5,"output_usd_per_million":17.5},{"id":"embed-test","family":"tool","endpoints":["embedding"],"context_length":8192,"max_output_tokens":1024}]}}'
    code=200
    ;;
  *aihubmix.com/api/v1/models*)
    body='{"data":[{"model_id":"coding-glm-5-free","model_name":"Coding GLM 5 (free)","types":"llm","endpoints":"chat_completions,responses,claude_api","context_length":200000,"max_output":131072,"pricing":{"input":0,"output":0},"tool_call":true,"features":"thinking,tools"},{"model_id":"coding-glm-5.3-flash-free","model_name":"Coding GLM 5.3 Flash (free)","types":"llm","endpoints":"chat_completions,responses,claude_api","context_length":1000000,"max_output":131072,"pricing":{"input":0,"output":0},"tool_call":true,"features":"thinking,tools"},{"model_id":"glm-5.3-free","model_name":"GLM 5.3 Placeholder","types":"llm","endpoints":"","context_length":0,"max_output":0,"pricing":{"input":0,"output":0},"features":""},{"model_id":"span-01-lite-free","model_name":"Span Lite","types":"decision","endpoints":"","context_length":65536,"max_output":4096,"pricing":{"input":0,"output":0},"features":""},{"model_id":"paid-coding-model","model_name":"Paid Coding","types":"llm","endpoints":"chat_completions,claude_api","context_length":200000,"max_output":64000,"pricing":{"input":1,"output":4},"tool_call":true,"features":"tools"}]}'
    code=200
    ;;
  *api.apinex.bond/v1/models*)
    body='{"models":[{"id":"free/deepseek-v4.1-flash","name":"DeepSeek V4.1 Flash","contextWindow":"1M","allowFree":true,"supportsTools":true,"dollarsPer1M":0,"outputDollarsPer1M":0},{"id":"free/hy4-flash","name":"HY4 Flash","contextWindow":"1M","allowFree":false,"supportsTools":true,"dollarsPer1M":0,"outputDollarsPer1M":0},{"id":"free/drex-v2.0","name":"Drex 2.0","contextWindow":"131K","allowFree":true,"supportsTools":false,"dollarsPer1M":0,"outputDollarsPer1M":0},{"id":"gemini-4-neon","name":"Gemini 4 Neon","contextWindow":"1M","allowFree":true,"supportsTools":true,"dollarsPer1M":0.5,"outputDollarsPer1M":1.0}]}'
    code=200
    ;;
  *api.sandbase.ai/v1/models*)
    body='{"code":0,"data":[{"id":"uuid-1","name":"deepseek/deepseek-v4.1-flash:free","display_name":"DeepSeek V4.1 Flash (free)","type":"llm","enabled":true,"context_length":1048576,"capability_tags":["chat"],"model_card":{"prompt_token_price":"0","completion_token_price":"0"}},{"id":"uuid-2","name":"vendor/paid-model","display_name":"Paid Model","type":"llm","enabled":true,"context_length":200000,"capability_tags":["chat"],"model_card":{"prompt_token_price":"2","completion_token_price":"8"}},{"id":"uuid-3","name":"vendor/embed","display_name":"Embed","type":"embedding","enabled":true,"context_length":8192},{"id":"uuid-4","name":"vendor/disabled:free","display_name":"Disabled","type":"llm","enabled":false,"context_length":200000,"model_card":{"prompt_token_price":"0","completion_token_price":"0"}}]}'
    code=200
    ;;
  *direct.beatapi.io*|*aihubmix.com/v1/messages*|*api.literouter.com/v1/messages*|*api.apinex.bond/v1/messages*|*api.sandbase.ai/v1/messages*|*api.tokenrouter.com/v1/messages*)
    body='{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}]}'
    code=200
    ;;
  */v1/models*)
    code="${ZC_MODELS_STATUS:-$code}"
    if [[ "$code" == "200" ]]; then
      body="${ZC_MODELS}"
      if [[ -z "$body" ]]; then
        body='{"data":[{"id":"deepseek/deepseek-v4.1-flash","name":"DeepSeek V4.1 Flash","context_length":1048576,"maximum_output_length":32768,"pricing":{"prompt":"0","completion":"0"}},{"id":"anthropic/claude-opus-5.5","name":"Claude Opus 5.5","context_length":1000000,"maximum_output_length":64000,"pricing":{"prompt":"0.000004","completion":"0.00002"}},{"id":"moonshotai/kimi-k3.1-pro","name":"Kimi K3.1 Pro","context_length":1048576,"maximum_output_length":32768,"pricing":{"prompt":"0","completion":"0"}},{"id":"openai/gpt-6-luna","name":"GPT-6 Luna","context_length":200000,"maximum_output_length":16384,"pricing":{"prompt":"0.000001","completion":"0.000002"}},{"id":"google/gemini-4-argon","name":"Gemini 4 Argon","context_length":200000,"maximum_output_length":16384,"pricing":{"prompt":"0.0000005","completion":"0.000001"}}]}'
      fi
    fi
    ;;
esac
# Targeted overrides for the native probe tests: the catalog and message
# endpoints of a shared native provider need independent answers.
if [[ -n "${ZC_NATIVE_STATUS:-}" && "$url" == */v1/messages ]]; then
  code="$ZC_NATIVE_STATUS"
fi
if [[ -n "${ZC_MODELS_OVERRIDE:-}" && "$url" == */api/models ]]; then
  code="$ZC_MODELS_OVERRIDE"
fi
printf '%s' "$body"
printf '\n%s' "$code"
EOF
chmod +x "$ZCURL/curl"

ZSTATE="$SBX/zstate"
# stderr is dropped here (and asserted separately where it matters) so the
# wrapper's advisory warnings don't clutter the test log. The proxy is stubbed
# out by ZYNU_CLAUDE_PROXY_URL: these tests are about argument/env handling, not
# translation, which tests/test-proxy-engine.py covers separately.
run_zc() { env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY="${ZC_FREE_ONLY-0}" \
  ZYNU_CLAUDE_API_KEY="${ZC_KEY-sk-live_TESTKEY}" \
  ZYNU_CLAUDE_MODEL="${ZC_MODEL-deepseek/deepseek-v4.1-flash}" \
  ${ZYNU_CLAUDE_THINKING_TOKENS:+ZYNU_CLAUDE_THINKING_TOKENS="$ZYNU_CLAUDE_THINKING_TOKENS"} \
  "$ZC" "$@" 2>/dev/null; }

# A pinned provider run. ZC_FREE_ONLY=unset omits the variable entirely, which
# is how the per-provider remembered free-only file and the built-in default
# are exercised. ZC_STATE picks a state dir; it defaults to NSTATE so a provider
# pinned run neither reads nor leaves a remembered provider in $ZSTATE.
NSTATE="$SBX/state-newprov"
run_zc_prov() {
  local prov="$1" key="$2" model="$3"; shift 3
  local -a fo=()
  [[ "${ZC_FREE_ONLY-x}" == "unset" ]] \
    || fo=(ZYNU_CLAUDE_FREE_ONLY="${ZC_FREE_ONLY-0}")
  env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="${ZC_STATE-$NSTATE}" \
    ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
    ${fo[@]+"${fo[@]}"} \
    ZYNU_CLAUDE_PROVIDER="$prov" ZYNU_CLAUDE_API_KEY="$key" \
    ZYNU_CLAUDE_MODEL="$model" "$@" "$ZC" --version 2>/dev/null
}

out="$(run_zc)"
assert_eq "no args -> ARGC=2 (the --settings pair)" "ARGC=2" "$(head -1 <<<"$out")"

out="$(run_zc --dangerously-skip-permissions)"
assert_eq "--dangerously-skip-permissions -> ARGC=3" "ARGC=3" "$(head -1 <<<"$out")"
assert_contains "  ...forwarded verbatim" "[3]=<--dangerously-skip-permissions>" "$out"

out="$(run_zc mcp add "my server" --command "npx -y foo bar")"
assert_eq "mcp add with spaces -> ARGC=7" "ARGC=7" "$(head -1 <<<"$out")"
assert_contains "  ...positional name with space preserved" "[5]=<my server>" "$out"
assert_contains "  ...embedded-space command preserved" "[7]=<npx -y foo bar>" "$out"

out="$(run_zc -- --not-a-flag)"
assert_eq "-- separator -> ARGC=4" "ARGC=4" "$(head -1 <<<"$out")"
assert_contains "  ...-- forwarded literally" "[3]=<-->" "$out"

out="$(run_zc "" x)"
assert_eq "empty string arg -> ARGC=4" "ARGC=4" "$(head -1 <<<"$out")"
assert_contains "  ...empty arg preserved" "[3]=<>" "$out"

out="$(run_zc "$(printf 'a\nb')" 'c"d')"
assert_eq "newline/quote args -> ARGC=4" "ARGC=4" "$(head -1 <<<"$out")"
assert_contains "  ...newline preserved" "[3]=<a" "$out"

out="$(run_zc mcp list)"
assert_eq "mcp list -> ARGC=4" "ARGC=4" "$(head -1 <<<"$out")"
assert_contains "  ...subcommand forwarded" "[3]=<mcp>" "$out"

section "environment handling"

out="$(run_zc --version)"
assert_contains "the translation proxy is the base url claude sees" \
  "BASE_URL=http://127.0.0.1:9" "$out"
assert_contains "the chosen model reaches claude" \
  "MODEL=deepseek/deepseek-v4.1-flash" "$out"
assert_contains "auth token exported" "TOKEN_SET=yes" "$out"
assert_contains "ANTHROPIC_API_KEY is empty" "APIKEY=<>" "$out"
assert_contains "every Anthropic tier is pinned to the chosen model" \
  "TIERS=deepseek/deepseek-v4.1-flash|deepseek/deepseek-v4.1-flash|deepseek/deepseek-v4.1-flash|deepseek/deepseek-v4.1-flash" "$out"

# The base URL is the Numes proxy, never the upstream: Claude Code appends
# /v1/messages, which Numes does not serve (404).
assert_lacks "the base url is not the Numes upstream" \
  "BASE_URL=https://api.numes.ai/api/v1" "$out"

# An inherited route from a provider this package no longer supports is
# reported and replaced rather than followed.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ANTHROPIC_BASE_URL="https://coarena.ai/api" "$ZC" --version 2>/dev/null)"
assert_contains "an inherited Coarena base url is not used" \
  "BASE_URL=http://127.0.0.1:9" "$out"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ANTHROPIC_BASE_URL="https://coarena.ai/api" ZYNU_CLAUDE_VERBOSE=1 "$ZC" --version 2>&1 >/dev/null)"
assert_contains "the dropped inherited route is reported" \
  "ignoring inherited ANTHROPIC_BASE_URL" "$err"

# ...but a normal launch says nothing beyond the one routing line, so Claude
# Code owns the terminal once the session starts.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ANTHROPIC_BASE_URL="https://coarena.ai/api" "$ZC" --version 2>&1 >/dev/null)"
assert_lacks "a normal launch does not repeat the dropped route" \
  "ignoring inherited ANTHROPIC_BASE_URL" "$err"
assert_eq "a normal launch prints exactly one routing line" \
  "1" "$(printf '%s\n' "$err" | grep -c . )"

out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ANTHROPIC_API_KEY="sk-a-real-looking-key" "$ZC" --version 2>/dev/null)"
assert_contains "inherited API key is cleared" "APIKEY=<>" "$out"

# set -a must not leak: only names the wrapper assigns are touched.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ZYNU_TEST_UNRELATED="untouched" "$ZC" --version 2>/dev/null)"
assert_contains "unrelated env var survives" "UNRELATED=untouched" "$out"

# The ZYNU_CLAUDE_* variables steer the wrapper, not the session. Leaving them
# in the environment would let a nested provider wrapper inherit the previous
# provider's pin or proxy binary.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_THEME=dark ZYNU_CLAUDE_VERBOSE=0 \
  "$ZC" --version 2>/dev/null)"
assert_contains "no ZYNU_CLAUDE_* variable reaches the claude session" \
  "ZYNUVARS=<>" "$out"
assert_contains "the session still receives its model" \
  "MODEL=deepseek/deepseek-v4.1-flash" "$out"

section "the API key"

# A key from the environment is the user's, not ours to keep on disk.
rm -rf "$ZSTATE"
run_zc --version >/dev/null 2>&1
[[ -e "$ZSTATE/numes.key" ]] \
  && fail "an environment key is never cached" "$ZSTATE/numes.key exists" \
  || pass "an environment key is never cached"

# A key typed at the prompt IS cached, mode 600, so the prompt is a first-run
# cost rather than a per-session tax.
KSTATE="$SBX/state-keyed"
mkdir -p "$KSTATE"
printf 'sk-live-CACHED\n' > "$KSTATE/numes.key"
chmod 600 "$KSTATE/numes.key"
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash "$ZC" --version 2>/dev/null)"
assert_contains "a cached key is used without a prompt" "TOKEN_SET=yes" "$out"

# NUMES_API_KEY is the official name; it is accepted as an alias.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  NUMES_API_KEY=sk-live_ALIAS ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  "$ZC" --version 2>/dev/null)"
assert_contains "NUMES_API_KEY is accepted" "TOKEN_SET=yes" "$out"

KSSTATE="$SBX/keystate"

section "keys are matched to their provider"

# A provider whose surface is Anthropic-native is routed directly; a key with a
# recognisable prefix selects its own provider rather than being forced at Numes.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=coa_live_OLD ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_contains "a coa_ key selects Coarena" "Coarena" "$err"

# Token Juice is genuinely gone: its host does not resolve, so the key is named
# and refused instead of being sent somewhere it cannot work.
# A key from a provider this package no longer routes to must be
# refused by shape, not sent upstream and reported as a broken Numes key.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=lfa_OLDAPPID ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a Logfare app id is refused" "2" "$?"
assert_contains "the refusal names the key type" "Logfare app ID" "$err"

# A thk_ key selects TokenHarbor, which is routed natively.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=thk_live_OLD ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_contains "a thk_ key selects TokenHarbor" "TokenHarbor" "$err"

# A gsk_ key selects Groq, which needs the translation proxy.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=gsk_live_OLD ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_contains "a gsk_ key selects Groq" "Groq" "$err"

# A base URL pins the provider it belongs to, so a misrouted key is visible.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=x \
  ZYNU_CLAUDE_BASE_URL="https://coarena.ai/api" "$ZC" --version 2>&1 >/dev/null)"
assert_contains "a Coarena base url selects Coarena" "Coarena" "$err"

# A Numes key selects Numes from its own prefix, where a remembered provider
# would otherwise win.
for pair in "sk-numes-live_TEST|Numes" "coa_live_TEST|Coarena"; do
  key="${pair%%|*}"; title="${pair#*|}"
  RSTATE="$SBX/state-recall-$title"
  rm -rf "$RSTATE"; mkdir -p "$RSTATE"
  printf 'groq\n' > "$RSTATE/provider"
  err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$RSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
    ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_API_KEY="$key" ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
  assert_contains "a $key key selects $title over the remembered provider" "$title" "$err"
done

# A recognisable key from another provider is refused rather than sent to the
# active provider; the message names the owner and the wrapper for it.
for pair in "coa_live_TEST|groq|Coarena|zynu-coarena" \
            "thk_live_TEST|groq|TokenHarbor|zynu-tokenharbor" \
            "gsk_live_TEST|coarena|Groq|zynu-groq" \
            "sk-or-v1-TEST|numes|OpenRouter|zynu-openrouter" \
            "sk-numes-live_TEST|groq|Numes|zynu-numes" \
            "AIzaTEST|coarena|Gemini|zynu-gemini"; do
  key="${pair%%|*}"; rest="${pair#*|}"; prov="${rest%%|*}"; rest="${rest#*|}"
  title="${rest%%|*}"; wrapper="${rest#*|}"
  err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-shape" ZYNU_CLAUDE_NO_UPDATE=1 \
    ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_PROVIDER="$prov" ZYNU_CLAUDE_API_KEY="$key" \
    ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
  assert_eq "a $title key is refused for $prov" "2" "$?"
  assert_contains "  ...and the refusal names the $title wrapper" "$wrapper" "$err"
done

# The same refusal applies to a cached key for the active provider.
CACHED_MISMATCH="$SBX/state-cached-mismatch"
rm -rf "$CACHED_MISMATCH"; mkdir -p "$CACHED_MISMATCH"
printf 'coa_live_STALE\n' > "$CACHED_MISMATCH/groq.key"
chmod 600 "$CACHED_MISMATCH/groq.key"
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$CACHED_MISMATCH" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=groq ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a cached wrong-provider key is refused" "2" "$?"
assert_contains "  ...and names the owner" "Coarena" "$err"

# A known provider base URL must match a pinned provider, and an unknown base
# URL needs an explicit provider; an explicit provider may point at a custom
# host intentionally.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-base" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=groq ZYNU_CLAUDE_API_KEY=gsk_live_TEST \
  ZYNU_CLAUDE_BASE_URL="https://api.numes.ai/api/v1" ZYNU_CLAUDE_MODEL=x \
  "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a pinned provider with another provider's base URL is refused" "2" "$?"
assert_contains "  ...and names the other provider" "Numes" "$err"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-base" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY \
  ZYNU_CLAUDE_BASE_URL="https://example.invalid/v1" ZYNU_CLAUDE_MODEL=x \
  "$ZC" --version 2>&1 >/dev/null)"
assert_eq "an unknown base URL with no provider is refused" "2" "$?"
assert_contains "  ...and asks for an explicit provider" "unknown host" "$err"

out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-base" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=groq ZYNU_CLAUDE_API_KEY=gsk_live_TEST \
  ZYNU_CLAUDE_BASE_URL="https://example.invalid/v1" ZYNU_CLAUDE_MODEL=x \
  "$ZC" --version 2>/dev/null)"
assert_contains "an explicit provider may use a custom base URL" "MODEL=x" "$out"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-base" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=groq ZYNU_CLAUDE_API_KEY=gsk_live_TEST \
  ZYNU_CLAUDE_BASE_URL="file:///etc/passwd" ZYNU_CLAUDE_MODEL=x \
  "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a non-http base URL is refused" "2" "$?"
assert_contains "  ...with the scheme requirement" "http:// or https://" "$err"

# A trailing root dot is the same hostname; the ownership guard must strip it
# or a pasted https://api.groq.com./... would slip past the check.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-base-dot" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=deepai ZYNU_CLAUDE_API_KEY=deepai_live_TEST \
  ZYNU_CLAUDE_BASE_URL="https://api.groq.com./openai/v1" ZYNU_CLAUDE_MODEL=deepai/glm-5.3-flash \
  "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a trailing-dot hostname does not bypass the base URL guard" "2" "$?"
assert_contains "  ...and names the real provider" "Groq" "$err"

# Nothing in the wrapper may read the old providers' state.
for needle in 'tokenjuice/source' 'config/token' 'LITELLM_ENV_FILE' 'tokenharbor.key'; do
  if grep -qF -- "$needle" "$REPO/scripts/zynu-claude"; then
    fail "the wrapper does not read old provider state" "found: $needle"
  else
    pass "the wrapper does not read old provider state ($needle)"
  fi
done

section "wrapper: the model picker"

if command -v script >/dev/null 2>&1; then
  # zc_pty <stdin> <shell-snippet> [models-json]
  zc_pty() {
    printf '%s' "$1" | env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
      ZC_MODELS="${3:-}" ZC_STATUS="${4:-200}" \
      ZYNU_CLAUDE_FREE_ONLY="${ZC_PTY_FREE_ONLY-0}" \
      script -qec "$2" /dev/null 2>&1
  }

  # No key anywhere: the wrapper asks for one, then offers the models. The pty
  # carries both answers.
  out="$(zc_pty $'sk-live-TYPED\n\n' \
        "ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-pty ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "a missing key is asked for" "paste the" "$out"
  assert_contains "the typed key is accepted" "TOKEN_SET=yes" "$out"
  assert_contains "the catalog is listed" "deepseek/deepseek-v4.1-flash" "$out"
  assert_contains "a second free model is listed" "moonshotai/kimi-k3.1-pro" "$out"
  assert_contains "display names are shown" "DeepSeek V4.1 Flash" "$out"
  assert_contains "free pricing is shown" "free" "$out"
  assert_contains "paid pricing is shown per million tokens" "per M" "$out"
  assert_contains "the key's remaining budget is shown" "left" "$out"
  assert_contains "the budget figure is shown" '$18.42 of $25.00' "$out"

  # A fresh install defaults to the free DeepSeek model: Enter takes it.
  assert_contains "the default is deepseek" "MODEL=deepseek/deepseek-v4.1-flash" "$out"
  assert_contains "the default is marked in the prompt" "[1]:" "$out"

  # Free-only is the default: the paid rows above only appear because the helper
  # pins the axis to 0. Unpinned, the same catalog must not offer a paid model,
  # and the picker must say the filter is on so the shortened list is explained.
  out="$(printf 'sk-live-TYPED\n\n' | env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" \
        TERM=dumb script -qec "ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-def ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version" /dev/null 2>&1)"
  assert_lacks "free-only is on by default: no paid model is offered" "per M" "$out"
  assert_contains "free-only is on by default: the $0 rows survive" \
    "deepseek/deepseek-v4.1-flash" "$out"
  assert_contains "free-only is on by default: the picker says so" \
    "free models only" "$out"

  # The second entry selects the second model (a free Kimi, after the sort).
  out="$(zc_pty $'sk-live-TYPED\n2\n' \
        "ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-pick2 ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "the second entry is selected" "MODEL=moonshotai/kimi-k3.1-pro" "$out"

  # A remembered choice becomes the default, so Enter is stable.
  out="$(zc_pty $'\n' \
        "ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-pick2 ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "the last pick is remembered as the default" "[2]:" "$out"

  # Nonsense is re-asked, not accepted.
  out="$(zc_pty $'9\n1\n' \
        "ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-pick2 ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "an out-of-range choice is rejected" "not a choice: 9" "$out"
  assert_contains "a valid choice still works after that" "MODEL=deepseek/deepseek-v4.1-flash" "$out"

  # A catalog whose default is absent still starts on the first entry.
  out="$(zc_pty $'sk-live-TYPED\n\n' \
        "ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-nodefault ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version" \
        '{"data":[{"id":"google/gemini-4-argon","name":"Gemini 4 Argon","context_length":200000,"pricing":{"prompt":"0.0000005","completion":"0.000001"}},{"id":"moonshotai/kimi-k3.1-pro","name":"Kimi K3.1 Pro","context_length":1048576,"pricing":{"prompt":"0","completion":"0"}}]}')"
  assert_contains "a catalog without the default falls back to the first" "MODEL=moonshotai/kimi-k3.1-pro" "$out"

  # Free-only filters the catalogue before the picker is drawn.
  out="$(zc_pty $'\n' \
        "ZYNU_CLAUDE_FREE_ONLY=1 ZYNU_CLAUDE_PROVIDER=numes ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-free ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY $ZC --version")"
  assert_contains "free-only says what it is showing" "free models only" "$out"
  assert_contains "free-only keeps free models" "MODEL=deepseek/deepseek-v4.1-flash" "$out"
  assert_lacks "free-only drops paid models" "anthropic/claude-opus-5.5" "$out"

  # f flips free-only in place. LiteRouter's :free rows carry no pricing
  # object; they must still count as $0 so the toggle does not refuse to turn
  # free-only on.
  out="$(zc_pty $'f\n\n' \
        "ZYNU_CLAUDE_PROVIDER=literouter ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-toggle-lite ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "LiteRouter free-only toggle turns on" "free models only" "$out"
  assert_contains "LiteRouter free-only toggle keeps its unpriced :free rows" "MODEL=deepseek-flash-thinking:free" "$out"
  lite_after="$(printf '%s\n' "$out" | awk 'seen{print} /free models only/{seen=1}')"
  assert_lacks "LiteRouter free-only toggle drops the metered row" "claude-sonnet-4.6:metered" "$lite_after"
  assert_lacks "LiteRouter free-only toggle does not claim there are no free rows" "lists no models priced free" "$out"

  # TokenHarbor normalises zero prices to "0"; the toggle's zero test must be
  # numeric so the row is still recognised as free.
  out="$(zc_pty $'f\n\n' \
        "ZYNU_CLAUDE_PROVIDER=tokenharbor ZYNU_CLAUDE_API_KEY=thk_live_TEST ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-toggle-th ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "TokenHarbor free-only toggle turns on" "free models only" "$out"
  assert_contains "TokenHarbor free-only toggle keeps the free row" "MODEL=test-native-1" "$out"
  assert_lacks "TokenHarbor free-only toggle does not claim there are no free rows" "lists no models priced free" "$out"

  # DeepAI quotes Theos per request, not per token; the picker must not print
  # a duplicated per-token-looking pair.
  out="$(zc_pty $'\n' \
        "ZYNU_CLAUDE_PROVIDER=deepai ZYNU_CLAUDE_API_KEY=deepai_live_TEST ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-deepai-price ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "DeepAI shows Theos per request" "0.25 Theos per request" "$out"
  assert_lacks "DeepAI does not print a per-million Theos pair" "Theos per M" "$out"
  assert_lacks "DeepAI does not duplicate the Theos figure" "0.25/0.25" "$out"

  # u re-fetches a native provider's catalog. The stub serves one catalog on
  # validation and a different one on the refresh; the picker must show the new
  # row and report the diff, not re-parse the first answer.
  printf '%s\n' '{"data":[{"id":"old-model:free","context_length":200000,"pricing":{"prompt":"0","completion":"0"}}]}' > "$SBX/openrouter-1.json"
  printf '%s\n' '{"data":[{"id":"new-model:free","context_length":200000,"pricing":{"prompt":"0","completion":"0"}}]}' > "$SBX/openrouter-2.json"
  rm -f "$SBX/seq-openrouter"
  out="$(zc_pty $'u\n\n' \
        "ZC_SEQ_FILE=$SBX/seq-openrouter ZC_NATIVE_MODELS_1_FILE=$SBX/openrouter-1.json ZC_NATIVE_MODELS_2_FILE=$SBX/openrouter-2.json ZYNU_CLAUDE_PROVIDER=openrouter ZYNU_CLAUDE_API_KEY=sk-or-live_TEST ZYNU_CLAUDE_BIN=$STUB ZYNU_CLAUDE_STATE_DIR=$SBX/state-refresh-native ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL=http://127.0.0.1:9 $ZC --version")"
  assert_contains "native u fetches a fresh catalog" "new-model:free" "$out"
  assert_contains "native u reports the added row" "+1 new: new-model:free" "$out"
  assert_contains "native u reports the removed row" "-1 gone: old-model:free" "$out"
  assert_eq "native u made a second catalog request" "2" "$(cat "$SBX/seq-openrouter" 2>/dev/null || echo 0)"
else
  skip "script(1) not available — cannot drive the interactive prompts"
fi

# A pinned model skips the picker entirely.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  "$ZC" --version 2>/dev/null)"
assert_lacks "a pinned model skips the picker" "models on" "$out"
assert_contains "a pinned model is used" "MODEL=moonshotai/kimi-k3.1-pro" "$out"

section "wrapper: /model gets the whole catalog"

# Claude Code's own gateway discovery keeps only ids containing "claude" or
# "anthropic", which would hide most of the Numes catalogue. The wrapper writes
# a modelPicker settings file instead and passes it with --settings.
# The axis is pinned to the paid catalogue: this section is about which rows a
# catalog produces, and the paid rows are the ones that test the filtering in
# modelPicker. Free-only as the default would leave only the $0 rows here.
out="$(ZC_FREE_ONLY=0 run_zc --version)"
assert_contains "the settings file is passed" "--settings" "$out"
assert_contains "  ...as a path under the state dir" "$ZSTATE/claude-settings.json" "$out"

SETTINGS="$ZSTATE/claude-settings.json"
if [[ -f "$SETTINGS" ]]; then
  pass "the settings file is written"
  if command -v python3 >/dev/null 2>&1; then
    rows="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
p = d["modelPicker"]
print(len(p["options"]))
print("yes" if p.get("replaceBuiltInOptions") else "no")
print(" ".join(o["model"] for o in p["options"]))
' "$SETTINGS" 2>/dev/null || true)"
    assert_contains "  ...it lists every model" "5" "$(head -1 <<<"$rows")"
    assert_contains "  ...it replaces the built-in lineup" "yes" "$(sed -n 2p <<<"$rows")"
    assert_contains "  ...slash-qualified ids are included" "deepseek/deepseek-v4.1-flash" "$rows"
    assert_contains "  ...and so are Claude-labelled ids" "anthropic/claude-opus-5.5" "$rows"
  else
    skip "python3 not available — cannot parse the settings file"
  fi
else
  fail "the settings file is written" "$SETTINGS missing"
fi

# A user's own --settings wins: two would fight, and theirs is the one that
# should apply. The notice is advisory, so it is reported under ZYNU_CLAUDE_VERBOSE
# and stays out of a normal launch.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_VERBOSE=1 \
  ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  "$ZC" --settings /tmp/mine.json --version 2>&1 >/dev/null)"
assert_contains "a user --settings is respected" "your --settings wins" "$err"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  "$ZC" --settings /tmp/mine.json --version 2>&1 >/dev/null)"
assert_lacks "a normal launch does not mention --settings" "your --settings wins" "$err"

out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  "$ZC" --settings /tmp/mine.json --version 2>/dev/null)"
assert_contains "  ...and is the only one passed" "[1]=<--settings>" "$out"
assert_contains "  ...with their path" "[2]=</tmp/mine.json>" "$out"

# ZYNU_CLAUDE_NO_PICKER=1 opts out of the settings file entirely.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-nopicker" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  ZYNU_CLAUDE_NO_PICKER=1 "$ZC" --version 2>/dev/null)"
assert_lacks "ZYNU_CLAUDE_NO_PICKER=1 adds no --settings" "--settings" "$out"

# ...and it must opt out on a machine that has already run once. The settings
# file from an earlier run is still on disk, so keying the hand-off off the
# file's existence would keep passing it and the flag would do nothing.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  ZYNU_CLAUDE_NO_PICKER=1 "$ZC" --version 2>/dev/null)"
assert_lacks "ZYNU_CLAUDE_NO_PICKER=1 opts out even with a stale settings file" "--settings" "$out"

# Every Numes id needs behavesAs: even anthropic/claude-* is not an id Claude
# Code's own catalog knows, so without it the warning and the 1M assumption
# come back.
if [[ -f "$SETTINGS" ]] && command -v python3 >/dev/null 2>&1; then
  rows="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
for o in d["modelPicker"]["options"]:
    print(o["model"] + "=" + str(o.get("behavesAs", "")))
' "$SETTINGS" 2>/dev/null || true)"
  assert_contains "a free id borrows a known model's handling" \
    "deepseek/deepseek-v4.1-flash=claude-sonnet-5" "$rows"
  assert_contains "a Claude-labelled Numes id borrows it too" \
    "anthropic/claude-opus-5.5=claude-sonnet-5" "$rows"
else
  skip "cannot check behavesAs without the settings file and python3"
fi


# The window Claude Code plans against comes from the catalog's own
# context_length, not from a hardcoded number: the stub advertises 1048576,
# which Claude Code caps at 1,000,000 (and warns above), so the wrapper clamps.
out="$(run_zc --version)"
assert_contains "the catalog's context length reaches claude (clamped to 1M)" \
  "WINDOW=1000000" "$out"
assert_contains "the Fable tier is pinned too" \
  "FABLE=deepseek/deepseek-v4.1-flash" "$out"
assert_contains "subagents use the selected model" \
  "SUBAGENT=deepseek/deepseek-v4.1-flash" "$out"
# The catalog says 32768 max_output for this fixture, so the output ceiling is
# passed through; nothing bigger than the 32768 ceiling is ever requested.
assert_contains "the output ceiling follows the catalog" "OUTPUT_CAP=32768" "$out"
# A model with 1M or more context keeps Claude Code's 1M assumption enabled.
assert_lacks "a >=1M model leaves the 1M assumption alone" "NO_1M=1" "$out"
# The thinking budget is opt-in: absent by default, honoured when set.
assert_lacks "no thinking budget is forced by default" "THINKING=8192" "$out"
out="$(ZYNU_CLAUDE_THINKING_TOKENS=4096 run_zc --version)"
assert_contains "a requested thinking budget is exported" "THINKING=4096" "$out"

section "providers added on 2026-12-24"

# Selection through the same env-only path the suite uses everywhere else.
# Each new provider is pinned so the test measures its own catalog path, not
# which host happens to be first in a case table.
out="$(ZC_FREE_ONLY=0 run_zc_prov cantrust ctai_live_TEST deepseek/deepseek-v4.1-flash)"
assert_contains "CanTrust runs through its own route" "MODEL=deepseek/deepseek-v4.1-flash" "$out"
assert_contains "CanTrust reaches the proxy" "BASE_URL=http://127.0.0.1:9" "$out"

out="$(ZC_FREE_ONLY=0 run_zc_prov unorouter sk-live_TESTKEY gemini-2.5-flash:free)"
assert_contains "UnoRouter runs through its own route" "MODEL=gemini-2.5-flash:free" "$out"

out="$(ZC_FREE_ONLY=0 run_zc_prov tokenreply sk-live_TESTKEY nemotron-3.5-lightning-free)"
assert_contains "TokenReply runs through its own route" "MODEL=nemotron-3.5-lightning-free" "$out"

out="$(ZC_FREE_ONLY=0 run_zc_prov inferway inferway_live_TEST qwen/qwen4-35b-a3b-uncensored)"
assert_contains "Inferway runs through its own route" "MODEL=qwen/qwen4-35b-a3b-uncensored" "$out"
assert_contains "Inferway's context length reaches claude" "WINDOW=262144" "$out"
out="$(ZC_FREE_ONLY=0 run_zc_prov inferway inferway_live_TEST qwen/qwen4-35b-a3b-uncensored)"
assert_contains "a sub-1M model disables the 1M assumption" "NO_1M=1" "$out"

out="$(ZC_FREE_ONLY=0 run_zc_prov gemini AIzaTESTKEY gemini-3.5-flash-lite)"
assert_contains "Gemini runs through its own route" "MODEL=gemini-3.5-flash-lite" "$out"

out="$(ZC_FREE_ONLY=0 run_zc_prov wandb wandb_v1_TESTKEY deepseek-ai/DeepSeek-V4.1-Flash)"
assert_contains "W&B runs through its own route" "MODEL=deepseek-ai/DeepSeek-V4.1-Flash" "$out"

# Key shape pins the provider when ZYNU_CLAUDE_PROVIDER is absent. These are
# separate providers with separate endpoints, so a wrong match is visible as a
# fetch error against another host rather than as a passing run.
for pair in "ctai_live_TEST|CanTrust" "inferway_live_TEST|Inferway" \
            "AQ.TEST|Gemini" "AIzaTEST|Gemini" "wandb_v1_TEST|W&B"; do
  key="${pair%%|*}"; title="${pair#*|}"
  err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
    ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_API_KEY="$key" ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
  assert_contains "a key shaped like ${key%%_*} selects $title" "$title" "$err"
done

# A base URL also pins the provider it belongs to.
for pair in "https://api.cantrustai.xyz|CanTrust" \
            "https://api.unorouter.com|UnoRouter" \
            "https://api.tokenreply.com|TokenReply" \
            "https://api.inferway.ai/v1|Inferway" \
            "https://generativelanguage.googleapis.com/v1beta/openai|Gemini" \
            "https://api.inference.wandb.ai|W&B"; do
  base="${pair%%|*}"; title="${pair#*|}"
  err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
    ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=x \
    ZYNU_CLAUDE_BASE_URL="$base" "$ZC" --version 2>&1 >/dev/null)"
  assert_contains "a base url at $base selects $title" "$title" "$err"
done

# Every new provider takes its own catalog path; a wrong path is a 404 on the
# real host, and the stub answers only the exact URL each provider expects.
assert_contains "CanTrust uses /api/models" "MODEL=stepfun/step-5-preview" \
  "$(ZC_MODEL=stepfun/step-5-preview ZC_FREE_ONLY=0 run_zc_prov cantrust ctai_live_TEST stepfun/step-5-preview)"
assert_contains "UnoRouter uses /v1/models" "MODEL=openai/gpt-6-luna" \
  "$(ZC_FREE_ONLY=0 run_zc_prov unorouter sk-live_TESTKEY openai/gpt-6-luna)"
assert_contains "TokenReply uses /v1/models" "MODEL=claude-haiku-5.5" \
  "$(ZC_FREE_ONLY=0 run_zc_prov tokenreply sk-live_TESTKEY claude-haiku-5.5)"
assert_contains "Gemini uses /v1beta/openai/models" "MODEL=gemma-4-26b-a4b-it" \
  "$(ZC_FREE_ONLY=0 run_zc_prov gemini AIzaTESTKEY gemma-4-26b-a4b-it)"
assert_contains "W&B uses /v1/models" "MODEL=meta-llama/Llama-3.3-70B-Instruct" \
  "$(ZC_FREE_ONLY=0 run_zc_prov wandb wandb_v1_TESTKEY meta-llama/Llama-3.3-70B-Instruct)"

# The native credential probe must fail closed: a transport failure or a 5xx
# from /v1/messages proves nothing about the key and must not pass validation.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZC_NATIVE_STATUS=000 \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$NSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=unorouter ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY \
  ZYNU_CLAUDE_MODEL=gemini-2.5-flash:free "$ZC" --version 2>&1 >/dev/null)"; rc=$?
assert_eq "an unreachable native probe fails validation" "2" "$rc"
assert_contains "  ...and names the message endpoint" "could not reach" "$err"
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZC_NATIVE_STATUS=502 \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$NSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=unorouter ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY \
  ZYNU_CLAUDE_MODEL=gemini-2.5-flash:free "$ZC" --version 2>&1 >/dev/null)"; rc=$?
assert_eq "a 5xx native probe fails validation" "2" "$rc"
assert_contains "  ...and reports the probe failure" "credential probe (HTTP 502)" "$err"
# A non-200 catalog error names the provider's own catalog path, not /v1/models.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZC_MODELS_OVERRIDE=404 \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$NSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=cantrust ZYNU_CLAUDE_API_KEY=ctai_live_TEST \
  ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash "$ZC" --version 2>&1 >/dev/null)"; rc=$?
assert_eq "a catalog error exits 2" "2" "$rc"
assert_contains "  ...and names CanTrust's /api/models path" "/api/models answered HTTP 404" "$err"

section "new provider catalogs: filtering and prices"

# CanTrust: {"models":[...]}, tier free overrides a reference rate, listed:false
# and non-text kinds are dropped, paid rates are per 1M USD.
out="$(ZC_FREE_ONLY=1 \
       run_zc_prov cantrust ctai_live_TEST deepseek/deepseek-v4.1-flash)"
assert_contains "CanTrust keeps its free tier" "MODEL=deepseek/deepseek-v4.1-flash" "$out"
settings="$NSTATE/cantrust-claude-settings.json"
if [[ -f "$settings" ]]; then
  if python3 - "$settings" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "deepseek/deepseek-v4.1-flash" in ids, ids
assert "meta/muse-image" not in ids, ids
assert "deepseek/deepseek-v4-flash" not in ids, ids
assert "stepfun/step-5-preview" not in ids, ids
PY
  then pass "CanTrust drops unlisted and image rows when free-only is on"
  else fail "CanTrust drops unlisted and image rows when free-only is on" \
       "settings file kept a row that should be filtered"; fi
else
  fail "CanTrust writes its own settings file" "$settings missing"
fi

# ...and with free-only off the paid row returns with its normalized price.
out="$(ZC_FREE_ONLY=0 run_zc_prov cantrust ctai_live_TEST deepseek/deepseek-v4.1-flash)"
if [[ -f "$settings" ]]; then
  if python3 - "$settings" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "stepfun/step-5-preview" in ids, ids
assert "meta/muse-image" not in ids, ids
assert "deepseek/deepseek-v4-flash" not in ids, ids
PY
  then pass "CanTrust shows paid rows when free-only is off; image and unlisted stay out"
  else fail "CanTrust shows paid rows when free-only is off; image and unlisted stay out" \
       "wrong rows in settings file"; fi
fi

# UnoRouter: :free magic suffix, endpoint-type filtering, non-chat markers.
out="$(ZC_FREE_ONLY=1 ZC_MODEL=gemini-2.5-flash:free \
       run_zc_prov unorouter sk-live_TESTKEY gemini-2.5-flash:free)"
if [[ -f "$NSTATE/unorouter-claude-settings.json" ]] && python3 - "$NSTATE/unorouter-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "gemini-2.5-flash:free" in ids, ids
assert "cohere-command-a:free" in ids, ids
assert "openai/gpt-6-luna" not in ids, ids
assert "gpt-image-2" not in ids, ids
assert "bge-m3:free" not in ids, ids
PY
then pass "UnoRouter keeps :free chat rows and drops paid, image and embedding rows"
else fail "UnoRouter keeps :free chat rows and drops paid, image and embedding rows" \
     "unexpected rows in unorouter settings"; fi

# TokenReply: -free suffix counts as free; embedding-looking ids are dropped.
out="$(ZC_FREE_ONLY=1 run_zc_prov tokenreply sk-live_TESTKEY nemotron-3.5-lightning-free)"
if [[ -f "$NSTATE/tokenreply-claude-settings.json" ]] && python3 - "$NSTATE/tokenreply-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "nemotron-3.5-lightning-free" in ids, ids
assert "glm-5.3-flash-free" in ids, ids
assert "claude-haiku-5.5" not in ids, ids
assert "text-embedding-4-free" not in ids, ids
PY
then pass "TokenReply treats -free ids as free and drops embeddings"
else fail "TokenReply treats -free ids as free and drops embeddings" \
     "unexpected rows in tokenreply settings"; fi

# Inferway: the known free-daily-allowance model is free; chat-disabled rows go.
out="$(ZC_FREE_ONLY=1 run_zc_prov inferway inferway_live_TEST qwen/qwen4-35b-a3b-uncensored)"
if [[ -f "$NSTATE/inferway-claude-settings.json" ]] && python3 - "$NSTATE/inferway-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert ids == ["qwen/qwen4-35b-a3b-uncensored"], ids
PY
then pass "Inferway marks its free model free and drops chat-disabled rows"
else fail "Inferway marks its free model free and drops chat-disabled rows" \
     "unexpected rows in inferway settings"; fi

out="$(ZC_FREE_ONLY=0 run_zc_prov inferway inferway_live_TEST qwen/qwen4-35b-a3b-uncensored)"
if [[ -f "$NSTATE/inferway-claude-settings.json" ]] && python3 - "$NSTATE/inferway-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "anthropic/claude-haiku-5.5" in ids, ids
assert "meta/llama-embed" not in ids, ids
PY
then pass "Inferway shows its paid row and keeps chat-disabled rows out"
else fail "Inferway shows its paid row and keeps chat-disabled rows out" \
     "unexpected rows in inferway settings"; fi

# Gemini: ids lose the models/ prefix, TTS/image/AQA are dropped, and since
# Gemini publishes no prices free-only is lifted with a warning instead of
# emptying the list.
out="$(ZC_FREE_ONLY=1 run_zc_prov gemini AIzaTESTKEY gemini-3.5-flash-lite)"
assert_contains "Gemini strips the models/ prefix" "gemini-3.5-flash-lite" \
  "$(grep -o 'gemini-3.5-flash-lite' "$NSTATE/gemini-claude-settings.json" 2>/dev/null || true)"
if [[ -f "$NSTATE/gemini-claude-settings.json" ]] && python3 - "$NSTATE/gemini-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "gemini-3.5-flash-lite" in ids, ids
assert "gemini-3.5-flash" in ids, ids
assert "gemma-4-26b-a4b-it" in ids, ids
assert "gemini-3.5-flash-tts" not in ids, ids
assert "gemini-3.1-flash-image" not in ids, ids
assert "aqa" not in ids, ids
PY
then pass "Gemini drops TTS, image and aqa ids after stripping models/"
else fail "Gemini drops TTS, image and aqa ids after stripping models/" \
     "unexpected rows in gemini settings"; fi

err="$(ZC_FREE_ONLY=1 env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$(mktemp -d "$SBX/gemstate.XXXX")" \
  ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_PROVIDER=gemini ZYNU_CLAUDE_API_KEY=AIzaTESTKEY \
  ZYNU_CLAUDE_MODEL=gemini-3.5-flash-lite "$ZC" --version 2>&1 >/dev/null)"
assert_contains "Gemini lifts free-only with an explanation" \
  "publishes no per-token prices" "$err"
assert_contains "Gemini still starts on the full catalog" "Gemini" "$err"

# W&B: priced n/a, all rows listed, free-only lifted rather than emptied.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$(mktemp -d "$SBX/wbstate.XXXX")" \
  ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY=1 ZYNU_CLAUDE_PROVIDER=wandb \
  ZYNU_CLAUDE_API_KEY=wandb_v1_TESTKEY \
  ZYNU_CLAUDE_MODEL=deepseek-ai/DeepSeek-V4.1-Flash "$ZC" --version 2>&1 >/dev/null)"
assert_contains "W&B lifts free-only with an explanation" \
  "publishes no per-token prices" "$err"
assert_contains "W&B still starts on the full catalog" "W&B" "$err"

section "new provider wrappers: selection, keys and base urls"

# Each of the seven was added on 2026-12-24. Selection here is pinned through
# ZYNU_CLAUDE_PROVIDER so it measures that provider's own route and catalog.
for pair in \
  "deepai|deepai_live_TEST|deepai/glm-5.3-flash|DeepAI" \
  "tokenrouter|sk-live_TESTKEY|deepseek/deepseek-v4.1-flash-1214-free|TokenRouter" \
  "literouter|sk-live_TESTKEY|deepseek-flash-thinking:free|LiteRouter" \
  "beatapi|sk-live_TESTKEY|deepseek-v4.1-flash-free|BeatAPI" \
  "aihubmix|sk-live_TESTKEY|coding-glm-5-free|AIHubMix" \
  "apinex|sk-apxTEST|free/deepseek-v4.1-flash|APInex" \
  "sandbase|sk-live_TESTKEY|deepseek/deepseek-v4.1-flash:free|Sandbase"; do
  IFS='|' read -r p key model title <<<"$pair"
  out="$(ZC_FREE_ONLY=0 run_zc_prov "$p" "$key" "$model")"
  assert_contains "$title runs through its own route" "MODEL=$model" "$out"
  assert_contains "$title reaches the proxy" "BASE_URL=http://127.0.0.1:9" "$out"
done

# DeepAI is the one provider whose catalog and chat need api-key plus the lane
# headers, and whose catalogue id keeps the deepai/ prefix on the wire only.
grep -qF 'DEEPAI_INSTANCE_ID="00000000000000000000000000000000"' "$REPO/scripts/zynu-claude" \
  && pass "DeepAI uses a 32-zero instance id" \
  || fail "DeepAI uses a 32-zero instance id" "DEEPAI_INSTANCE_ID not 32 zeros"
grep -qF 'api-key: $API_KEY' "$REPO/scripts/zynu-claude" \
  && pass "DeepAI sends api-key, not bearer" \
  || fail "DeepAI sends api-key, not bearer" "api-key header missing"
grep -qF 'X-DeepAI-Code-Theos: 7' "$REPO/scripts/zynu-claude" \
  && pass "DeepAI sends the Theos lane header" \
  || fail "DeepAI sends the Theos lane header" "Theos header missing"
grep -qF 'X-DeepAI-Code-Instance: $DEEPAI_INSTANCE_ID' "$REPO/scripts/zynu-claude" \
  && pass "DeepAI sends the instance id header" \
  || fail "DeepAI sends the instance id header" "instance header missing"
grep -qF 'deepai_code/models' "$REPO/scripts/zynu-claude" \
  && pass "DeepAI fetches its own /deepai_code/models catalog" \
  || fail "DeepAI fetches its own /deepai_code/models catalog" "catalog path missing"
grep -qF 'deepai_code/chat/completions' "$REPO/scripts/zynu-claude" \
  && pass "DeepAI probes /deepai_code/chat/completions" \
  || fail "DeepAI probes /deepai_code/chat/completions" "probe path missing"

# Key shape pins the provider when ZYNU_CLAUDE_PROVIDER is absent.
for pair in "deepai_live_TEST|DeepAI" "sk-apxTEST|APInex"; do
  key="${pair%%|*}"; title="${pair#*|}"
  err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
    ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_API_KEY="$key" ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
  assert_contains "a key shaped like ${key%%_*} selects $title" "$title" "$err"
done

# A base URL also pins the provider it belongs to.
for pair in "https://api.deepai.org|DeepAI" \
            "https://api.tokenrouter.com|TokenRouter" \
            "https://api.literouter.com|LiteRouter" \
            "https://direct.beatapi.io|BeatAPI" \
            "https://aihubmix.com|AIHubMix" \
            "https://api.apinex.bond|APInex" \
            "https://api.sandbase.ai|Sandbase"; do
  base="${pair%%|*}"; title="${pair#*|}"
  err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KSSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
    ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=x \
    ZYNU_CLAUDE_BASE_URL="$base" "$ZC" --version 2>&1 >/dev/null)"
  assert_contains "a base url at $base selects $title" "$title" "$err"
done

# modelPicker ids from a provider's own settings file, one per line.
prov_ids() {
  python3 - "$1" <<'PYIDS'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    raise SystemExit(0)
for o in d.get("modelPicker", {}).get("options", []):
    print(o.get("model", ""))
PYIDS
}

# DeepAI: free-only keeps the free Theos model only; audio and paid rows go.
CSTATE="$SBX/state-deepai-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov deepai deepai_live_TEST deepai/glm-5.3-flash)"
assert_contains "DeepAI reports the catalogue output ceiling" "OUTPUT_CAP=8192" "$out"
assert_contains "DeepAI's sub-1M model disables the 1M assumption" "NO_1M=1" "$out"
if prov_ids "$CSTATE/deepai-claude-settings.json" | grep -qx 'deepai/glm-5.3-flash' &&
   ! prov_ids "$CSTATE/deepai-claude-settings.json" | grep -qE 'audio-tts|glm-5.3-pro'; then
  pass "DeepAI keeps its free model and drops audio and paid rows"
else
  fail "DeepAI keeps its free model and drops audio and paid rows" \
       "rows: $(prov_ids "$CSTATE/deepai-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov deepai deepai_live_TEST deepai/glm-5.3-flash)"
if prov_ids "$CSTATE/deepai-claude-settings.json" | grep -qx 'deepai/glm-5.3-pro' &&
   ! prov_ids "$CSTATE/deepai-claude-settings.json" | grep -q 'audio-tts'; then
  pass "DeepAI shows paid rows when free-only is off; audio stays out"
else
  fail "DeepAI shows paid rows when free-only is off; audio stays out" \
       "rows: $(prov_ids "$CSTATE/deepai-claude-settings.json" | tr '\n' ' ')"
fi

# TokenRouter: free ids carry -free or :free; the priced gpt row stays out when
# free-only is on and returns when it is off.
CSTATE="$SBX/state-tokenrouter-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov tokenrouter sk-live_TESTKEY deepseek/deepseek-v4.1-flash-1214-free)"
if prov_ids "$CSTATE/tokenrouter-claude-settings.json" | grep -qx 'deepseek/deepseek-v4.1-flash-1214-free' &&
   prov_ids "$CSTATE/tokenrouter-claude-settings.json" | grep -qx 'nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free' &&
   ! prov_ids "$CSTATE/tokenrouter-claude-settings.json" | grep -q 'openai/gpt-6-luna'; then
  pass "TokenRouter keeps :free and -free rows when free-only is on"
else
  fail "TokenRouter keeps :free and -free rows when free-only is on" \
       "rows: $(prov_ids "$CSTATE/tokenrouter-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov tokenrouter sk-live_TESTKEY deepseek/deepseek-v4.1-flash-1214-free)"
if prov_ids "$CSTATE/tokenrouter-claude-settings.json" | grep -qx 'openai/gpt-6-luna'; then
  pass "TokenRouter shows its priced row when free-only is off"
else
  fail "TokenRouter shows its priced row when free-only is off" \
       "rows: $(prov_ids "$CSTATE/tokenrouter-claude-settings.json" | tr '\n' ' ')"
fi

# LiteRouter: :free rows only under free-only; the :metered paid row returns
# when free-only is off, and 200k context disables the 1M assumption.
CSTATE="$SBX/state-literouter-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov literouter sk-live_TESTKEY deepseek-flash-thinking:free)"
assert_contains "LiteRouter's 200k model disables the 1M assumption" "NO_1M=1" "$out"
if prov_ids "$CSTATE/literouter-claude-settings.json" | grep -qx 'deepseek-flash-thinking:free' &&
   prov_ids "$CSTATE/literouter-claude-settings.json" | grep -qx 'glm-5.3-flash:free' &&
   ! prov_ids "$CSTATE/literouter-claude-settings.json" | grep -q 'claude-sonnet-4.6:metered'; then
  pass "LiteRouter keeps :free rows and drops :metered rows when free-only is on"
else
  fail "LiteRouter keeps :free rows and drops :metered rows when free-only is on" \
       "rows: $(prov_ids "$CSTATE/literouter-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov literouter sk-live_TESTKEY deepseek-flash-thinking:free)"
if prov_ids "$CSTATE/literouter-claude-settings.json" | grep -qx 'claude-sonnet-4.6:metered'; then
  pass "LiteRouter shows its :metered row when free-only is off"
else
  fail "LiteRouter shows its :metered row when free-only is off" \
       "rows: $(prov_ids "$CSTATE/literouter-claude-settings.json" | tr '\n' ' ')"
fi

# BeatAPI: family=free rows are free; non-chat embed and family=tool stay out.
CSTATE="$SBX/state-beatapi-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov beatapi sk-live_TESTKEY deepseek-v4.1-flash-free)"
if prov_ids "$CSTATE/beatapi-claude-settings.json" | grep -qx 'deepseek-v4.1-flash-free' &&
   prov_ids "$CSTATE/beatapi-claude-settings.json" | grep -qx 'glm-5.3-flash-free' &&
   ! prov_ids "$CSTATE/beatapi-claude-settings.json" | grep -qE 'claude-fable-5-1|embed-test'; then
  pass "BeatAPI keeps family=free rows and drops paid and embed rows"
else
  fail "BeatAPI keeps family=free rows and drops paid and embed rows" \
       "rows: $(prov_ids "$CSTATE/beatapi-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov beatapi sk-live_TESTKEY deepseek-v4.1-flash-free)"
if prov_ids "$CSTATE/beatapi-claude-settings.json" | grep -qx 'claude-fable-5-1' &&
   ! prov_ids "$CSTATE/beatapi-claude-settings.json" | grep -q 'embed-test'; then
  pass "BeatAPI shows its paid chat row when free-only is off; embed stays out"
else
  fail "BeatAPI shows its paid chat row when free-only is off; embed stays out" \
       "rows: $(prov_ids "$CSTATE/beatapi-claude-settings.json" | tr '\n' ' ')"
fi

# AIHubMix: -free llm rows with a usable endpoint; placeholder, decision and
# non-chat rows stay out.
CSTATE="$SBX/state-aihubmix-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov aihubmix sk-live_TESTKEY coding-glm-5-free)"
assert_contains "AIHubMix's 131072 output ceiling is capped at 32768" "OUTPUT_CAP=32768" "$out"
if prov_ids "$CSTATE/aihubmix-claude-settings.json" | grep -qx 'coding-glm-5-free' &&
   prov_ids "$CSTATE/aihubmix-claude-settings.json" | grep -qx 'coding-glm-5.3-flash-free' &&
   ! prov_ids "$CSTATE/aihubmix-claude-settings.json" | grep -qE 'glm-5.3-free|span-01-lite-free|paid-coding-model'; then
  pass "AIHubMix keeps usable free llm rows and drops placeholders and decision rows"
else
  fail "AIHubMix keeps usable free llm rows and drops placeholders and decision rows" \
       "rows: $(prov_ids "$CSTATE/aihubmix-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov aihubmix sk-live_TESTKEY coding-glm-5-free)"
if prov_ids "$CSTATE/aihubmix-claude-settings.json" | grep -qx 'paid-coding-model' &&
   ! prov_ids "$CSTATE/aihubmix-claude-settings.json" | grep -q 'span-01-lite-free'; then
  pass "AIHubMix shows its paid llm row when free-only is off; decision stays out"
else
  fail "AIHubMix shows its paid llm row when free-only is off; decision stays out" \
       "rows: $(prov_ids "$CSTATE/aihubmix-claude-settings.json" | tr '\n' ' ')"
fi

# APInex: free/ aliases with allowFree=true; allowFree=false and tool-less
# rows stay out, and the paid gemini row returns when free-only is off.
CSTATE="$SBX/state-apinex-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov apinex sk-apxTEST free/deepseek-v4.1-flash)"
if prov_ids "$CSTATE/apinex-claude-settings.json" | grep -qx 'free/deepseek-v4.1-flash' &&
   ! prov_ids "$CSTATE/apinex-claude-settings.json" | grep -qE 'free/hy4-flash|free/drex-v2.0|gemini-4-neon'; then
  pass "APInex keeps allowFree rows and drops allowFree=false, tool-less and paid rows"
else
  fail "APInex keeps allowFree rows and drops allowFree=false, tool-less and paid rows" \
       "rows: $(prov_ids "$CSTATE/apinex-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov apinex sk-apxTEST free/deepseek-v4.1-flash)"
if prov_ids "$CSTATE/apinex-claude-settings.json" | grep -qx 'gemini-4-neon'; then
  pass "APInex shows its paid row when free-only is off"
else
  fail "APInex shows its paid row when free-only is off" \
       "rows: $(prov_ids "$CSTATE/apinex-claude-settings.json" | tr '\n' ' ')"
fi

# Sandbase: the wire id is `name`; enabled llm chat rows only.
CSTATE="$SBX/state-sandbase-new"
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=1 \
       run_zc_prov sandbase sk-live_TESTKEY deepseek/deepseek-v4.1-flash:free)"
if prov_ids "$CSTATE/sandbase-claude-settings.json" | grep -qx 'deepseek/deepseek-v4.1-flash:free' &&
   ! prov_ids "$CSTATE/sandbase-claude-settings.json" | grep -qE 'uuid-|vendor/paid-model|vendor/embed|vendor/disabled:free'; then
  pass "Sandbase keeps enabled free chat rows and drops paid, embedding and disabled rows"
else
  fail "Sandbase keeps enabled free chat rows and drops paid, embedding and disabled rows" \
       "rows: $(prov_ids "$CSTATE/sandbase-claude-settings.json" | tr '\n' ' ')"
fi
out="$(ZC_STATE="$CSTATE" ZC_FREE_ONLY=0 \
       run_zc_prov sandbase sk-live_TESTKEY deepseek/deepseek-v4.1-flash:free)"
if prov_ids "$CSTATE/sandbase-claude-settings.json" | grep -qx 'vendor/paid-model' &&
   ! prov_ids "$CSTATE/sandbase-claude-settings.json" | grep -q 'vendor/embed'; then
  pass "Sandbase shows its paid chat row when free-only is off; embedding stays out"
else
  fail "Sandbase shows its paid chat row when free-only is off; embedding stays out" \
       "rows: $(prov_ids "$CSTATE/sandbase-claude-settings.json" | tr '\n' ' ')"
fi

# The installed per-provider wrapper and proxy must work as installed: the
# wrapper pins the provider and its own proxy, and the proxy refuses another
# provider name even when invoked directly.
INST_DEEPAI="$SBX/.local/bin/zynu-deepai"
if [[ -x "$INST_DEEPAI" && -x "$SBX/.local/bin/zynu-deepai-proxy" ]]; then
  out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-inst-deepai" \
    ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
    ZYNU_CLAUDE_FREE_ONLY=0 DEEPAI_API_KEY=deepai_live_TEST \
    ZYNU_CLAUDE_MODEL=deepai/glm-5.3-flash "$INST_DEEPAI" --version 2>/dev/null)"
  assert_contains "the installed zynu-deepai wrapper selects DeepAI" \
    "MODEL=deepai/glm-5.3-flash" "$out"

  # A stale pin inherited from another provider session must not steer the
  # wrapper: zynu-deepai launched with ZYNU_CLAUDE_PROVIDER=groq and a
  # ZYNU_CLAUDE_PROXY_BIN pointing at Groq's proxy still selects DeepAI, starts
  # DeepAI's own proxy and hands no ZYNU_CLAUDE_* variable to claude.
  ISTATE="$SBX/state-inst-inherit"
  out="$(env -i HOME="$SBX" PATH="$SBX/zcbin:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ISTATE" \
    ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_PROVIDER=groq \
    ZYNU_CLAUDE_PROXY_BIN="$SBX/.local/bin/zynu-groq-proxy" \
    DEEPAI_API_KEY=deepai_live_TEST \
    ZYNU_CLAUDE_MODEL=deepai/glm-5.3-flash "$INST_DEEPAI" --version 2>/dev/null)"
  assert_contains "an inherited provider pin does not steer the wrapper" \
    "MODEL=deepai/glm-5.3-flash" "$out"
  assert_contains "an inherited steering variable is not handed to the session" \
    "ZYNUVARS=<>" "$out"
  if grep -q '^PORT=' "$ISTATE/deepai-proxy.log" 2>/dev/null &&
     [[ ! -e "$ISTATE/groq-proxy.log" ]]; then
    pass "the wrapper starts its own proxy despite an inherited proxy pin"
  else
    fail "the wrapper starts its own proxy despite an inherited proxy pin" \
         "deepai log: $(ls "$ISTATE" 2>/dev/null | tr '\n' ' ')"
  fi
  err="$(python3 "$SBX/.local/bin/zynu-deepai-proxy" --port 0 --provider groq 2>&1)"
  rc=$?
  if [[ "$rc" -ne 0 && "$err" == *"pinned to deepai"* ]]; then
    pass "the installed zynu-deepai-proxy refuses another provider"
  else
    fail "the installed zynu-deepai-proxy refuses another provider" \
         "rc=$rc err=$err"
  fi

  # Without ZYNU_CLAUDE_PROXY_URL the wrapper starts the provider's own proxy
  # binary for the session. The log name is the provider's, and the loopback
  # port proves that process bound and answered its health check.
  RSTATE="$SBX/state-real-launch"
  out="$(env -i HOME="$SBX" PATH="$SBX/zcbin:/usr/bin:/bin" TERM=dumb \
    ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$RSTATE" \
    ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_FREE_ONLY=0 \
    ZYNU_CLAUDE_PROVIDER=deepai ZYNU_CLAUDE_API_KEY=deepai_live_TEST \
    ZYNU_CLAUDE_MODEL=deepai/glm-5.3-flash "$ZC" --version 2>/dev/null)"
  assert_contains "a real launch binds a loopback proxy port" \
    "BASE_URL=http://127.0.0.1:" "$out"
  if grep -q '^PORT=' "$RSTATE/deepai-proxy.log" 2>/dev/null; then
    pass "the real launch started DeepAI's own proxy process"
  else
    fail "the real launch started DeepAI's own proxy process" \
         "no PORT= in $RSTATE/deepai-proxy.log"
  fi
else
  fail "the installed sandbox has zynu-deepai and zynu-deepai-proxy" \
       "files missing under $SBX/.local/bin"
fi

section "per-provider state does not intersect"

SSTATE="$SBX/state-isolated"
rm -rf "$SSTATE"
# A first Numes run writes the legacy unsuffixed files only.
ZC_STATE="$SSTATE" ZC_FREE_ONLY=0 run_zc_prov numes sk-live_TESTKEY deepseek/deepseek-v4.1-flash >/dev/null
[[ -f "$SSTATE/last-model" ]] && pass "Numes remembers its pick in the legacy file" \
  || fail "Numes remembers its pick in the legacy file" "last-model missing"
[[ -e "$SSTATE/cantrust-last-model" ]] \
  && fail "Numes does not write another provider's file" "cantrust-last-model exists" \
  || pass "Numes does not write another provider's file"

# Then CanTrust and Gemini runs write only their own suffixed files.
ZC_STATE="$SSTATE" ZC_FREE_ONLY=0 run_zc_prov cantrust ctai_live_TEST deepseek/deepseek-v4.1-flash >/dev/null
ZC_STATE="$SSTATE" ZC_FREE_ONLY=0 run_zc_prov gemini AIzaTESTKEY gemini-3.5-flash-lite >/dev/null
[[ -f "$SSTATE/cantrust-last-model" && -f "$SSTATE/gemini-last-model" ]] \
  && pass "each provider remembers its own model" \
  || fail "each provider remembers its own model" "provider last-model file missing"
assert_eq "Numes' remembered model is not overwritten by CanTrust" \
  "deepseek/deepseek-v4.1-flash" "$(cat "$SSTATE/last-model" 2>/dev/null)"
assert_eq "Gemini's settings file is its own" \
  "gemini-3.5-flash,gemini-3.5-flash-lite,gemma-4-26b-a4b-it" \
  "$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
print(",".join(o["model"] for o in d["modelPicker"]["options"]))
' "$SSTATE/gemini-claude-settings.json" 2>/dev/null || true)"

# A remembered free-only=0 for one provider does not switch it off for another.
S2="$SBX/state-foiso"
rm -rf "$S2"
mkdir -p "$S2"
printf '0\n' > "$S2/cantrust-free-only"
ZC_STATE="$S2" ZC_FREE_ONLY=unset run_zc_prov cantrust ctai_live_TEST deepseek/deepseek-v4.1-flash >/dev/null
if [[ -f "$S2/cantrust-claude-settings.json" ]] && python3 - "$S2/cantrust-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "stepfun/step-5-preview" in ids, ids
PY
then pass "a provider's saved free-only=0 applies to that provider"
else fail "a provider's saved free-only=0 applies to that provider" "paid row missing"; fi
# ...while a different provider with no file still defaults to free-only.
ZC_STATE="$S2" ZC_FREE_ONLY=unset run_zc_prov unorouter sk-live_TESTKEY gemini-2.5-flash:free >/dev/null
if [[ -f "$S2/unorouter-claude-settings.json" ]] && python3 - "$S2/unorouter-claude-settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ids = [o["model"] for o in d["modelPicker"]["options"]]
assert "openai/gpt-6-luna" not in ids, ids
assert "gemini-2.5-flash:free" in ids, ids
PY
then pass "another provider keeps its own default free-only=on"
else fail "another provider keeps its own default free-only=on" "paid row leaked in"; fi

section "proxy isolation across providers"

# Every provider key in the environment must be unset before the proxy starts:
# the proxy falls back to env keys when a request carries none, and a proxy
# launched for one provider must not be able to read another's key.
if grep -qF 'for _p in "${PROVIDERS_ALL[@]}"' "$REPO/scripts/zynu-claude" &&
   grep -qF 'provider_key_var "$_p"' "$REPO/scripts/zynu-claude" &&
   grep -qF 'unset "$_v"' "$REPO/scripts/zynu-claude"; then
  pass "the proxy subprocess unsets every provider's key variable"
else
  fail "the proxy subprocess unsets every provider's key variable" \
       "expected the PROVIDERS_ALL unset loop in start_proxy"
fi

# A keys file is per-provider input, not shared session state. It must never be
# sourced: sourcing exports every provider's key into the wrapper, and the
# claude process and every tool it starts inherit them. The dictating provider's
# own line is still picked up, and the variables are gone before hand-off.
KEYS_SBX="$SBX/keysfile"
rm -rf "$KEYS_SBX"
mkdir -p "$KEYS_SBX/state" "$KEYS_SBX/bin"
cat > "$KEYS_SBX/api-keys.env" <<'EOF'
# one line per provider
export GROQ_API_KEY="gsk_live_TESTGROQ"
DEEPAI_API_KEY='deepai_live_TESTDEEPAI'
OPENROUTER_API_KEY = sk-or-live_TESTOR
SANDBASE_API_KEY=sb_live_TESTSB
NUMES_API_KEY=sk-live_TESTNUMES
EOF
cat > "$KEYS_SBX/bin/curl" <<'EOF'
#!/usr/bin/env bash
url=""
for a in "$@"; do url="$a"; done
case "$url" in
  *api.groq.com/openai/v1/models*)
    printf '{"data":[{"id":"test/model-1","context_length":200000,"pricing":{"prompt":"0","completion":"0"},"supported_parameters":["tools"]}]}\n200' ;;
  *) printf '{"data":{"hash":"h","label":"sk-...","name":"t","disabled":false,"limit":25,"limit_remaining":10}}\n200' ;;
esac
EOF
chmod +x "$KEYS_SBX/bin/curl"
out="$(env -i HOME="$KEYS_SBX" PATH="$KEYS_SBX/bin:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KEYS_SBX/state" \
  ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY=0 ZYNU_CLAUDE_KEYS_FILE="$KEYS_SBX/api-keys.env" \
  ZYNU_CLAUDE_PROVIDER=groq ZYNU_CLAUDE_MODEL=test/model-1 \
  "$ZC" --version 2>/dev/null)"
assert_contains "the keys file supplies the selected provider's key" \
  "TOKEN_HEAD=<gsk_live_T>" "$out"
assert_contains "no provider key variable reaches the claude session" \
  "PROVKEYS=<>" "$out"
assert_lacks "another provider's key is not even loaded from the keys file" \
  "DEEPAI_API_KEY" "$out"
assert_lacks "the keys file is not sourced into the session" \
  "OPENROUTER_API_KEY" "$out"
# A key exported by the caller is used ahead of the keys file, and is still
# removed from the session's environment before hand-off.
out="$(env -i HOME="$KEYS_SBX" PATH="$KEYS_SBX/bin:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$KEYS_SBX/state-envkey" \
  ZYNU_CLAUDE_NO_UPDATE=1 ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY=0 ZYNU_CLAUDE_KEYS_FILE="$KEYS_SBX/api-keys.env" \
  GROQ_API_KEY=gsk_live_ENVKEY \
  ZYNU_CLAUDE_PROVIDER=groq ZYNU_CLAUDE_MODEL=test/model-1 \
  "$ZC" --version 2>/dev/null)"
assert_contains "the caller's own variable wins over the keys file" \
  "TOKEN_HEAD=<gsk_live_E>" "$out"
assert_contains "the caller's key variable is scrubbed before the session" \
  "PROVKEYS=<>" "$out"
# The staleness guard for the source: no `. "$KEYS_FILE"` or `source` remains.
if grep -qE '^[[:space:]]*(\.|source)[[:space:]]+"?\$KEYS_FILE' "$REPO/scripts/zynu-claude"; then
  fail "the wrapper never sources the keys file" "found a source of KEYS_FILE"
else
  pass "the wrapper never sources the keys file"
fi

# The explicit proxy override is honoured for a non-Numes provider too, rather
# than only for Numes.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$SBX/state-proxyiso" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_PROVIDER=cantrust ZYNU_CLAUDE_API_KEY=ctai_live_TEST \
  ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash \
  ZYNU_CLAUDE_VERBOSE=1 "$ZC" --version 2>&1 >/dev/null)"
assert_contains "the proxy override is honoured for CanTrust" \
  "endpoint: http://127.0.0.1:9" "$err"
assert_lacks "the override is not reported as ignored" "ignoring ZYNU_CLAUDE_PROXY_URL" "$err"

# The real proxy binary is launched per provider: one process per session with
# the provider name passed through, never a shared global proxy.
grep -qF -- '--provider "$PROVIDER"' "$REPO/scripts/zynu-claude" \
  && pass "the wrapper passes its provider name to the proxy" \
  || fail "the wrapper passes its provider name to the proxy" "--provider missing"

# Each provider has its own executable wrapper and its own executable proxy,
# and neither is a shared steerable file. The proxy pins its provider with
# default_provider, so invoking it cannot drift to another provider's profile.
missing_pair=""
missing_pin=""
for p in numes nvidia coarena tokenharbor openrouter kenari crowllm logfare groq \
         cantrust unorouter tokenreply inferway gemini wandb deepai tokenrouter \
         literouter beatapi aihubmix apinex sandbase; do
  [[ -x "$REPO/scripts/wrappers/zynu-$p" ]] || missing_pair+=" wrapper:zynu-$p"
  [[ -x "$REPO/scripts/proxies/zynu-$p-proxy" ]] || missing_pair+=" proxy:zynu-$p-proxy"
  grep -qF "default_provider=\"$p\"" "$REPO/scripts/proxies/zynu-$p-proxy" 2>/dev/null \
    || missing_pin+=" zynu-$p-proxy"
done
[[ -z "$missing_pair" ]] && pass "every provider has its own wrapper and proxy file" \
  || fail "every provider has its own wrapper and proxy file" "missing:$missing_pair"
[[ -z "$missing_pin" ]] && pass "every provider proxy pins its own default_provider" \
  || fail "every provider proxy pins its own default_provider" "unpinned:$missing_pin"

# A wrapper must always pin its own proxy binary. Guarding that assignment on
# an inherited ZYNU_CLAUDE_PROXY_BIN lets a provider session started from
# inside another provider's session reuse the other provider's proxy.
bad_steer=""
for p in numes nvidia coarena tokenharbor openrouter kenari crowllm logfare groq \
         cantrust unorouter tokenreply inferway gemini wandb deepai tokenrouter \
         literouter beatapi aihubmix apinex sandbase; do
  w="$REPO/scripts/wrappers/zynu-$p"
  if ! grep -qF 'ZYNU_CLAUDE_PROXY_BIN="$_proxy"' "$w" 2>/dev/null ||
     grep -qF '${ZYNU_CLAUDE_PROXY_BIN:-}' "$w" 2>/dev/null; then
    bad_steer+=" zynu-$p"
  fi
done
[[ -z "$bad_steer" ]] && pass "every provider wrapper pins its own proxy unconditionally" \
  || fail "every provider wrapper pins its own proxy unconditionally" "guarded:$bad_steer"

# The per-provider proxies must be independently startable: point one at a
# fake upstream and it serves that provider's profile without --provider.

section "wrapper: failure modes"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb ZC_STATUS=401 \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_BAD ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a rejected environment key exits 2" "2" "$?"
assert_contains "a rejected environment key says where to rotate" \
  "Rotate it at https://numes.ai/dashboard/keys" "$err"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb ZC_STATUS=000 \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_eq "an unreachable API exits 2" "2" "$?"
assert_contains "an unreachable API names the host" \
  "could not reach https://api.numes.ai/api/v1" "$err"

err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb ZC_MODELS='{"data":[]}' \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_FREE_ONLY=0 \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY "$ZC" --version 2>&1 >/dev/null)"
assert_eq "an empty catalog exits 2" "2" "$?"
assert_contains "an empty catalog says so" "returned no models this key can use" "$err"

# /key is the credential probe; a 200 catalog proves nothing because Numes'
# catalogue route is not the one that reports a bad key.
err="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZC_KEY_STATUS=401 ZC_MODELS_STATUS=200 \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_BAD ZYNU_CLAUDE_MODEL=x "$ZC" --version 2>&1 >/dev/null)"
assert_eq "a bad key is caught even when the catalog answers 200" "2" "$?"

env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN=/nonexistent/claude ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY "$ZC" --version >/dev/null 2>&1
assert_eq "missing claude binary exits 2" "2" "$?"

# A non-zero exit from claude must pass through untouched, not become 2.
cat > "$SBX/stub-fail" <<'EOF'
#!/usr/bin/env bash
exit 42
EOF
chmod +x "$SBX/stub-fail"
env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$SBX/stub-fail" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=deepseek/deepseek-v4.1-flash "$ZC" \
  >/dev/null 2>&1
assert_eq "claude's exit code passes through" "42" "$?"

section "stdout hygiene"

out="$(run_zc --version)"
assert_contains "stub output reaches stdout" "ARGC=3" "$out"
if [[ "$out" == *"[zynu-claude]"* ]]; then
  fail "diagnostics stay off stdout" "found a [zynu-claude] line on stdout"
else pass "diagnostics stay off stdout (clean)"; fi

# Even the advisory warnings must not pollute stdout, or `-p ... | jq` breaks.
out="$(env -i HOME="$SBX" PATH="$ZCURL:/usr/bin:/bin" TERM=dumb \
  ZYNU_CLAUDE_BIN="$STUB" ZYNU_CLAUDE_STATE_DIR="$ZSTATE" ZYNU_CLAUDE_NO_UPDATE=1 \
  ZYNU_CLAUDE_PROXY_URL="http://127.0.0.1:9" \
  ZYNU_CLAUDE_API_KEY=sk-live_TESTKEY ZYNU_CLAUDE_MODEL=moonshotai/kimi-k3.1-pro \
  ANTHROPIC_BASE_URL="https://coarena.ai/api" "$ZC" --version 2>/dev/null)"
assert_lacks "the inherited-route warning does not reach stdout" "[zynu-claude]" "$out"

# ---------------------------------------------------- translation proxy ---

section "translation proxy"

# The proxy is the load-bearing piece of the Numes route: Claude Code speaks
# Anthropic Messages and Numes speaks OpenAI Chat Completions. The test suite
# is Python (stdlib unittest) and starts a fake upstream plus the real proxy.
if [[ -f "$REPO/tests/test-proxy-engine.py" ]] && command -v python3 >/dev/null 2>&1; then
  if out="$(python3 "$REPO/tests/test-proxy-engine.py" 2>&1)"; then
    pass "translation proxy, profiles and rate-limit absorption"
  else
    fail "translation proxy, profiles and rate-limit absorption" "$out"
  fi
else
  skip "python3 or tests/test-proxy-engine.py missing"
fi

# ------------------------------------------------------- auto-update ------

section "auto-update"

# A throwaway origin and clone. The updater only ever talks to whatever
# `origin` the checkout has, so a local bare repo exercises every path -
# fast-forward, up to date, dirty, diverged - without network access.
if ! command -v git >/dev/null 2>&1; then
  skip "git not installed - cannot exercise the updater"
else
  UP_SBX="$(mktemp -d "${TMPDIR:-/tmp}/zynu-test-update-XXXXXX")"
  ORIGIN="$UP_SBX/origin.git"
  CLONE="$UP_SBX/clone"
  STATE="$UP_SBX/state"

  git init -q --bare "$ORIGIN"
  git clone -q "$ORIGIN" "$CLONE" 2>/dev/null
  git -C "$CLONE" config user.name "Test"
  git -C "$CLONE" config user.email "test@example.invalid"
  # Minimal checkout: the updater re-runs install.sh, so it must be present
  # and must succeed without touching the network or the real $HOME.
  cat > "$CLONE/install.sh" <<'EOF'
#!/usr/bin/env bash
printf 'installed %s\n' "$(cat "$(dirname "$0")/VERSION")" >> "${UPDATE_MARK:?}"
EOF
  chmod +x "$CLONE/install.sh"
  printf 'v1\n' > "$CLONE/VERSION"
  git -C "$CLONE" add -A
  git -C "$CLONE" commit -qm v1
  branch="$(git -C "$CLONE" symbolic-ref --short HEAD)"
  git -C "$CLONE" push -q origin "$branch"

  mkdir -p "$STATE"
  printf 'ZYNU_CLAUDE_AUTO_UPDATE=1\nZYNU_CLAUDE_REPO_DIR=%q\nZYNU_CLAUDE_REPO_BRANCH=%q\n' \
    "$CLONE" "$branch" > "$STATE/update.conf"

  up() {
    env -i HOME="$UP_SBX" PATH="/usr/bin:/bin" TERM=dumb \
      UPDATE_MARK="$STATE/mark" \
      ZYNU_CLAUDE_STATE_DIR="$STATE" ZYNU_CLAUDE_UPDATE_CONF="$STATE/update.conf" \
      ZYNU_CLAUDE_UPDATE_LOG="$STATE/update.log" \
      ZYNU_CLAUDE_UPDATE_INTERVAL=0 \
      bash "$REPO/scripts/zynu-claude-update.sh" "$@"
  }

  # 1. up to date: nothing is installed, but it still succeeds.
  up
  assert_eq "updater exits 0 when up to date" "0" "$?"
  assert_contains "updater reports up to date" "already up to date" \
    "$(cat "$STATE/update.log" 2>/dev/null)"

  # 2. a new upstream commit is fast-forwarded and installed.
  git -C "$CLONE" pull -q origin "$branch"
  printf 'v2\n' > "$CLONE/VERSION"
  git -C "$CLONE" commit -qam v2
  git -C "$CLONE" push -q origin "$branch"
  # Put the clone back one commit, so the updater has work to do.
  git -C "$CLONE" reset -q --hard HEAD~1
  up
  assert_contains "updater fast-forwards" "updated " "$(cat "$STATE/update.log")"
  assert_eq "fast-forward reaches the new commit" "v2" "$(cat "$CLONE/VERSION")"
  assert_contains "installer ran after the update" "installed v2" \
    "$(cat "$STATE/mark" 2>/dev/null)"

  # 3. a dirty checkout is left alone.
  printf 'local edit\n' >> "$CLONE/VERSION"
  before="$(git -C "$CLONE" rev-parse HEAD)"
  git -C "$CLONE" pull -q origin "$branch" >/dev/null 2>&1 || true
  up
  assert_contains "dirty checkout is not updated" "has local changes" \
    "$(cat "$STATE/update.log")"
  assert_eq "dirty checkout keeps its HEAD" "$before" "$(git -C "$CLONE" rev-parse HEAD)"
  git -C "$CLONE" checkout -q -- VERSION

  # 4. a diverged branch (local commit) is not merged or reset.
  printf 'local\n' > "$CLONE/LOCAL"
  git -C "$CLONE" add -A
  git -C "$CLONE" commit -qm local-only
  # Advance origin separately.
  other="$UP_SBX/other"
  git clone -q "$ORIGIN" "$other" 2>/dev/null
  git -C "$other" config user.name "Test"
  git -C "$other" config user.email "test@example.invalid"
  printf 'v3\n' > "$other/VERSION"
  git -C "$other" commit -qam v3
  git -C "$other" push -q origin "$branch"
  before="$(git -C "$CLONE" rev-parse HEAD)"
  up
  assert_contains "diverged checkout is left alone" "has diverged" \
    "$(cat "$STATE/update.log")"
  assert_eq "diverged checkout keeps its local commit" "$before" \
    "$(git -C "$CLONE" rev-parse HEAD)"

  # 5. the rate limit: a second run inside the interval does nothing.
  rm -f "$STATE/last-update-check"
  up
  n1="$(wc -l < "$STATE/update.log")"
  env -i HOME="$UP_SBX" PATH="/usr/bin:/bin" TERM=dumb \
    UPDATE_MARK="$STATE/mark" \
    ZYNU_CLAUDE_STATE_DIR="$STATE" ZYNU_CLAUDE_UPDATE_CONF="$STATE/update.conf" \
    ZYNU_CLAUDE_UPDATE_LOG="$STATE/update.log" \
    bash "$REPO/scripts/zynu-claude-update.sh"
  n2="$(wc -l < "$STATE/update.log")"
  assert_eq "second run inside the interval logs nothing" "$n1" "$n2"

  # 6. opt-out and unconfigured installs are silent no-ops.
  : > "$STATE/update.log"
  printf 'ZYNU_CLAUDE_AUTO_UPDATE=0\n' > "$STATE/update.conf"
  up
  assert_eq "auto-update=0 is a no-op" "0" "$(wc -l < "$STATE/update.log")"
  rm -f "$STATE/update.conf"
  up
  assert_contains "missing config is reported, not crashed on" "not configured" \
    "$(cat "$STATE/update.log")"

  rm -rf "$UP_SBX"
fi

# The wrapper must not run the updater when told not to, and must not fail when
# the updater is absent.
section "auto-update wiring"

if grep -q 'ZYNU_CLAUDE_NO_UPDATE' "$REPO/scripts/zynu-claude"; then
  pass "wrapper honours ZYNU_CLAUDE_NO_UPDATE"
else fail "wrapper ignores ZYNU_CLAUDE_NO_UPDATE"; fi
if grep -q 'zynu-claude-update.sh' "$REPO/install.sh"; then
  pass "installer ships the updater"
else fail "installer does not ship the updater"; fi
if grep -q 'write_update_conf' "$REPO/install.sh"; then
  pass "installer records the checkout"
else fail "installer does not record the checkout"; fi
if grep -q 'zynu-claude-update.ps1' "$REPO/windows/zynu-claude.ps1"; then
  pass "windows wrapper references the updater"
else fail "windows wrapper does not reference the updater"; fi

section "update and uninstall scripts"

for s in update.sh uninstall.sh; do
  if [[ -x "$REPO/$s" ]]; then pass "$s is present and executable"
  else fail "$s is present and executable" "missing or not executable"; fi
  if bash -n "$REPO/$s" 2>/dev/null; then pass "syntax: $s"
  else fail "syntax: $s" "$(bash -n "$REPO/$s" 2>&1)"; fi
done
# update.sh only ever fast-forwards; it must never reset or force.
if grep -q 'merge --ff-only' "$REPO/update.sh" &&
   ! grep -qE 'reset --hard|push --force' "$REPO/update.sh"; then
  pass "update.sh fast-forwards and never forces"
else
  fail "update.sh must fast-forward only" "a reset/force was found"
fi
# uninstall.sh must remove the whole state directory and the shell block.
if grep -q 'rm -rf -- "\$STATE_DIR"' "$REPO/uninstall.sh" &&
   grep -q 'MARKER_BEGIN' "$REPO/uninstall.sh"; then
  pass "uninstall.sh removes state and the shell PATH block"
else
  fail "uninstall.sh is incomplete" "state dir or shell block not handled"
fi

section "bundled skills"

skill_count="$(find "$REPO/skills" -type f -name SKILL.md 2>/dev/null | wc -l)"
[[ "$skill_count" -ge 10 ]] && pass "skills present ($skill_count)" \
  || fail "skills present" "expected at least 10 SKILL.md, found $skill_count"
# Every SKILL.md must open with YAML front matter and a name.
bad=0
while IFS= read -r f; do
  head -1 "$f" | grep -q '^---$' || { bad=$((bad+1)); continue; }
  grep -q '^name:' "$f" || bad=$((bad+1))
done < <(find "$REPO/skills" -type f -name SKILL.md 2>/dev/null)
[[ "$bad" -eq 0 ]] && pass "every SKILL.md has front matter and a name" \
  || fail "some SKILL.md is malformed" "$bad bad file(s)"
# The third-party notices must credit both MIT sources.
if grep -q 'the-book-of-secret-knowledge' "$REPO/THIRD-PARTY-NOTICES.md" &&
   grep -q 'security-audit-skill' "$REPO/THIRD-PARTY-NOTICES.md"; then
  pass "third-party notices credit both sources"
else
  fail "third-party notices miss a source" "attribution is required by MIT"
fi

section "browser engines"

if [[ -x "$REPO/scripts/zynu-browse" ]]; then pass "scripts/zynu-browse is executable"
else fail "scripts/zynu-browse is executable"; fi
if bash -n "$REPO/scripts/zynu-browse" 2>/dev/null; then pass "syntax: scripts/zynu-browse"
else fail "syntax: scripts/zynu-browse"; fi
# The router must know both engines.
for needle in OBSCURA BLADE zynu-browse; do
  grep -q "$needle" "$REPO/scripts/zynu-browse" || fail "zynu-browse mentions $needle"
done
# The installer ships the router and knows how to fetch obscura.
grep -q 'zynu-browse' "$REPO/install.sh" && pass "installer ships zynu-browse" \
  || fail "installer ships zynu-browse"
grep -q 'obscura-' "$REPO/install.sh" && pass "installer fetches obscura by asset name" \
  || fail "installer fetches obscura"
# The web-browsing skill must name both engines.
if grep -qi 'obscura' "$REPO/skills/browser/web-browsing/SKILL.md" &&
   grep -qi 'bladebro' "$REPO/skills/browser/web-browsing/SKILL.md"; then
  pass "web-browsing skill names both engines"
else
  fail "web-browsing skill names both engines" "a routing skill must know its options"
fi
# Every security skill must cross-reference the set.
missing=0
while IFS= read -r f; do
  grep -q 'The skill set' "$f" || missing=$((missing+1))
done < <(find "$REPO/skills" -name SKILL.md -not -path '*/security-audit/*' -not -path '*/web-browsing/*')
[[ "$missing" -eq 0 ]] && pass "security skills cross-reference the set" \
  || fail "security skills cross-reference the set" "$missing without the map"

section "website"

for page in index features skills commands install guide contact privacy terms; do
  [[ -f "$REPO/docs/$page.html" ]] && pass "docs/$page.html present" \
    || fail "docs/$page.html present"
done
[[ -f "$REPO/docs/assets/favicon.svg" ]] && pass "favicon present" || fail "favicon present"
# GitHub Pages serves docs/ from the repo root of the site; without .nojekyll
# it runs the content through Jekyll, which rewrites anything looking like a
# template.
[[ -f "$REPO/docs/.nojekyll" ]] && pass ".nojekyll present for Pages" \
  || fail ".nojekyll present for Pages" "Jekyll would process the site"
# The prose column must be centred, not pinned left, and carry the tool's own
# palette (pink accent, plum base) so the site and the CLI look like one product.
if grep -qE '^\.prose \{' "$REPO/docs/assets/site.css" &&
   awk '/^\.prose \{/,/\}/' "$REPO/docs/assets/site.css" | grep -q 'margin-inline: auto'; then
  pass "prose column is centred"
else
  fail "prose column is centred" ".prose needs margin-inline:auto"
fi
if grep -q -- '--accent: #ff8fd8' "$REPO/docs/assets/site.css" &&
   grep -q -- '--bg: #1b1426' "$REPO/docs/assets/site.css"; then
  pass "site uses the tool palette"
else
  fail "site uses the tool palette" "expected pink #ff8fd8 and plum #1b1426"
fi
if grep -q 'max-width: 760px' "$REPO/docs/assets/site.css"; then
  pass "mobile nav breakpoint present"
else
  fail "mobile nav breakpoint present" "the menu needs to reflow on a phone"
fi

# The landing page is a split hero with a provider strip and an honest
# does/does-not block, not one centred stack.
if grep -q 'land-hero-grid' "$REPO/docs/index.html" &&
   grep -q 'id="main"' "$REPO/docs/index.html" &&
   grep -q 'class="strip"' "$REPO/docs/index.html" &&
   grep -q 'What it does not' "$REPO/docs/index.html"; then
  pass "landing page has the split hero and diff block"
else
  fail "landing page has the split hero and diff block" "old single-stack hero"
fi
# Each page must fit the viewport; nothing may widen it past 100%.
if grep -q 'overflow-x: clip' "$REPO/docs/assets/site.css"; then
  pass "pages are clamped to the viewport width"
else
  fail "pages are clamped to the viewport width" "a wide child can widen the page"
fi

# Pages must fill the width with a real layout, not a thin column, and must not
# carry duplicate sections (one shipped twice before).
if grep -q 'class="wide"' "$REPO/docs/features.html" &&
   grep -q 'class="two"\|class="three"\|class="grid-3"' "$REPO/docs/features.html"; then
  pass "content pages use the wide layout"
else
  fail "content pages use the wide layout" "a thin column leaves half the page empty"
fi
dupes=0
while IFS= read -r f; do
  n="$(grep -oE '<h2[^>]*>[^<]+' "$f" | sort | uniq -d | wc -l)"
  (( n > 0 )) && { dupes=$((dupes+n)); echo "       duplicate heading in $f"; }
done < <(find "$REPO/docs" -name '*.html')
[[ "$dupes" -eq 0 ]] && pass "no duplicate section headings" \
  || fail "no duplicate section headings" "$dupes duplicate(s)"
# Grid children must be pinned so a wide <pre> cannot widen the page.
if grep -q 'min-width: 0' "$REPO/docs/assets/site.css"; then
  pass "grid children are pinned against overflow"
else
  fail "grid children are pinned against overflow" "a wide code block would widen the page"
fi

# No em dashes or emoji (a stated product constraint).
if LC_ALL=C grep -RIqP '\x{2014}|\x{1F300}-\x{1FAFF}|\x{2600}-\x{27BF}' "$REPO/docs" "$REPO/README.md" 2>/dev/null; then
  fail "site and README carry no em dashes or emoji" "one was found"
else
  pass "site and README carry no em dashes or emoji"
fi

# ---------------------------------------------------------------- summary ---

printf '\n%s== summary%s\n' "$c_b" "$c_0"
printf '  %spassed: %d%s\n' "$c_g" "$PASS" "$c_0"
(( FAIL )) && printf '  %sfailed: %d%s\n' "$c_r" "$FAIL" "$c_0"
(( SKIP )) && printf '  %sskipped: %d%s\n' "$c_y" "$SKIP" "$c_0"
printf '\n'

(( FAIL )) && exit 1
exit 0
