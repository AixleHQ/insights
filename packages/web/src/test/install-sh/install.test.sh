#!/bin/sh
# Tests for public/install.sh. Run: sh packages/web/src/test/install-sh/install.test.sh
# Everything runs against a throwaway $HOME and git repo; nothing outside is touched.
set -u

SCRIPT="$(cd "$(dirname "$0")/../../.." && pwd)/public/install.sh"
TOKEN="aixle_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
ORG_TOKEN="aixle_otel_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
PROJECT="11111111-1111-4111-8111-111111111111"
FAILED=0
export AIXLE_NONINTERACTIVE=1

ok() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; FAILED=1; }
check() { # check <name> <command...>
  name="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else fail "$name"; fi
}

new_env() {
  T="$(mktemp -d)"
  mkdir -p "$T/home" "$T/repo"
  (cd "$T/repo" && git init -q)
  export HOME="$T/home"
}

run() { # run <args...>, env-driven, cwd = repo, no tty (setsid detaches it when available)
  (cd "$T/repo" && AIXLE_OTEL_TOKEN="$TOKEN" AIXLE_PROJECT_ID="$PROJECT" \
    sh "$SCRIPT" "$@" </dev/null)
}

# --- desktop: fresh install -------------------------------------------------
new_env
out="$(run --tool claude-code --host otel.example.com 2>&1)"; rc=$?
check "desktop: exits 0" test "$rc" -eq 0
check "desktop: settings.json written" test -f "$HOME/.claude/settings.json"
check "desktop: endpoint normalised" grep -q '"https://otel.example.com:4318"' "$HOME/.claude/settings.json"
check "desktop: helper installed and executable" test -x "$HOME/.aixle/otel-headers.sh"
check "desktop: project marker in repo" grep -q "$PROJECT" "$T/repo/.claude/aixle-project-id"
check "desktop: settings.json is 0600" test "$(stat -c %a "$HOME/.claude/settings.json" 2>/dev/null || stat -f %Lp "$HOME/.claude/settings.json")" = 600
check "desktop: token never printed" sh -c "! printf '%s' \"\$1\" | grep -q aixle_0123" _ "$out"

# --- idempotent re-run --------------------------------------------------------
before="$(cat "$HOME/.claude/settings.json")"
out="$(run --tool claude-code --host otel.example.com 2>&1)"
check "rerun: settings unchanged" test "$before" = "$(cat "$HOME/.claude/settings.json")"
check "rerun: no backups" sh -c "! ls '$HOME/.claude' | grep -q '\.bak\.'"
check "rerun: reports nothing changed" sh -c "printf '%s' \"\$1\" | grep -q 'nothing changed'" _ "$out"

# --- merge keeps unrelated keys and backs up -----------------------------------
new_env
mkdir -p "$HOME/.claude"
printf '{"model":"opus","env":{"FOO":"bar"}}\n' >"$HOME/.claude/settings.json"
run --tool claude-code >/dev/null 2>&1
check "merge: unrelated top-level key kept" grep -q '"model": "opus"' "$HOME/.claude/settings.json"
check "merge: unrelated env key kept" grep -q '"FOO": "bar"' "$HOME/.claude/settings.json"
check "merge: our keys added" grep -q 'OTEL_EXPORTER_OTLP_HEADERS' "$HOME/.claude/settings.json"
check "merge: backup created" sh -c "ls '$HOME/.claude' | grep -q '^settings.json.bak\.'"

# --- invalid JSON is not touched ------------------------------------------------
new_env
mkdir -p "$HOME/.claude"
printf '{ not json' >"$HOME/.claude/settings.json"
run --tool claude-code >/dev/null 2>&1; rc=$?
check "invalid json: fails" test "$rc" -ne 0
check "invalid json: file untouched" test "$(cat "$HOME/.claude/settings.json")" = "{ not json"

