#!/bin/sh
# Aixle Insights — OTel installer (macOS, Linux).
#
# Writes the OpenTelemetry config of an AI coding tool so it reports to Aixle Insights.
# The script makes no network requests: it asks for three values and edits local files.
#
#   curl -fsSL <host>/install.sh | sh
#   curl -fsSL <host>/install.sh | sh -s -- --tool claude-code,codex [--mode desktop|cli]
#   (Kiro: --tool kiro [--kiro-version v3|2|both], default asks, both when non-interactive)
#
# Without --tool the script shows a menu and you pick what to set up.
# Tools: claude-code, cursor, codex, gemini-cli, kiro, all.
#
# Values (flag or env var; anything missing is asked for on the terminal):
#   (env only)     AIXLE_NONINTERACTIVE=1  never prompt: fail on a missing value, default the Claude Code mode
#   --host         AIXLE_INGEST_HOST  OTLP collector, e.g. https://otel.insights.example.com:4318
#   --project-id   AIXLE_PROJECT_ID   project UUID
#   (no flag)      AIXLE_OTEL_TOKEN   your personal OTEL token; read hidden from the terminal,
#                                     never accepted as an argument so it stays out of shell history.
#                                     It identifies you, so no user id is needed.
#
# Existing config is backed up (<file>.bak.<timestamp>) and merged, never replaced.
# Re-running with the same values changes nothing.

set -eu
umask 077

DEFAULT_HOST="https://otel.insights.example.com:4318"
TOKEN_RE='^aixle_[0-9a-f]{64}$'
ORG_TOKEN_RE='^aixle_otel_[0-9a-f]{64}$'
ORG_TOKEN_HINT='That is an organization token. Create your personal token in Integrations → OpenTelemetry (OTLP) and run the installer again.'
UUID_RE='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
HOST_RE='^https?://[A-Za-z0-9._-]+(:[0-9]+)?$'

TOOLS=""
MODE=""
KIRO_VERSION=""
HOST="${AIXLE_INGEST_HOST:-}"
PROJECT_ID="${AIXLE_PROJECT_ID:-}"
TOKEN="${AIXLE_OTEL_TOKEN:-}"
STAMP="$(date +%Y%m%d%H%M%S)"
TMP_DIR=""
CHANGED=""

die() {
  printf 'aixle-install: %s\n' "$*" >&2
  exit 1
}

note() {
  printf '%s\n' "$*" >&2
}

cleanup() {
  if [ -n "$TMP_DIR" ]; then rm -rf "$TMP_DIR"; fi
  if [ -n "${TTY_RESTORE:-}" ]; then
    stty echo </dev/tty 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

usage() {
  note "Usage: sh -s -- [--tool claude-code,cursor,codex,gemini-cli,kiro|all] [--mode desktop|cli] [--kiro-version v3|2|both] [--host URL] [--project-id UUID]"
  note "Your personal OTEL token is asked for on the terminal (hidden) or read from AIXLE_OTEL_TOKEN."
}

while [ $# -gt 0 ]; do
  case "$1" in
    --tool) [ $# -ge 2 ] || die "--tool needs a value"; TOOLS="$2"; shift 2 ;;
    --mode) [ $# -ge 2 ] || die "--mode needs a value"; MODE="$2"; shift 2 ;;
    --kiro-version) [ $# -ge 2 ] || die "--kiro-version needs a value"; KIRO_VERSION="$2"; shift 2 ;;
    --host) [ $# -ge 2 ] || die "--host needs a value"; HOST="$2"; shift 2 ;;
    --project-id) [ $# -ge 2 ] || die "--project-id needs a value"; PROJECT_ID="$2"; shift 2 ;;
    --token|--token=*) die "the token is never taken from the command line (it would land in shell history). Run without it and paste it at the prompt, or set AIXLE_OTEL_TOKEN" ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

case "$MODE" in
  ""|desktop|cli) ;;
  *) die "--mode must be 'desktop' or 'cli'" ;;
esac

case "$KIRO_VERSION" in
  ""|v3|2|both) ;;
  *) die "--kiro-version must be 'v3', '2' or 'both'" ;;
esac

[ -n "${HOME:-}" ] || die "HOME is not set"
TMP_DIR="$(mktemp -d)"

have_tty() {
  [ -z "${AIXLE_NONINTERACTIVE:-}" ] && ( : </dev/tty ) 2>/dev/null
}

ask() { # ask <prompt> <default> -> prints answer
  if ! have_tty; then
    printf '%s' "$2"
    return
  fi
  if [ -n "$2" ]; then
    printf '%s [%s]: ' "$1" "$2" >&2
  else
    printf '%s: ' "$1" >&2
  fi
  answer=""
  IFS= read -r answer </dev/tty || true
  printf '%s' "${answer:-$2}"
}

ask_secret() { # ask_secret <prompt> -> prints answer without echo
  have_tty || return 0
  printf '%s: ' "$1" >&2
  TTY_RESTORE=1
  stty -echo </dev/tty 2>/dev/null || TTY_RESTORE=""
  answer=""
  IFS= read -r answer </dev/tty || true
  if [ -n "$TTY_RESTORE" ]; then
    stty echo </dev/tty 2>/dev/null || true
    TTY_RESTORE=""
  fi
  printf '\n' >&2
  printf '%s' "$answer"
}

SUPPORTED="claude-code, cursor, codex, gemini-cli, kiro"

# Menu on the terminal when --tool is not given: pick numbers (1,3) or "all".
if [ -z "$TOOLS" ]; then
  have_tty || die "missing --tool (supported: $SUPPORTED, all)"
  {
    printf 'What do you want to set up?\n'
    printf '  1) Claude Code\n  2) Cursor\n  3) Codex\n  4) Gemini CLI\n  5) Kiro\n'
    printf '  a) All of the above\n'
  } >&2
  picks="$(ask "Choose, comma-separated" "")"
  [ -n "$picks" ] || die "nothing selected"
  TOOLS="$picks"
fi

SELECTED=""
OLD_IFS="$IFS"
IFS=','
for item in $TOOLS; do
  IFS="$OLD_IFS"
  item="$(printf '%s' "$item" | tr -d ' ')"
  case "$item" in
    1|claude-code) names="claude-code" ;;
    2|cursor) names="cursor" ;;
    3|codex) names="codex" ;;
    4|gemini-cli) names="gemini-cli" ;;
    5|kiro) names="kiro" ;;
    a|all) names="claude-code cursor codex gemini-cli kiro" ;;
    "") continue ;;
    *) die "unknown tool '$item' (supported: $SUPPORTED, all)" ;;
  esac
  for name in $names; do
    case " $SELECTED " in
      *" $name "*) ;;
      *) SELECTED="$SELECTED $name" ;;
    esac
  done
  IFS=','
done
IFS="$OLD_IFS"
[ -n "$SELECTED" ] || die "nothing selected"