# --- cli mode -------------------------------------------------------------------
new_env
run --tool claude-code --mode cli >/dev/null 2>&1
check "cli: otel.json written" test -f "$T/repo/.claude/otel.json"
check "cli: project id in headers" grep -q "X-Aixle-Insights-Project-Id=$PROJECT" "$T/repo/.claude/otel.json"
check "cli: grpc endpoint" grep -q ':4317"' "$T/repo/.claude/otel.json"
check "cli: excluded from git" grep -qx '.claude/otel.json' "$T/repo/.git/info/exclude"
run --tool claude-code --mode cli >/dev/null 2>&1
check "cli: exclude entries not duplicated" test "$(grep -c 'otel.json' "$T/repo/.git/info/exclude")" -eq 2

# --- validation and secrets -----------------------------------------------------
new_env
check "rejects --token flag" sh -c "! sh '$SCRIPT' --tool claude-code --token x </dev/null"
(cd "$T/repo" && AIXLE_OTEL_TOKEN=bad AIXLE_PROJECT_ID="$PROJECT" sh "$SCRIPT" --tool claude-code </dev/null) >/dev/null 2>&1
check "rejects malformed token" test $? -ne 0
(cd "$T/repo" && AIXLE_OTEL_TOKEN="$TOKEN" AIXLE_PROJECT_ID=nope sh "$SCRIPT" --tool claude-code </dev/null) >/dev/null 2>&1
check "rejects non-UUID project id" test $? -ne 0
check "unknown tool rejected" sh -c "! sh '$SCRIPT' --tool vim </dev/null"
check "no files written on validation failure" test ! -e "$HOME/.claude"

# --- cursor ---------------------------------------------------------------------
new_env
mkdir -p "$T/repo/.cursor"
printf '{"version":1,"hooks":{"stop":[{"command":"other.sh"}],"preToolUse":[{"command":"keep.sh"}]}}\n' >"$T/repo/.cursor/hooks.json"
run --tool cursor >/dev/null 2>&1; rc=$?
check "cursor: exits 0" test "$rc" -eq 0
check "cursor: hook script executable" test -x "$T/repo/.cursor/scripts/cursor-otel-hook.py"
check "cursor: hook script is valid python" python3 -m py_compile "$T/repo/.cursor/scripts/cursor-otel-hook.py"
check "cursor: runner executable" test -x "$T/repo/.cursor/scripts/run-otel-hook.sh"
check "cursor: env file has token and project" sh -c "grep -q 'AIXLE_INSIGHTS_OTLP_TOKEN=$TOKEN' '$T/repo/.cursor/.env.hooks' && grep -q 'AIXLE_INSIGHTS_PROJECT_ID=$PROJECT' '$T/repo/.cursor/.env.hooks'"
check "cursor: env file is 0600" test "$(stat -c %a "$T/repo/.cursor/.env.hooks" 2>/dev/null || stat -f %Lp "$T/repo/.cursor/.env.hooks")" = 600
check "cursor: env file excluded from git" grep -qx '.cursor/.env.hooks' "$T/repo/.git/info/exclude"
check "cursor: foreign hook kept" grep -q 'other.sh' "$T/repo/.cursor/hooks.json"
check "cursor: unrelated event kept" grep -q 'keep.sh' "$T/repo/.cursor/hooks.json"
check "cursor: our hook registered" grep -q 'run-otel-hook.sh' "$T/repo/.cursor/hooks.json"
before="$(cat "$T/repo/.cursor/hooks.json" "$T/repo/.cursor/.env.hooks")"
run --tool cursor >/dev/null 2>&1
check "cursor: rerun is a no-op" test "$before" = "$(cat "$T/repo/.cursor/hooks.json" "$T/repo/.cursor/.env.hooks")"
check "cursor: rerun does not duplicate hooks" test "$(grep -c 'run-otel-hook.sh' "$T/repo/.cursor/hooks.json")" -eq 3

# --- codex ----------------------------------------------------------------------
new_env
run --tool codex --host https://otel.example.com:4318 >/dev/null 2>&1; rc=$?
check "codex: exits 0" test "$rc" -eq 0
check "codex: profile written" grep -q 'endpoint = "https://otel.example.com:4318/v1/logs"' "$HOME/.codex/aixle.config.toml"
check "codex: profile has token and project, no user id" sh -c "grep -q 'Bearer $TOKEN' '$HOME/.codex/aixle.config.toml' && ! grep -qi 'User-Id' '$HOME/.codex/aixle.config.toml' && grep -q '$PROJECT' '$HOME/.codex/aixle.config.toml'"
check "codex: profile is 0600" test "$(stat -c %a "$HOME/.codex/aixle.config.toml" 2>/dev/null || stat -f %Lp "$HOME/.codex/aixle.config.toml")" = 600
check "codex: main config untouched" test ! -e "$HOME/.codex/config.toml"
run --tool codex --host https://otel.example.com:4318 >/dev/null 2>&1
check "codex: rerun makes no backup" sh -c "! ls '$HOME/.codex' | grep -q '\.bak\.'"

# --- gemini cli -----------------------------------------------------------------
new_env
mkdir -p "$T/repo/.gemini"
printf '{"theme":"dark","telemetry":{"outfile":"x"}}\n' >"$T/repo/.gemini/settings.json"
printf 'FOO=bar\nOTEL_EXPORTER_OTLP_HEADERS=old\n' >"$T/repo/.gemini/.env"
run --tool gemini-cli >/dev/null 2>&1; rc=$?
check "gemini: exits 0" test "$rc" -eq 0
check "gemini: settings keep unrelated keys" sh -c "grep -q '\"theme\": \"dark\"' '$T/repo/.gemini/settings.json' && grep -q '\"outfile\": \"x\"' '$T/repo/.gemini/settings.json'"
check "gemini: nothing written to the home directory" test ! -e "$HOME/.gemini"
check "gemini: telemetry enabled" grep -q '"enabled": true' "$T/repo/.gemini/settings.json"
check "gemini: env keeps unrelated line" grep -qx 'FOO=bar' "$T/repo/.gemini/.env"
check "gemini: env header replaced once" test "$(grep -c '^OTEL_EXPORTER_OTLP_HEADERS=' "$T/repo/.gemini/.env")" -eq 1
check "gemini: env header has project" grep -q "X-Aixle-Insights-Project-Id=$PROJECT" "$T/repo/.gemini/.env"
check "gemini: env excluded from git" grep -qx '.gemini/.env' "$T/repo/.git/info/exclude"