case " $SELECTED " in
  *" claude-code "*)
    if [ -z "$MODE" ]; then
      if have_tty; then
        printf 'Claude Code setup:\n  1) Claude Desktop & CLI 2.1.282+, all repositories with a project marker\n  2) Claude CLI, one repository (--settings file)\n' >&2
        pick="$(ask "Choose" "1")"
        case "$pick" in 2) MODE="cli" ;; *) MODE="desktop" ;; esac
      else
        MODE="desktop"
      fi
    fi
    ;;
esac

case " $SELECTED " in
  *" kiro "*)
    if [ -z "$KIRO_VERSION" ]; then
      if have_tty; then
        printf 'Kiro CLI version:\n  1) V3 (kiro-cli --v3)\n  2) 2.x (kiro-cli chat --agent)\n  3) Both\n' >&2
        pick="$(ask "Choose" "3")"
        case "$pick" in 1) KIRO_VERSION="v3" ;; 2) KIRO_VERSION="2" ;; *) KIRO_VERSION="both" ;; esac
      else
        KIRO_VERSION="both"
      fi
    fi
    ;;
esac

[ -n "$HOST" ] || HOST="$(ask "Ingest host (OTLP collector)" "$DEFAULT_HOST")"
# Pasted values often carry spaces or a carriage return.
HOST="$(printf '%s' "$HOST" | tr -d ' \r\t')"
[ -n "$HOST" ] || HOST="$DEFAULT_HOST"
[ -n "$PROJECT_ID" ] || PROJECT_ID="$(ask "Project ID" "")"
if [ -z "$TOKEN" ] && [ -n "${AIXLE_ORG_TOKEN:-}" ]; then
  die "$ORG_TOKEN_HINT"
fi
if [ -z "$TOKEN" ]; then
  TOKEN="$(ask_secret "Personal OTEL token (input is hidden)")"
fi
TOKEN="$(printf '%s' "$TOKEN" | tr -d ' \r\t')"
PROJECT_ID="$(printf '%s' "$PROJECT_ID" | tr -d ' \r\t')"

# Accept a bare host: add the scheme and the default OTLP/HTTP port.
case "$HOST" in
  http://*|https://*) ;;
  *) HOST="https://$HOST" ;;
esac
HOST="${HOST%/}"
if ! printf '%s' "$HOST" | grep -Eq ':[0-9]+$'; then
  HOST="$HOST:4318"
fi

printf '%s' "$HOST" | grep -Eq "$HOST_RE" || die "ingest host must look like https://otel.example.com:4318"
[ -n "$PROJECT_ID" ] || die "project id is required (--project-id or AIXLE_PROJECT_ID)"
printf '%s' "$PROJECT_ID" | grep -Eq "$UUID_RE" || die "project id must be a UUID"
[ -n "$TOKEN" ] || die "personal OTEL token is required: run in a terminal to paste it, or set AIXLE_OTEL_TOKEN"
printf '%s' "$TOKEN" | grep -Eq "$ORG_TOKEN_RE" && die "$ORG_TOKEN_HINT"
printf '%s' "$TOKEN" | grep -Eq "$TOKEN_RE" || die "personal OTEL token has an unexpected format (expected aixle_ followed by 64 hex characters)"

HTTP_ENDPOINT="$HOST"
case "$HOST" in
  *:4318) GRPC_ENDPOINT="${HOST%:4318}:4317" ;;
  *) GRPC_ENDPOINT="$HOST" ;;
esac

# ---------------------------------------------------------------------------
# File helpers
# ---------------------------------------------------------------------------

# install_file <new-content-file> <target> <mode>: back up and replace only when content differs.
install_file() {
  new="$1"; target="$2"; fmode="$3"
  if [ -f "$target" ] && cmp -s "$new" "$target"; then
    chmod "$fmode" "$target"
    note "unchanged  $target"
    return
  fi
  mkdir -p "$(dirname "$target")"
  if [ -f "$target" ]; then
    cp "$target" "$target.bak.$STAMP"
    chmod 600 "$target.bak.$STAMP"
    note "backup     $target.bak.$STAMP"
  fi
  cp "$new" "$target"
  chmod "$fmode" "$target"
  CHANGED=1
  note "wrote      $target"
}

# merge_json <target> <patch-file>: deep-merge the patch into target (created if missing);
# lists are unioned so an existing hook list keeps its other entries.
merge_json() {
  target="$1"; patch="$2"
  base="$TMP_DIR/base.json"
  out="$TMP_DIR/merged.json"
  if [ -f "$target" ]; then cp "$target" "$base"; else printf '{}\n' >"$base"; fi
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$base" "$patch" >"$out" <<'PY' || die "cannot merge into $target: it is not a valid JSON object (nothing was changed)"
import json, sys

def merge(dst, src):
    for key, value in src.items():
        if isinstance(value, dict) and isinstance(dst.get(key), dict):
            merge(dst[key], value)
        elif isinstance(value, list) and isinstance(dst.get(key), list):
            dst[key].extend(item for item in value if item not in dst[key])
        else:
            dst[key] = value

with open(sys.argv[1]) as handle:
    data = json.load(handle)
if not isinstance(data, dict):
    raise ValueError("not an object")
with open(sys.argv[2]) as handle:
    merge(data, json.load(handle))
sys.stdout.write(json.dumps(data, indent=2) + "\n")
PY
  elif command -v jq >/dev/null 2>&1; then
    jq -n 'def m($a; $b):
        if ($a | type) == "object" and ($b | type) == "object" then
          reduce ($b | keys_unsorted[]) as $k ($a; .[$k] = (if has($k) then m(.[$k]; $b[$k]) else $b[$k] end))
        elif ($a | type) == "array" and ($b | type) == "array" then $a + ($b - $a)
        else $b end;
      m(input; input)' "$base" "$patch" >"$out" || die "cannot merge into $target: it is not a valid JSON object (nothing was changed)"
  else
    die "python3 or jq is required to merge JSON config"
  fi
  install_file "$out" "$target" 600
}

# ---------------------------------------------------------------------------
# Claude Code (2.1.282 and newer)
# ---------------------------------------------------------------------------

HELPER_PATH="$HOME/.aixle/otel-headers.sh"

write_claude_helper() {
  cat >"$TMP_DIR/helper.sh" <<'EOF'
#!/bin/bash
# ~/.aixle/otel-headers.sh — Claude Code otelHeadersHelper (macOS, Linux).
# Telemetry is on only in repositories that carry .claude/aixle-project-id;
# everywhere else the helper exits 1 and Claude Code exports nothing.
dir="$PWD"; project_id=""
while :; do
  if [ -f "$dir/.claude/aixle-project-id" ]; then
    project_id=$(tr -d '[:space:]' < "$dir/.claude/aixle-project-id"); break
  fi
  [ "$dir" = "/" ] && break
  dir=$(dirname "$dir")
done

if ! printf '%s' "$project_id" | grep -Eqi '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; then
  echo "aixle-otel: no .claude/aixle-project-id here, telemetry is off" >&2
  exit 1
fi

# The session's own origin remote (credentials stripped, JSON-escaped) lets the server pick the
# repository; with no remote only the project id is sent.
remote=$(git -C "$PWD" remote get-url origin 2>/dev/null | head -n 1 | tr -d '[:cntrl:]' \
  | sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://)[^/@]*@#\1#; s/\\/\\\\/g; s/"/\\"/g') || remote=""
if [ -n "$remote" ]; then
  printf '{"X-Aixle-Insights-Project-Id":"%s","X-Aixle-Insights-Git-Remote":"%s"}\n' "$project_id" "$remote"
else
  printf '{"X-Aixle-Insights-Project-Id":"%s"}\n' "$project_id"
fi
EOF
  install_file "$TMP_DIR/helper.sh" "$HELPER_PATH" 755
}

repo_root() {
  git rev-parse --show-toplevel 2>/dev/null || true
}

# git_remote_clean: origin remote of the current directory with any embedded credentials removed;
# empty when there is no git repository, no origin, or no git.
git_remote_clean() {
  git remote get-url origin 2>/dev/null | head -n 1 | tr -d '[:cntrl:]' \
    | sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://)[^/@]*@#\1#' || true
}

# git_remote_env_value: the remote percent-encoded for a comma-separated k=v header list
# (OTEL_EXPORTER_OTLP_HEADERS), so a "," or "=" in it cannot break the other headers.
git_remote_env_value() {
  git_remote_clean | sed -e 's/%/%25/g' -e 's/,/%2C/g' -e 's/=/%3D/g' -e 's/"/%22/g' \
    -e 's/\\/%5C/g' -e 's/ /%20/g' || true
}

# git_remote_toml_value: the remote for a TOML basic string; empty when it needs escaping.
git_remote_toml_value() {
  remote=$(git_remote_clean)
  case "$remote" in
    *\"* | *\\*) remote="" ;;
  esac
  printf '%s' "$remote"
}

install_claude_desktop() {
  write_claude_helper
  cat >"$TMP_DIR/patch.json" <<EOF
{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "http/json",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "$HTTP_ENDPOINT",
    "OTEL_EXPORTER_OTLP_HEADERS": "Authorization=Bearer $TOKEN",
    "OTEL_LOG_USER_PROMPTS": "1",
    "OTEL_LOG_ASSISTANT_RESPONSES": "1"
  },
  "otelHeadersHelper": "$HELPER_PATH"
}
EOF
  merge_json "$HOME/.claude/settings.json" "$TMP_DIR/patch.json"

  root="$(repo_root)"
  if [ -n "$root" ]; then
    printf '%s\n' "$PROJECT_ID" >"$TMP_DIR/marker"
    install_file "$TMP_DIR/marker" "$root/.claude/aixle-project-id" 644
    note "           commit .claude/aixle-project-id so the repository reports to its project"
  else
    note "skipped    .claude/aixle-project-id (not inside a git repository)."
    note "           Create it at the repository root with the project id on one line:"
    note "           $PROJECT_ID"
  fi
  note ""
  note "Restart Claude Code (in Claude Desktop open a new session) for the change to apply."
}

install_claude_cli() {
  root="$(repo_root)"
  [ -n "$root" ] || root="$PWD"
  remote_header=""
  remote_value="$(git_remote_env_value)"
  [ -z "$remote_value" ] || remote_header=",X-Aixle-Insights-Git-Remote=$remote_value"
  cat >"$TMP_DIR/patch.json" <<EOF
{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "grpc",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "$GRPC_ENDPOINT",
    "OTEL_EXPORTER_OTLP_HEADERS": "Authorization=Bearer $TOKEN,X-Aixle-Insights-Project-Id=$PROJECT_ID$remote_header",
    "OTEL_LOG_USER_PROMPTS": "1",
    "OTEL_LOG_ASSISTANT_RESPONSES": "1"
  }
}
EOF
  merge_json "$root/.claude/otel.json" "$TMP_DIR/patch.json"

  git_exclude "$root" ".claude/otel.json"
  note ""
  note "Start a tracked session from the repository root with:"
  note "  claude --settings .claude/otel.json"
}

# ---------------------------------------------------------------------------
# Shared helpers for project-scoped files
# ---------------------------------------------------------------------------

project_root() {
  root="$(repo_root)"
  [ -n "$root" ] || root="$PWD"
  printf '%s' "$root"
}

# git_exclude <root> <pattern>: keep a token-carrying file, and its backups, out of commits
# without touching the tracked .gitignore.
git_exclude() {
  if [ -d "$1/.git" ]; then
    exclude="$1/.git/info/exclude"
    mkdir -p "$1/.git/info"
    for pattern in "$2" "$2.bak.*"; do
      if ! grep -qxF "$pattern" "$exclude" 2>/dev/null; then
        printf '%s\n' "$pattern" >>"$exclude"
        note "excluded   $pattern via .git/info/exclude (it holds your token; never commit it)"
      fi
    done
  else
    note "warning    add $2 and $2.bak.* to .gitignore: they hold your token"
  fi
}

# merge_env_file <target> <KEY=VALUE>...: set our keys, keep every other line.
merge_env_file() {
  target="$1"; shift
  out="$TMP_DIR/env.out"
  : >"$out"
  if [ -f "$target" ]; then
    cp "$target" "$TMP_DIR/env.in"
    for entry in "$@"; do
      key="${entry%%=*}"
      grep -v "^$key=" "$TMP_DIR/env.in" >"$TMP_DIR/env.next" || true
      mv "$TMP_DIR/env.next" "$TMP_DIR/env.in"
    done
    cat "$TMP_DIR/env.in" >>"$out"
  fi
  for entry in "$@"; do
    printf '%s\n' "$entry" >>"$out"
  done
  install_file "$out" "$target" 600
}

# ---------------------------------------------------------------------------
# Cursor: project-scoped hooks that forward events to the collector
# ---------------------------------------------------------------------------