# --- kiro -----------------------------------------------------------------------
new_env
mkdir -p "$T/repo/.kiro/agents"
printf '{"name":"aixle-insights","model":"auto","hooks":{"stop":[{"command":"other.sh"}]}}\n' >"$T/repo/.kiro/agents/aixle-insights.json"
run --tool kiro >/dev/null 2>&1; rc=$?
check "kiro: exits 0" test "$rc" -eq 0
check "kiro: hook script executable" test -x "$T/repo/.kiro/scripts/kiro-otel-hook.py"
check "kiro: hook script is valid python" python3 -m py_compile "$T/repo/.kiro/scripts/kiro-otel-hook.py"
check "kiro: hook script matches the repo copy" cmp -s "$T/repo/.kiro/scripts/kiro-otel-hook.py" "$(dirname "$SCRIPT")/../../../.kiro/scripts/kiro-otel-hook.py"
check "kiro: runner executable" test -x "$T/repo/.kiro/scripts/run-otel-hook.sh"
check "kiro: env file has token and project" sh -c "grep -q 'AIXLE_INSIGHTS_OTLP_TOKEN=$TOKEN' '$T/repo/.kiro/.env.hooks' && grep -q 'AIXLE_INSIGHTS_PROJECT_ID=$PROJECT' '$T/repo/.kiro/.env.hooks'"
check "kiro: env file is 0600" test "$(stat -c %a "$T/repo/.kiro/.env.hooks" 2>/dev/null || stat -f %Lp "$T/repo/.kiro/.env.hooks")" = 600
check "kiro: env file excluded from git" grep -qx '.kiro/.env.hooks' "$T/repo/.git/info/exclude"
check "kiro: agent keeps unrelated key" grep -q '"model": "auto"' "$T/repo/.kiro/agents/aixle-insights.json"
check "kiro: agent keeps foreign hook" grep -q 'other.sh' "$T/repo/.kiro/agents/aixle-insights.json"
check "kiro: agent registers prompt and stop hooks" sh -c "grep -q userPromptSubmit '$T/repo/.kiro/agents/aixle-insights.json' && grep -q run-otel-hook.sh '$T/repo/.kiro/agents/aixle-insights.json'"
check "kiro: v3 hooks file registers prompt and stop" sh -c "grep -q UserPromptSubmit '$T/repo/.kiro/hooks/aixle-insights.json' && grep -q '\"Stop\"' '$T/repo/.kiro/hooks/aixle-insights.json'"
check "kiro: v3 hooks use the workspace-relative runner" grep -q '"command": ".kiro/scripts/run-otel-hook.sh"' "$T/repo/.kiro/hooks/aixle-insights.json"
check "kiro: nothing written to the home directory" test ! -e "$HOME/.kiro"
before="$(cat "$T/repo/.kiro/agents/aixle-insights.json" "$T/repo/.kiro/hooks/aixle-insights.json" "$T/repo/.kiro/.env.hooks")"
run --tool kiro >/dev/null 2>&1
check "kiro: rerun is a no-op" test "$before" = "$(cat "$T/repo/.kiro/agents/aixle-insights.json" "$T/repo/.kiro/hooks/aixle-insights.json" "$T/repo/.kiro/.env.hooks")"
check "kiro: rerun does not duplicate v3 hooks" test "$(grep -c 'run-otel-hook.sh' "$T/repo/.kiro/hooks/aixle-insights.json")" -eq 2
check "kiro: rerun does not duplicate hooks" test "$(grep -c 'run-otel-hook.sh' "$T/repo/.kiro/agents/aixle-insights.json")" -eq 2

# --- kiro: single version --------------------------------------------------------
new_env
run --tool kiro --kiro-version v3 >/dev/null 2>&1
check "kiro v3 only: workspace hooks written" test -f "$T/repo/.kiro/hooks/aixle-insights.json"
check "kiro v3 only: no agent file" test ! -e "$T/repo/.kiro/agents/aixle-insights.json"
new_env
out="$(run --tool kiro --kiro-version 2 2>&1)"
check "kiro 2.x only: agent written" test -f "$T/repo/.kiro/agents/aixle-insights.json"
check "kiro 2.x only: no workspace hooks" test ! -e "$T/repo/.kiro/hooks/aixle-insights.json"
check "kiro 2.x only: hint shows the agent command" sh -c "printf '%s' '$out' | grep -q 'chat --agent' && ! printf '%s' '$out' | grep -q -- '--v3'"
check "kiro: rejects an unknown version" sh -c "! (cd '$T/repo' && AIXLE_OTEL_TOKEN=x sh '$SCRIPT' --tool kiro --kiro-version 9 </dev/null >/dev/null 2>&1)"

# --- several tools in one run ---------------------------------------------------
new_env
out="$(run --tool claude-code,codex,gemini-cli 2>&1)"; rc=$?
check "multi: exits 0" test "$rc" -eq 0
check "multi: claude code configured (desktop default)" test -f "$HOME/.claude/settings.json"
check "multi: codex configured" test -f "$HOME/.codex/aixle.config.toml"
check "multi: gemini configured" test -f "$T/repo/.gemini/.env"
check "multi: cursor not configured" test ! -e "$T/repo/.cursor"
check "multi: token never printed" sh -c "! printf '%s' \"\$1\" | grep -q aixle_0123" _ "$out"