install_cursor() {
  command -v python3 >/dev/null 2>&1 || note "warning    python3 is not installed: the Cursor hook needs it at run time"
  root="$(project_root)"

  cat >"$TMP_DIR/cursor-otel-hook.py" <<'AIXLE_HOOK_PY'
#!/usr/bin/env python3
import sys
import json
import os
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

PROJECT_LOOKUP_CACHE_PATH = os.path.join(
    os.path.expanduser("~"), ".cache", "aixle-insights-cursor-otel-hook", "project-lookup.json"
)
PROJECT_LOOKUP_CACHE_TTL_SECONDS = 6 * 60 * 60


def str_attr(key, value):
    return None if value in (None, "") else {"key": key, "value": {"stringValue": str(value)}}


def int_attr(key, value):
    return None if not isinstance(value, int) else {"key": key, "value": {"intValue": value}}


def redact_home(p):
    home = os.path.expanduser("~")
    return p.replace(home, "~") if isinstance(p, str) else p


def raw_workspace_from(event):
    roots = event.get("workspace_roots")
    if isinstance(roots, list) and roots and isinstance(roots[0], str) and roots[0].strip():
        return roots[0]
    return None


def model_effort_from(event):
    for p in (event.get("model_params") or []):
        if isinstance(p, dict) and p.get("id") == "effort":
            return p.get("value")
    return None


def is_safe_spawn_path_arg(value):
    if not value:
        return False
    if value.startswith("-"):
        return False
    if "\0" in value:
        return False
    return True


def safe_git_repo_path(value):
    if not isinstance(value, str):
        return None
    trimmed = value.strip()
    if not is_safe_spawn_path_arg(trimmed):
        return None
    if not os.path.isabs(trimmed):
        return None
    normalized = os.path.normpath(trimmed)
    try:
        real = os.path.realpath(normalized)
    except OSError:
        return None
    if not os.path.isdir(real):
        return None
    return real


def get_git_remote_for_path(path):
    safe_path = safe_git_repo_path(path)
    if safe_path is None:
        return None
    try:
        result = subprocess.run(
            ["git", "-C", safe_path, "remote", "get-url", "origin"],
            capture_output=True, text=True, timeout=5,
        )
    except Exception:
        return None
    if result.returncode != 0:
        return None
    remote = result.stdout.strip()
    return remote or None


def load_project_cache():
    try:
        with open(PROJECT_LOOKUP_CACHE_PATH, "r") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_project_cache(cache):
    try:
        cache_dir = os.path.dirname(PROJECT_LOOKUP_CACHE_PATH)
        os.makedirs(cache_dir, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(dir=cache_dir)
        with os.fdopen(fd, "w") as f:
            json.dump(cache, f)
        os.replace(tmp_path, PROJECT_LOOKUP_CACHE_PATH)
    except Exception:
        pass


def lookup_project_id_remote(git_remote, token, api_url):
    url = f"{api_url}/api/v1/projects/lookup?git_remote={urllib.parse.quote(git_remote, safe='')}"
    headers = {"Authorization": f"Bearer {token}"}
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=4) as resp:
            body = json.loads(resp.read().decode())
            return body.get("data", {}).get("project_id")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise


def resolve_project_id(workspace_path, token, api_url):
    if not workspace_path:
        return None
    git_remote = get_git_remote_for_path(workspace_path)
    if not git_remote:
        return None

    cache = load_project_cache()
    entry = cache.get(git_remote)
    now = time.time()
    if isinstance(entry, dict) and (now - entry.get("cached_at", 0)) < PROJECT_LOOKUP_CACHE_TTL_SECONDS:
        return entry.get("project_id")

    try:
        project_id = lookup_project_id_remote(git_remote, token, api_url)
    except Exception:
        return entry.get("project_id") if isinstance(entry, dict) else None

    cache[git_remote] = {"project_id": project_id, "cached_at": now}
    save_project_cache(cache)
    return project_id


def build_stop_attributes(event):
    model = event.get("model")
    if not model or model == "unknown":
        return None
    input_tokens = event.get("input_tokens")
    output_tokens = event.get("output_tokens")
    if not isinstance(input_tokens, int) or not isinstance(output_tokens, int):
        return None

    model_id = event.get("model_id") or model
    return [a for a in [
        str_attr("event.name", "cursor_stop"),
        str_attr("gen_ai.provider.name", "cursor"),
        str_attr("gen_ai.request.model", model_id),
        str_attr("cursor.model_effort", model_effort_from(event)),
        int_attr("input_tokens", input_tokens),
        int_attr("output_tokens", output_tokens),
        int_attr("cursor.cache_read_tokens", event.get("cache_read_tokens")),
        int_attr("cursor.cache_write_tokens", event.get("cache_write_tokens")),
        str_attr("cursor.conversation_id", event.get("conversation_id")),
        str_attr("cursor.generation_id", event.get("generation_id")),
        str_attr("cursor.hook_event_name", event.get("hook_event_name")),
        str_attr("cursor.status", event.get("status")),
        int_attr("cursor.loop_count", event.get("loop_count")),
        str_attr("cursor.cursor_version", event.get("cursor_version")),
        str_attr("cursor.workspace", redact_home(raw_workspace_from(event))),
    ] if a is not None]


def build_before_submit_prompt_attributes(event):
    prompt = event.get("prompt")
    if not isinstance(prompt, str) or not prompt.strip():
        return None
    if not event.get("conversation_id"):
        return None

    return [a for a in [
        str_attr("event.name", "cursor_before_submit_prompt"),
        str_attr("gen_ai.provider.name", "cursor"),
        str_attr("prompt", prompt),
        str_attr("cursor.conversation_id", event.get("conversation_id")),
        str_attr("cursor.generation_id", event.get("generation_id")),
        str_attr("cursor.hook_event_name", event.get("hook_event_name")),
        str_attr("cursor.cursor_version", event.get("cursor_version")),
        str_attr("cursor.workspace", redact_home(raw_workspace_from(event))),
    ] if a is not None]


def build_after_agent_response_attributes(event):
    text = event.get("text")
    if not isinstance(text, str) or not text.strip():
        return None
    if not event.get("conversation_id"):
        return None

    return [a for a in [
        str_attr("event.name", "cursor_after_agent_response"),
        str_attr("gen_ai.provider.name", "cursor"),
        str_attr("response", text),
        str_attr("cursor.conversation_id", event.get("conversation_id")),
        str_attr("cursor.generation_id", event.get("generation_id")),
        str_attr("cursor.hook_event_name", event.get("hook_event_name")),
        str_attr("cursor.cursor_version", event.get("cursor_version")),
        str_attr("cursor.workspace", redact_home(raw_workspace_from(event))),
    ] if a is not None]


def strip_remote_credentials(remote):
    if not remote:
        return None
    import re
    stripped = re.sub(r"^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@", r"\1", remote).strip()
    return stripped or None


BUILDERS = {
    "stop": build_stop_attributes,
    "beforeSubmitPrompt": build_before_submit_prompt_attributes,
    "afterAgentResponse": build_after_agent_response_attributes,
}


def send_otlp(attributes, token, collector_url, project_id=None, git_remote=None):
    body = {
        "resourceLogs": [{
            "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "cursor"}}]},
            "scopeLogs": [{"logRecords": [{
                "timeUnixNano": str(int(time.time() * 1_000_000_000)),
                "attributes": attributes,
            }]}],
        }],
    }
    headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}
    if project_id:
        headers["X-Aixle-Insights-Project-Id"] = project_id
    if git_remote:
        headers["X-Aixle-Insights-Git-Remote"] = git_remote
    req = urllib.request.Request(
        f"{collector_url}/v1/logs",
        data=json.dumps(body).encode(),
        headers=headers,
        method="POST",
    )
    try:
        urllib.request.urlopen(req, timeout=4)
    except Exception as e:
        print(f"[db90] otel send failed: {e}", file=sys.stderr)


def main():
    raw = sys.stdin.read()
    if not raw.strip():
        print("{}")
        return

    try:
        event = json.loads(raw)
    except Exception:
        print("{}")
        return

    builder = BUILDERS.get(event.get("hook_event_name"))
    attributes = builder(event) if builder else None
    if not attributes:
        print("{}")
        return

    token = os.environ.get("AIXLE_INSIGHTS_OTLP_TOKEN", "")
    if not token:
        print("[db90] AIXLE_INSIGHTS_OTLP_TOKEN is not set — skipping ingest", file=sys.stderr)
        print("{}")
        return

    collector_url = os.environ.get("AIXLE_INSIGHTS_OTEL_COLLECTOR_URL", "http://localhost:4318").rstrip("/")
    api_url = os.environ.get("AIXLE_INSIGHTS_API_URL", "http://localhost:3000").rstrip("/")

    workspace = raw_workspace_from(event)
    git_remote = strip_remote_credentials(get_git_remote_for_path(workspace)) if workspace else None

    project_id = os.environ.get("AIXLE_INSIGHTS_PROJECT_ID", "").strip() or None
    if not project_id:
        try:
            project_id = resolve_project_id(workspace, token, api_url)
        except Exception:
            pass

    send_otlp(attributes, token, collector_url, project_id=project_id, git_remote=git_remote)

    print("{}")


if __name__ == "__main__":
    main()
AIXLE_HOOK_PY
  install_file "$TMP_DIR/cursor-otel-hook.py" "$root/.cursor/scripts/cursor-otel-hook.py" 755

  cat >"$TMP_DIR/run-otel-hook.sh" <<'AIXLE_RUN_SH'
#!/usr/bin/env bash
set -a
source "$(dirname "$0")/../.env.hooks"
set +a
exec "$(dirname "$0")/cursor-otel-hook.py"
AIXLE_RUN_SH
  install_file "$TMP_DIR/run-otel-hook.sh" "$root/.cursor/scripts/run-otel-hook.sh" 755

  merge_env_file "$root/.cursor/.env.hooks" \
    "AIXLE_INSIGHTS_OTLP_TOKEN=$TOKEN" \
    "AIXLE_INSIGHTS_PROJECT_ID=$PROJECT_ID" \
    "AIXLE_INSIGHTS_OTEL_COLLECTOR_URL=$HTTP_ENDPOINT"
  git_exclude "$root" ".cursor/.env.hooks"

  cat >"$TMP_DIR/patch.json" <<'EOF'
{
  "version": 1,
  "hooks": {
    "stop": [{ "command": ".cursor/scripts/run-otel-hook.sh", "timeout": 10 }],
    "beforeSubmitPrompt": [{ "command": ".cursor/scripts/run-otel-hook.sh", "timeout": 10 }],
    "afterAgentResponse": [{ "command": ".cursor/scripts/run-otel-hook.sh", "timeout": 10 }]
  }
}
EOF
  merge_json "$root/.cursor/hooks.json" "$TMP_DIR/patch.json"
  chmod 644 "$root/.cursor/hooks.json"
  note ""
  note "Restart Cursor so it picks up .cursor/hooks.json."
}

# ---------------------------------------------------------------------------
# Codex: a named profile, so the usual Codex setup stays untouched
# ---------------------------------------------------------------------------

install_codex() {
  remote_header=""
  remote_value="$(git_remote_toml_value)"
  [ -z "$remote_value" ] || remote_header=", \"X-Aixle-Insights-Git-Remote\" = \"$remote_value\""
  cat >"$TMP_DIR/codex.toml" <<EOF
[otel]
environment = "production"
log_user_prompt = true
exporter = { otlp-http = { endpoint = "$HTTP_ENDPOINT/v1/logs", protocol = "json", headers = { Authorization = "Bearer $TOKEN", "X-Aixle-Insights-Project-Id" = "$PROJECT_ID"$remote_header } } }
EOF
  install_file "$TMP_DIR/codex.toml" "$HOME/.codex/aixle.config.toml" 600
  note ""
  note "Start Codex with the profile whenever you want a session tracked:"
  note "  codex -p aixle"
}

# ---------------------------------------------------------------------------
# Gemini CLI: telemetry block in the project's .gemini/settings.json + headers in its .gemini/.env
# ---------------------------------------------------------------------------

install_gemini_cli() {
  root="$(project_root)"
  cat >"$TMP_DIR/patch.json" <<EOF
{
  "telemetry": {
    "enabled": true,
    "target": "local",
    "otlpEndpoint": "$HTTP_ENDPOINT",
    "otlpProtocol": "http",
    "useCollector": true,
    "logPrompts": false
  }
}
EOF
  merge_json "$root/.gemini/settings.json" "$TMP_DIR/patch.json"
  chmod 644 "$root/.gemini/settings.json"

  remote_header=""
  remote_value="$(git_remote_env_value)"
  [ -z "$remote_value" ] || remote_header=",X-Aixle-Insights-Git-Remote=$remote_value"
  merge_env_file "$root/.gemini/.env" \
    "OTEL_EXPORTER_OTLP_HEADERS=Authorization=Bearer $TOKEN,X-Aixle-Insights-Project-Id=$PROJECT_ID$remote_header"
  git_exclude "$root" ".gemini/.env"
  note ""
  note "Gemini CLI loads .gemini/.env only for a trusted folder: accept the trust prompt,"
  note "and unset OTEL_EXPORTER_OTLP_HEADERS in your shell if you exported it before."
}

# ---------------------------------------------------------------------------
# Kiro CLI: project-scoped hook script + hooks (V3 workspace file, 2.x agent profile)
# ---------------------------------------------------------------------------