new_env
run --tool all >/dev/null 2>&1; rc=$?
check "all: exits 0" test "$rc" -eq 0
check "all: every tool is set up" sh -c "test -f '$HOME/.claude/settings.json' && test -f '$HOME/.codex/aixle.config.toml' && test -f '$T/repo/.gemini/.env' && test -f '$T/repo/.cursor/hooks.json' && test -f '$T/repo/.kiro/agents/aixle-insights.json'"
run --tool 1,3,all --mode cli >/dev/null 2>&1
check "numbers and all combine, mode applies" test -f "$T/repo/.claude/otel.json"

new_env
check "no --tool and no terminal fails" sh -c "! (cd '$T/repo' && AIXLE_OTEL_TOKEN=$TOKEN AIXLE_PROJECT_ID=$PROJECT sh '$SCRIPT' </dev/null)"
check "unknown tool in a list fails before writing" sh -c "! (cd '$T/repo' && AIXLE_OTEL_TOKEN=$TOKEN AIXLE_PROJECT_ID=$PROJECT sh '$SCRIPT' --tool codex,vim </dev/null) && test ! -e '$HOME/.codex'"

# --- pasted token quirks --------------------------------------------------------
new_env
(cd "$T/repo" && AIXLE_OTEL_TOKEN="$(printf ' %s\r' "$TOKEN")" AIXLE_PROJECT_ID="$PROJECT" sh "$SCRIPT" --tool codex </dev/null) >/dev/null 2>&1
check "token with stray space/CR is accepted" test $? -eq 0
new_env
(cd "$T/repo" && AIXLE_OTEL_TOKEN=aixle_0123456789abcdef0123456789abcdef AIXLE_PROJECT_ID="$PROJECT" sh "$SCRIPT" --tool codex </dev/null) >/dev/null 2>&1
check "32-hex token is rejected (server issues 64)" test $? -ne 0
new_env
check "custom is no longer a tool" sh -c "! (cd '$T/repo' && AIXLE_OTEL_TOKEN=$TOKEN AIXLE_PROJECT_ID=$PROJECT sh '$SCRIPT' --tool custom </dev/null)"

# --- backups hold the old token: private and out of git -------------------------
new_env
mkdir -p "$T/repo/.gemini"
printf 'OTEL_EXPORTER_OTLP_HEADERS=Authorization=Bearer old\n' >"$T/repo/.gemini/.env"
chmod 644 "$T/repo/.gemini/.env"
run --tool gemini-cli >/dev/null 2>&1
bak="$(ls -a "$T/repo/.gemini" | grep '^\.env\.bak\.' | head -1)"
check "backup: created for the changed env file" test -n "$bak"
check "backup: is 0600 even when the original was 0644" test "$(stat -c %a "$T/repo/.gemini/$bak" 2>/dev/null || stat -f %Lp "$T/repo/.gemini/$bak")" = 600
check "backup: excluded from git" sh -c "cd '$T/repo' && git check-ignore -q '.gemini/$bak'"
check "backup: not listed as untracked" sh -c "cd '$T/repo' && ! git status --porcelain --untracked-files=all | grep -q 'env.bak'"
new_env
run --tool claude-code --mode cli >/dev/null 2>&1
printf '{"env":{"X":"1"}}\n' >"$T/repo/.claude/otel.json"
run --tool claude-code --mode cli >/dev/null 2>&1
check "backup: otel.json backup is ignored by git too" sh -c "cd '$T/repo' && ! git status --porcelain --untracked-files=all | grep -q 'otel.json.bak'"

# --- git remote header (US 35 / A19) -------------------------------------------
REMOTE="https://github.com/acme/widgets.git"
HDR="X-Aixle-Insights-Git-Remote"
helper_json() { # helper_json <dir>: run the installed Claude helper from <dir>
  (cd "$1" && sh "$HOME/.aixle/otel-headers.sh")
}
json_get() { # json_get <key> <json on stdin>
  python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1], "<absent>"))' "$1"
}