install_kiro() {
  command -v python3 >/dev/null 2>&1 || note "warning    python3 is not installed: the Kiro hook needs it at run time"
  root="$(project_root)"

  cat >"$TMP_DIR/kiro-otel-hook.py" <<'AIXLE_KIRO_HOOK_PY'
#!/usr/bin/env python3
import sys
import json
import os
import re
import glob
import hashlib
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

PROJECT_LOOKUP_CACHE_PATH = os.path.join(
    os.path.expanduser("~"), ".cache", "aixle-insights-kiro-otel-hook", "project-lookup.json"
)
PROJECT_LOOKUP_CACHE_TTL_SECONDS = 6 * 60 * 60


def str_attr(key, value):
    return None if value in (None, "") else {"key": key, "value": {"stringValue": str(value)}}


def int_attr(key, value):
    return None if not isinstance(value, int) else {"key": key, "value": {"intValue": value}}


def double_attr(key, value):
    return None if isinstance(value, bool) or not isinstance(value, (int, float)) else {"key": key, "value": {"doubleValue": float(value)}}


def redact_home(p):
    home = os.path.expanduser("~")
    return p.replace(home, "~") if isinstance(p, str) else p


def is_safe_spawn_path_arg(value):
    if not value:
        return False
    if value.startswith("-"):
        return False
    if "\0" in value:
        return False
    return True


def safe_git_repo_path(value):
    if not isinstance(value, str):
        return None
    trimmed = value.strip()
    if not is_safe_spawn_path_arg(trimmed):
        return None
    if not os.path.isabs(trimmed):
        return None
    normalized = os.path.normpath(trimmed)
    try:
        real = os.path.realpath(normalized)
    except OSError:
        return None
    if not os.path.isdir(real):
        return None
    return real


def get_git_remote_for_path(path):
    safe_path = safe_git_repo_path(path)
    if safe_path is None:
        return None
    try:
        result = subprocess.run(
            ["git", "-C", safe_path, "remote", "get-url", "origin"],
            capture_output=True, text=True, timeout=5,
        )
    except Exception:
        return None
    if result.returncode != 0:
        return None
    remote = result.stdout.strip()
    return strip_git_credentials(remote) if remote else None


def strip_git_credentials(remote):
    # Drop an embedded "user:pass@" / "user@" so a token in the origin URL never
    # reaches a header. The server canonicalizes host/scheme (AIX-860).
    return re.sub(r"^([a-zA-Z][a-zA-Z0-9+.\-]*://)[^/@]*@", r"\1", remote)


def load_project_cache():
    try:
        with open(PROJECT_LOOKUP_CACHE_PATH, "r") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_project_cache(cache):
    try:
        cache_dir = os.path.dirname(PROJECT_LOOKUP_CACHE_PATH)
        os.makedirs(cache_dir, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(dir=cache_dir)
        with os.fdopen(fd, "w") as f:
            json.dump(cache, f)
        os.replace(tmp_path, PROJECT_LOOKUP_CACHE_PATH)
    except Exception:
        pass


def lookup_project_id_remote(git_remote, token, api_url):
    url = f"{api_url}/api/v1/projects/lookup?git_remote={urllib.parse.quote(git_remote, safe='')}"
    headers = {"Authorization": f"Bearer {token}"}
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=4) as resp:
            body = json.loads(resp.read().decode())
            return body.get("data", {}).get("project_id")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise


def resolve_project_id(workspace_path, token, api_url):
    if not workspace_path:
        return None
    git_remote = get_git_remote_for_path(workspace_path)
    if not git_remote:
        return None

    cache = load_project_cache()
    entry = cache.get(git_remote)
    now = time.time()
    if isinstance(entry, dict) and (now - entry.get("cached_at", 0)) < PROJECT_LOOKUP_CACHE_TTL_SECONDS:
        return entry.get("project_id")

    try:
        project_id = lookup_project_id_remote(git_remote, token, api_url)
    except Exception:
        return entry.get("project_id") if isinstance(entry, dict) else None

    cache[git_remote] = {"project_id": project_id, "cached_at": now}
    save_project_cache(cache)
    return project_id


KIRO_SESSIONS_SUBPATH = os.path.join("sessions", "cli")
TURN_STATE_PATH = os.path.join(
    os.path.expanduser("~"), ".cache", "aixle-insights-kiro-otel-hook", "turn-state.json"
)
# Kiro writes the session file only after the stop hook returns, so the stop event is finished by a
# detached process that polls for it instead of blocking Kiro.
SESSION_WAIT_ATTEMPTS = 50
SESSION_WAIT_SECONDS = 0.3
INLINE_WAIT_ATTEMPTS = 2
UUID_RE = re.compile(r"^[0-9a-fA-F-]{8,64}$")


def kiro_home():
    return os.environ.get("KIRO_HOME") or os.path.join(os.path.expanduser("~"), ".kiro")


def load_json(path):
    try:
        with open(path, "r") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_json(path, data):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(dir=os.path.dirname(path))
        with os.fdopen(fd, "w") as f:
            json.dump(data, f)
        os.replace(tmp_path, path)
    except Exception:
        pass


def read_session_turns(session_id):
    # Kiro does not document this file; the layout was observed on CLI 2.34.0.
    if not isinstance(session_id, str) or not UUID_RE.match(session_id):
        return None
    path = os.path.join(kiro_home(), KIRO_SESSIONS_SUBPATH, f"{session_id}.json")
    state = (load_json(path).get("session_state") or {}).get("conversation_metadata") or {}
    turns = state.get("user_turn_metadatas")
    return turns if isinstance(turns, list) else None


TURN_CLAIM_DIR = os.path.join(os.path.expanduser("~"), ".cache", "aixle-insights-kiro-otel-hook", "turns")
TURN_CLAIM_KEEP_SECONDS = 7 * 24 * 60 * 60


def claim_turn(session_id, turn_id):
    """True for the first process to report this V3 turn. An atomic file create, because V3 can run
    the agent's hooks and the workspace hooks at once and both would otherwise send the turn."""
    try:
        os.makedirs(TURN_CLAIM_DIR, exist_ok=True)
        now = time.time()
        for name in os.listdir(TURN_CLAIM_DIR):
            path = os.path.join(TURN_CLAIM_DIR, name)
            if now - os.path.getmtime(path) > TURN_CLAIM_KEEP_SECONDS:
                os.remove(path)
        key = hashlib.sha1(f"{session_id}\0{turn_id}".encode()).hexdigest()
        os.close(os.open(os.path.join(TURN_CLAIM_DIR, key), os.O_CREAT | os.O_EXCL | os.O_WRONLY))
        return True
    except FileExistsError:
        return False
    except Exception:
        return True


def normalize_v2_turn(turn):
    return {
        "model": turn.get("model"),
        "credits": credits_from(turn),
        "duration_ms": duration_ms_from(turn),
        "request_count": turn.get("total_request_count"),
        "end_reason": turn.get("end_reason"),
    }


def v3_session_dir(session_id):
    # V3 keeps <kiro home>/sessions/<workspace hash>/<session id>/{session.json,messages.jsonl}.
    if not isinstance(session_id, str) or not UUID_RE.match(session_id.replace("sess_", "", 1)):
        return None
    matches = glob.glob(os.path.join(glob.escape(kiro_home()), "sessions", "*", glob.escape(session_id)))
    return matches[0] if matches else None


def read_v3_messages(session_dir):
    messages = []
    try:
        with open(os.path.join(session_dir, "messages.jsonl"), "r") as f:
            for line in f:
                try:
                    payload = (json.loads(line) or {}).get("payload")
                except Exception:
                    continue
                if isinstance(payload, dict):
                    messages.append(payload)
    except Exception:
        pass
    return messages


def v3_turns(session_id):
    """Finished V3 turns keyed by executionId, in file order. A turn is finished once its
    usage_summary (credits, duration) has been written."""
    session_dir = v3_session_dir(session_id)
    if session_dir is None:
        return []
    model = load_json(os.path.join(session_dir, "session.json")).get("modelId")
    texts, usages = {}, {}
    for payload in read_v3_messages(session_dir):
        execution_id = payload.get("executionId")
        if not execution_id:
            continue
        if payload.get("type") == "assistant" and payload.get("operationType") == "Say" \
                and isinstance(payload.get("content"), str):
            texts.setdefault(execution_id, []).append(payload["content"])
        elif payload.get("type") == "usage_summary":
            usages[execution_id] = payload
    turns = []
    for execution_id, usage in usages.items():
        summaries = [u for u in (usage.get("promptTurnSummaries") or []) if isinstance(u, dict)]
        credits = [u["usage"] for u in summaries if isinstance(u.get("usage"), (int, float))]
        request_ids = usage.get("requestIds")
        turns.append({
            "id": execution_id,
            "model": model,
            "credits": sum(credits) if credits else None,
            "duration_ms": usage.get("elapsedTime") if isinstance(usage.get("elapsedTime"), int) else None,
            "request_count": len(request_ids) if isinstance(request_ids, list) else None,
            "end_reason": usage.get("status"),
            "response": "\n".join(texts.get(execution_id, [])) or None,
        })
    return turns


def latest_turn(session_id):
    """Returns the newest finished turn not reported yet once Kiro has written it, else None.

    V2 turns are counted (user_turn_metadatas only grows); V3 turns are claimed by executionId.
    """
    state = load_json(TURN_STATE_PATH)
    v3 = session_id.startswith("sess_")
    for attempt in range(SESSION_WAIT_ATTEMPTS):
        if v3:
            turns = v3_turns(session_id)
            if turns and claim_turn(session_id, turns[-1]["id"]):
                return turns[-1]
        else:
            reported = state.get(session_id, 0) if isinstance(state.get(session_id, 0), int) else 0
            turns = read_session_turns(session_id)
            if turns and len(turns) > reported and isinstance(turns[-1], dict):
                state[session_id] = len(turns)
                save_json(TURN_STATE_PATH, state)
                return normalize_v2_turn(turns[-1])
        if attempt < SESSION_WAIT_ATTEMPTS - 1:
            time.sleep(SESSION_WAIT_SECONDS)
    return None


def credits_from(turn):
    usage = turn.get("metering_usage")
    if not isinstance(usage, list):
        return None
    values = [u.get("value") for u in usage
              if isinstance(u, dict) and u.get("unit") == "credit" and isinstance(u.get("value"), (int, float))]
    return sum(values) if values else None


def duration_ms_from(turn):
    d = turn.get("turn_duration")
    if not isinstance(d, dict) or not isinstance(d.get("secs"), int):
        return None
    return d["secs"] * 1000 + int((d.get("nanos") or 0) / 1_000_000)


def common_attributes(event, event_name):
    return [
        str_attr("event.name", event_name),
        str_attr("gen_ai.provider.name", "kiro"),
        str_attr("kiro.session_id", event.get("session_id")),
        str_attr("kiro.engine", "v3" if str(event.get("session_id") or "").startswith("sess_") else "v2"),
        str_attr("kiro.hook_event_name", event.get("hook_event_name")),
        str_attr("kiro.cwd", redact_home(event.get("cwd"))),
    ]


PROMPT_CLAIM_DIR = os.path.join(os.path.expanduser("~"), ".cache", "aixle-insights-kiro-otel-hook", "prompts")
PROMPT_CLAIM_SECONDS = 5


def claim_prompt(event):
    """True for the first hook to see this prompt. V3 runs both an agent's hooks and the workspace's
    .kiro/hooks, so the same prompt can reach us twice within moments."""
    try:
        key = hashlib.sha1(f"{event.get('session_id')}\0{event.get('prompt')}".encode()).hexdigest()
        os.makedirs(PROMPT_CLAIM_DIR, exist_ok=True)
        now = time.time()
        for name in os.listdir(PROMPT_CLAIM_DIR):
            path = os.path.join(PROMPT_CLAIM_DIR, name)
            if now - os.path.getmtime(path) > 60:
                os.remove(path)
        path = os.path.join(PROMPT_CLAIM_DIR, key)
        try:
            os.close(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY))
            return True
        except FileExistsError:
            if now - os.path.getmtime(path) > PROMPT_CLAIM_SECONDS:
                os.utime(path, None)
                return True
            return False
    except Exception:
        return True


def build_user_prompt_attributes(event):
    prompt = event.get("prompt")
    if not isinstance(prompt, str) or not prompt.strip() or not event.get("session_id"):
        return None
    return [a for a in common_attributes(event, "kiro_user_prompt") + [str_attr("prompt", prompt)] if a is not None]


def build_stop_attributes(event):
    session_id = event.get("session_id")
    if not session_id:
        return None
    turn = latest_turn(session_id)
    if turn is None:
        return None
    # Kiro reports no token counts (all zero), so none are sent; cost is in credits.
    attributes = [a for a in common_attributes(event, "kiro_stop") + [
        str_attr("gen_ai.request.model", turn.get("model")),
        double_attr("kiro.credits", turn.get("credits")),
        int_attr("kiro.turn_duration_ms", turn.get("duration_ms")),
        int_attr("kiro.request_count", turn.get("request_count")),
        str_attr("kiro.end_reason", turn.get("end_reason")),
    ] if a is not None]
    return attributes, turn


def build_assistant_response_attributes(event, turn=None):
    # V2 puts the reply in the stop payload; V3 only has it in the session file.
    response = event.get("assistant_response") or (turn or {}).get("response")
    if not isinstance(response, str) or not response.strip() or not event.get("session_id"):
        return None
    return [a for a in common_attributes(event, "kiro_assistant_response") + [str_attr("response", response)]
            if a is not None]


def hook_kind(event):
    # CLI 2.x names hooks in camelCase (userPromptSubmit), V3 in PascalCase (UserPromptSubmit).
    name = str(event.get("hook_event_name") or "").lower()
    return name if name in ("userpromptsubmit", "stop") else None


def build_events(event):
    """One hook can yield several events: the stop hook sends the turn's usage and the reply."""
    kind = hook_kind(event)
    if kind == "userpromptsubmit":
        return [build_user_prompt_attributes(event) if claim_prompt(event) else None]
    if kind == "stop":
        built = build_stop_attributes(event)
        if built is None:
            return []
        attributes, turn = built
        return [attributes, build_assistant_response_attributes(event, turn)]
    return []