new_env
run --tool claude-code >/dev/null 2>&1
check "remote helper: no origin sends project id only" sh -c "[ \"\$(sh -c 'cd \"$T/repo\" && sh \"$HOME/.aixle/otel-headers.sh\"' | python3 -c 'import json,sys; d=json.load(sys.stdin); print(sorted(d))')\" = \"['X-Aixle-Insights-Project-Id']\" ]"
check "remote helper: not a git repo still works" sh -c "mkdir -p '$T/plain/.claude' && cp '$T/repo/.claude/aixle-project-id' '$T/plain/.claude/' && cd '$T/plain' && sh '$HOME/.aixle/otel-headers.sh' | python3 -c 'import json,sys; json.load(sys.stdin)'"
(cd "$T/repo" && git remote add origin "$REMOTE")
check "remote helper: sends the remote" test "$(helper_json "$T/repo" | json_get "$HDR")" = "$REMOTE"
check "remote helper: keeps the project id" test "$(helper_json "$T/repo" | json_get X-Aixle-Insights-Project-Id)" = "$PROJECT"
(cd "$T/repo" && git remote set-url origin "https://user:s3cr3t@github.com/acme/widgets.git")
check "remote helper: credentials stripped" test "$(helper_json "$T/repo" | json_get "$HDR")" = "https://github.com/acme/widgets.git"
check "remote helper: secret not in output" sh -c "! sh -c 'cd \"$T/repo\" && sh \"$HOME/.aixle/otel-headers.sh\"' | grep -q s3cr3t"
(cd "$T/repo" && git remote set-url origin "git@github.com:acme/w.git")
check "remote helper: scp-style sent as is" test "$(helper_json "$T/repo" | json_get "$HDR")" = "git@github.com:acme/w.git"
(cd "$T/repo" && git remote set-url origin 'https://example.com/a"b\c.git')
check "remote helper: quote and backslash stay valid JSON" test "$(helper_json "$T/repo" | json_get "$HDR")" = 'https://example.com/a"b\c.git'

# claude cli, gemini: comma-separated header lists
new_env
(cd "$T/repo" && git remote add origin "https://user:tok@github.com/acme/widgets.git")
run --tool claude-code --mode cli >/dev/null 2>&1
check "remote cli: header in otel.json" grep -q "$HDR=https://github.com/acme/widgets.git" "$T/repo/.claude/otel.json"
check "remote cli: credentials stripped" sh -c "! grep -q tok@ '$T/repo/.claude/otel.json'"
run --tool gemini-cli >/dev/null 2>&1
check "remote gemini: header in .env" grep -q "$HDR=https://github.com/acme/widgets.git" "$T/repo/.gemini/.env"
check "remote gemini: other headers kept" grep -q "X-Aixle-Insights-Project-Id=$PROJECT,\?" "$T/repo/.gemini/.env"
(cd "$T/repo" && git remote set-url origin 'https://example.com/a,b=c.git')
run --tool gemini-cli >/dev/null 2>&1
check "remote gemini: comma and equals percent-encoded" grep -q "$HDR=https://example.com/a%2Cb%3Dc.git" "$T/repo/.gemini/.env"
check "remote gemini: header list not broken" test "$(grep '^OTEL_EXPORTER_OTLP_HEADERS=' "$T/repo/.gemini/.env" | tr ',' '\n' | grep -c '=')" -eq 3
new_env
run --tool gemini-cli >/dev/null 2>&1
check "remote gemini: no origin, no remote header" sh -c "! grep -q '$HDR' '$T/repo/.gemini/.env'"
run --tool claude-code --mode cli >/dev/null 2>&1
check "remote cli: no origin, no remote header" sh -c "! grep -q '$HDR' '$T/repo/.claude/otel.json'"

# codex
new_env
(cd "$T/repo" && git remote add origin "$REMOTE")
run --tool codex >/dev/null 2>&1
check "remote codex: header in profile" grep -q "\"$HDR\" = \"$REMOTE\"" "$HOME/.codex/aixle.config.toml"
new_env
run --tool codex >/dev/null 2>&1
check "remote codex: no origin, no remote header" sh -c "! grep -q '$HDR' '$HOME/.codex/aixle.config.toml'"
(cd "$T/repo" && git remote add origin 'https://example.com/a"b.git')
run --tool codex >/dev/null 2>&1
check "remote codex: unescapable remote omitted" sh -c "! grep -q '$HDR' '$HOME/.codex/aixle.config.toml'"