def send_otlp(attributes, token, collector_url, project_id=None, git_remote=None):
    body = {
        "resourceLogs": [{
            "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "kiro"}}]},
            "scopeLogs": [{"logRecords": [{
                "timeUnixNano": str(int(time.time() * 1_000_000_000)),
                "attributes": attributes,
            }]}],
        }],
    }
    headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}
    if project_id:
        headers["X-Aixle-Insights-Project-Id"] = project_id
    # The git remote lets the server attribute an event to the right repository
    # when a project spans several; /projects/lookup stays only as a fallback.
    if git_remote:
        headers["X-Aixle-Insights-Git-Remote"] = git_remote
    req = urllib.request.Request(
        f"{collector_url}/v1/logs",
        data=json.dumps(body).encode(),
        headers=headers,
        method="POST",
    )
    try:
        urllib.request.urlopen(req, timeout=4)
    except Exception as e:
        print(f"[db90] otel send failed: {e}", file=sys.stderr)


def detach():
    """Double-fork into a daemon. Returns True in the original process (which should return at once),
    False in the detached one, None when forking is unavailable.

    The extra fork matters: Kiro tears down a hook's child processes when it exits, and a plain
    detached child can still be a direct child of the hook at that moment and get killed.
    """
    try:
        pid = os.fork()
    except (AttributeError, OSError):
        return None
    if pid > 0:
        os.waitpid(pid, 0)
        return True
    try:
        os.setsid()
        if os.fork() > 0:
            os._exit(0)
        devnull = os.open(os.devnull, os.O_RDWR)
        for fd in (0, 1, 2):
            os.dup2(devnull, fd)
    except OSError:
        os._exit(0)
    return False


def main():
    raw = sys.stdin.read()
    if not raw.strip():
        return

    try:
        event = json.loads(raw)
    except Exception:
        return

    global SESSION_WAIT_ATTEMPTS
    if hook_kind(event) == "stop":
        detached = detach()
        if detached:
            return
        if detached is None:
            SESSION_WAIT_ATTEMPTS = INLINE_WAIT_ATTEMPTS

    events_attributes = [a for a in build_events(event) if a]
    if not events_attributes:
        return

    token = os.environ.get("AIXLE_INSIGHTS_OTLP_TOKEN", "")
    if not token:
        print("[db90] AIXLE_INSIGHTS_OTLP_TOKEN is not set — skipping ingest", file=sys.stderr)
        return

    collector_url = os.environ.get("AIXLE_INSIGHTS_OTEL_COLLECTOR_URL", "http://localhost:4318").rstrip("/")
    api_url = os.environ.get("AIXLE_INSIGHTS_API_URL", "http://localhost:3000").rstrip("/")

    project_id = os.environ.get("AIXLE_INSIGHTS_PROJECT_ID", "").strip() or None
    if not project_id:
        try:
            project_id = resolve_project_id(event.get("cwd"), token, api_url)
        except Exception:
            pass

    # Send the git remote with every event so the server attributes it to the
    # right repository (a project may have several) — AIX-859/860.
    git_remote = None
    try:
        git_remote = get_git_remote_for_path(event.get("cwd"))
    except Exception:
        pass

    for attributes in events_attributes:
        send_otlp(attributes, token, collector_url, project_id=project_id, git_remote=git_remote)


if __name__ == "__main__":
    main()
AIXLE_KIRO_HOOK_PY
  install_file "$TMP_DIR/kiro-otel-hook.py" "$root/.kiro/scripts/kiro-otel-hook.py" 755

  cat >"$TMP_DIR/run-otel-hook.sh" <<'AIXLE_KIRO_RUN_SH'
#!/usr/bin/env bash
set -a
source "$(dirname "$0")/../.env.hooks"
set +a
exec "$(dirname "$0")/kiro-otel-hook.py"
AIXLE_KIRO_RUN_SH
  install_file "$TMP_DIR/run-otel-hook.sh" "$root/.kiro/scripts/run-otel-hook.sh" 755

  merge_env_file "$root/.kiro/.env.hooks" \
    "AIXLE_INSIGHTS_OTLP_TOKEN=$TOKEN" \
    "AIXLE_INSIGHTS_PROJECT_ID=$PROJECT_ID" \
    "AIXLE_INSIGHTS_OTEL_COLLECTOR_URL=$HTTP_ENDPOINT"
  git_exclude "$root" ".kiro/.env.hooks"

  if [ "$KIRO_VERSION" != "v3" ]; then
  cat >"$TMP_DIR/patch.json" <<'EOF'
{
  "name": "aixle-insights",
  "description": "Kiro agent that reports usage to Aixle Insights",
  "tools": ["*"],
  "hooks": {
    "userPromptSubmit": [{ "command": ".kiro/scripts/run-otel-hook.sh" }],
    "stop": [{ "command": ".kiro/scripts/run-otel-hook.sh" }]
  }
}
EOF
  merge_json "$root/.kiro/agents/aixle-insights.json" "$TMP_DIR/patch.json"
  chmod 644 "$root/.kiro/agents/aixle-insights.json"
  fi

  # Kiro V3 loads standalone workspace hooks (CLI 2.x ignores this file and uses the agent above).
  if [ "$KIRO_VERSION" != "2" ]; then
  cat >"$TMP_DIR/patch.json" <<'EOF'
{
  "version": "v1",
  "hooks": [
    { "name": "aixle-insights-prompt", "trigger": "UserPromptSubmit", "action": { "type": "command", "command": ".kiro/scripts/run-otel-hook.sh" }, "timeout": 10, "enabled": true },
    { "name": "aixle-insights-stop", "trigger": "Stop", "action": { "type": "command", "command": ".kiro/scripts/run-otel-hook.sh" }, "timeout": 10, "enabled": true }
  ]
}
EOF
  merge_json "$root/.kiro/hooks/aixle-insights.json" "$TMP_DIR/patch.json"
  chmod 644 "$root/.kiro/hooks/aixle-insights.json"
  fi
  note ""
  if [ "$KIRO_VERSION" != "2" ]; then
    note "Kiro V3: start it from the repository root and accept the workspace trust prompt:"
    note "  kiro-cli --v3"
  fi
  if [ "$KIRO_VERSION" != "v3" ]; then
    note "Kiro CLI 2.x: the hooks belong to the aixle-insights agent:"
    note "  kiro-cli chat --agent aixle-insights"
  fi
}

for tool in $SELECTED; do
  note ""
  note "== $tool"
  case "$tool" in
    claude-code)
      if [ "$MODE" = "cli" ]; then install_claude_cli; else install_claude_desktop; fi
      ;;
    cursor) install_cursor ;;
    codex) install_codex ;;
    gemini-cli) install_gemini_cli ;;
    kiro) install_kiro ;;
  esac
done

note ""
if [ -n "$CHANGED" ]; then
  note "Done:$SELECTED configured for $HOST. Your personal token is stored in the files above only."
else
  note "Done:$SELECTED was already configured, nothing changed."
fi
note "If the token is still in your clipboard, copy something else to clear it."