# cursor hook: matches the repo copy and sends the header
new_env
run --tool cursor >/dev/null 2>&1
check "cursor: hook script matches the repo copy" cmp -s "$T/repo/.cursor/scripts/cursor-otel-hook.py" "$(dirname "$SCRIPT")/../../../.cursor/scripts/cursor-otel-hook.py"
(cd "$T/repo" && git remote add origin "https://user:tok@github.com/acme/widgets.git")
cat >"$T/harness.py" <<'PYH'
import importlib.util, json, sys, urllib.request
spec = importlib.util.spec_from_file_location("hook", sys.argv[1])
hook = importlib.util.module_from_spec(spec); spec.loader.exec_module(hook)
sent = []
urllib.request.urlopen = lambda req, timeout=None: sent.append(dict(req.header_items()))
hook.send_otlp([], "t", "http://c", project_id="p", git_remote=hook.strip_remote_credentials(hook.get_git_remote_for_path(sys.argv[2])))
hook.send_otlp([], "t", "http://c", project_id="p", git_remote=hook.strip_remote_credentials(hook.get_git_remote_for_path("/nonexistent")))
print(json.dumps([h.get("X-aixle-insights-git-remote") for h in sent]))
PYH
check "cursor hook: sends stripped remote, omits it without origin" sh -c "[ \"\$(python3 '$T/harness.py' '$T/repo/.cursor/scripts/cursor-otel-hook.py' '$T/repo')\" = '[\"https://github.com/acme/widgets.git\", null]' ]"

# --- personal token only (FLOW-222) -------------------------------------------
new_env
run --tool claude-code,codex,gemini-cli,cursor,kiro --host otel.example.com >/dev/null 2>&1
check "no user id: nothing written contains X-Aixle-Insights-User-Id" sh -c "! grep -rIil 'X-Aixle-Insights-User-Id' '$HOME' '$T/repo'"
check "no user id: nothing written contains AIXLE_INSIGHTS_USER_ID" sh -c "! grep -rIl 'AIXLE_INSIGHTS_USER_ID' '$HOME' '$T/repo'"

new_env
out="$(cd "$T/repo" && AIXLE_OTEL_TOKEN="$ORG_TOKEN" AIXLE_PROJECT_ID="$PROJECT" sh "$SCRIPT" --tool claude-code </dev/null 2>&1)"; rc=$?
check "org token: refused" test "$rc" -ne 0
check "org token: message points to the setup page" sh -c "printf '%s' \"\$1\" | grep -q 'Integrations'" _ "$out"
check "org token: nothing written" sh -c "test ! -e '$HOME/.claude' && test ! -e '$HOME/.aixle'"
check "org token: never printed" sh -c "! printf '%s' \"\$1\" | grep -q aixle_otel_0123" _ "$out"

new_env
out="$(cd "$T/repo" && AIXLE_ORG_TOKEN="$ORG_TOKEN" AIXLE_PROJECT_ID="$PROJECT" sh "$SCRIPT" --tool claude-code </dev/null 2>&1)"; rc=$?
check "only AIXLE_ORG_TOKEN set: refused with the hint" sh -c "test $rc -ne 0 && printf '%s' \"\$1\" | grep -q 'organization token'" _ "$out"
check "only AIXLE_ORG_TOKEN set: nothing written" test ! -e "$HOME/.claude"

check "--user-id is no longer an option" sh -c "! (cd '$T/repo' && AIXLE_OTEL_TOKEN=$TOKEN AIXLE_PROJECT_ID=$PROJECT sh '$SCRIPT' --tool claude-code --user-id x </dev/null)"

exit "$FAILED"
