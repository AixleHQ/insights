import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
} from "@/components/ui/dialog";
import { useState } from "react";
import { AlertCircle } from "lucide-react";
import { Alert, AlertDescription } from "@/components/ui/alert";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { CopyableSnippet, CopyButton } from "@/components/integrations/CopyableSnippet";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  useCreateToolAccount,
  useMyToolAccounts,
  useProjects,
  useRegenerateIngestToken,
} from "@/hooks/useApi";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { resolveAixleIngestHost, resolveOtelCollectorUrl } from "@/lib/ingest-host";
import { buildAixleInstallCommand } from "@/lib/aixle-cli";

interface OtelSetupInstructionsDialogProps {
  orgId?: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  /**
   * Locks the dialog to a single project: every snippet is pre-filled with this id and the
   * org project picker is suppressed. Used by the project-level entry point. When omitted,
   * the project id comes from the org picker (connector-card / wizard flows).
   */
  projectId?: string;
  /** Organization viewers cannot send telemetry: no token action, snippets hidden. */
  isViewer?: boolean;
}

const TOKEN_PLACEHOLDER = "<YOUR_PERSONAL_OTEL_TOKEN>";
const PROJECT_ID_PLACEHOLDER = "<YOUR_PROJECT_ID>";

interface SnippetValues {
  token: string;
  projectId: string;
}

const GIT_REMOTE_PLACEHOLDER = "<YOUR_GIT_REMOTE>";

const claudeCodeHeadersValue = ({ token, projectId }: SnippetValues) =>
  `Authorization=Bearer ${token},X-Aixle-Insights-Project-Id=${projectId},X-Aixle-Insights-Git-Remote=${GIT_REMOTE_PLACEHOLDER}`;

const claudeCodeSharedSettingsSnippet = ({ projectId }: SnippetValues) => `{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "grpc",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "${resolveOtelCollectorUrl("grpc")}",
    "OTEL_RESOURCE_ATTRIBUTES": "project_id=${projectId}",
    "OTEL_LOG_USER_PROMPTS": "1",
    "OTEL_LOG_ASSISTANT_RESPONSES": "1"
  }
}`;

const claudeCodeLocalSettingsSnippet = (values: SnippetValues) => `{
  "env": {
    "OTEL_EXPORTER_OTLP_HEADERS": "${claudeCodeHeadersValue(values)}"
  }
}`;

const claudeCodeEnvSnippet = (values: SnippetValues) => `CLAUDE_CODE_ENABLE_TELEMETRY=1
OTEL_LOGS_EXPORTER=otlp
OTEL_EXPORTER_OTLP_PROTOCOL=grpc
OTEL_EXPORTER_OTLP_ENDPOINT=${resolveOtelCollectorUrl("grpc")}
OTEL_EXPORTER_OTLP_HEADERS=${claudeCodeHeadersValue(values)}
OTEL_RESOURCE_ATTRIBUTES=project_id=${values.projectId}
OTEL_LOG_USER_PROMPTS=1
OTEL_LOG_ASSISTANT_RESPONSES=1`;

const CLAUDE_CODE_CLI_SETTINGS_PATH = ".claude/otel.json";
const CLAUDE_CODE_CLI_SETTINGS_PATH_WINDOWS = ".claude\\otel.json";
const CLAUDE_CODE_CLI_RUN_SNIPPET = `claude --settings ${CLAUDE_CODE_CLI_SETTINGS_PATH}`;
const CLAUDE_CODE_CLI_RUN_SNIPPET_WINDOWS = `claude --settings ${CLAUDE_CODE_CLI_SETTINGS_PATH_WINDOWS}`;

const claudeCodeCliSettingsSnippet = (values: SnippetValues) => `{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "grpc",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "${resolveOtelCollectorUrl("grpc")}",
    "OTEL_EXPORTER_OTLP_HEADERS": "${claudeCodeHeadersValue(values)}",
    "OTEL_LOG_USER_PROMPTS": "1",
    "OTEL_LOG_ASSISTANT_RESPONSES": "1"
  }
}`;

const CLAUDE_CODE_HELPER_COMMAND_UNIX ="/Users/<you>/.aixle/otel-headers.sh";
const CLAUDE_CODE_HELPER_COMMAND_WINDOWS =
  "powershell -NoProfile -ExecutionPolicy Bypass -File C:/Users/<you>/.aixle/otel-headers.ps1";

const claudeCodeUserSettingsSnippet = (
  { token }: SnippetValues,
  helperCommand: string,
) => `{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "http/json",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "${resolveOtelCollectorUrl("http")}",
    "OTEL_EXPORTER_OTLP_HEADERS": "Authorization=Bearer ${token}",
    "OTEL_LOG_USER_PROMPTS": "1",
    "OTEL_LOG_ASSISTANT_RESPONSES": "1"
  },
  "otelHeadersHelper": "${helperCommand}"
}`;

const CLAUDE_CODE_HELPER_CHMOD_SNIPPET = "chmod +x ~/.aixle/otel-headers.sh";

const CLAUDE_CODE_HELPER_SH_SNIPPET = String.raw`#!/bin/bash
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
fi`;

const CLAUDE_CODE_HELPER_CAT_COMMAND = `mkdir -p ~/.aixle && cat > ~/.aixle/otel-headers.sh <<'EOF'
${CLAUDE_CODE_HELPER_SH_SNIPPET}
EOF`;

const CLAUDE_CODE_HELPER_PS1_SNIPPET = String.raw`# ~/.aixle/otel-headers.ps1 — Claude Code otelHeadersHelper (Windows PowerShell 5.1+).
# Telemetry is on only in repositories that carry .claude/aixle-project-id;
# everywhere else the helper exits 1 and Claude Code exports nothing.
$ErrorActionPreference = 'Stop'
$uuid = '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

$dir = (Get-Location).Path
$projectId = ''
while ($dir) {
  $marker = [System.IO.Path]::Combine($dir, '.claude', 'aixle-project-id')
  if (Test-Path -LiteralPath $marker -PathType Leaf) {
    $projectId = (Get-Content -LiteralPath $marker -Raw).Trim()
    break
  }
  $parent = Split-Path -Path $dir -Parent
  if (-not $parent -or $parent -eq $dir) { break }
  $dir = $parent
}

if ($projectId -notmatch $uuid) {
  [Console]::Error.WriteLine('aixle-otel: no .claude/aixle-project-id here, telemetry is off')
  exit 1
}

# The session's own origin remote (credentials stripped, JSON-escaped); omitted when there is none.
$remote = ''
try {
  $remote = (@(& git -C (Get-Location).Path remote get-url origin 2>$null) | Select-Object -First 1)
  if ($LASTEXITCODE -ne 0 -or -not $remote) { $remote = '' }
} catch { $remote = '' }
$remote = ([string]$remote) -replace '^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@', '$1'
$remote = $remote -replace '[\x00-\x1f]', ''
$remote = $remote.Replace('\', '\\').Replace('"', '\"')
if ($remote) {
  [Console]::Out.WriteLine('{"X-Aixle-Insights-Project-Id":"' + $projectId + '","X-Aixle-Insights-Git-Remote":"' + $remote + '"}')
} else {
  [Console]::Out.WriteLine('{"X-Aixle-Insights-Project-Id":"' + $projectId + '"}')
}`;

const customCurlSnippet = ({ token, projectId }: SnippetValues) => String.raw`curl -sS -X POST "${resolveOtelCollectorUrl("http")}/v1/logs" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${token}" \
  -H "X-Aixle-Insights-Project-Id: ${projectId}" \
  -d '{
    "resourceLogs": [{
      "resource": {
        "attributes": [
          { "key": "service.name", "value": { "stringValue": "my-tool" } }
        ]
      },
      "scopeLogs": [{
        "logRecords": [{
          "body": { "stringValue": "model call" },
          "attributes": [
            { "key": "event.name", "value": { "stringValue": "model_call" } },
            { "key": "session.id", "value": { "stringValue": "session-123" } },
            { "key": "gen_ai.request.model", "value": { "stringValue": "gpt-4o" } },
            { "key": "gen_ai.usage.input_tokens", "value": { "intValue": 1200 } },
            { "key": "gen_ai.usage.output_tokens", "value": { "intValue": 340 } }
          ]
        }]
      }]
    }]
  }'`;

const CODEX_PROFILE_NAME = "aixle";

const codexConfigSnippet = ({ token, projectId }: SnippetValues) => `[otel]
environment = "production"
log_user_prompt = true
exporter = { otlp-http = { endpoint = "${resolveOtelCollectorUrl("http")}/v1/logs", protocol = "json", headers = { Authorization = "Bearer ${token}", "X-Aixle-Insights-Project-Id" = "${projectId}", "X-Aixle-Insights-Git-Remote" = "${GIT_REMOTE_PLACEHOLDER}" } } }`;

const CODEX_RUN_SNIPPET = `codex -p ${CODEX_PROFILE_NAME}`;

const GEMINI_CLI_SETTINGS_SNIPPET = `{
  "telemetry": {
    "enabled": true,
    "target": "local",
    "otlpEndpoint": "${resolveOtelCollectorUrl("http")}",
    "otlpProtocol": "http",
    "useCollector": true,
    "logPrompts": false
  }
}`;

const geminiCliEnvSnippet = ({ token, projectId }: SnippetValues) =>
  `OTEL_EXPORTER_OTLP_HEADERS=Authorization=Bearer ${token},X-Aixle-Insights-Project-Id=${projectId},X-Aixle-Insights-Git-Remote=${GIT_REMOTE_PLACEHOLDER}`;

const geminiCliExportSnippet = (values: SnippetValues) => `export ${geminiCliEnvSnippet(values)}`;

const kiroEnvHooksSnippet = ({ token, projectId }: SnippetValues) => `AIXLE_INSIGHTS_OTLP_TOKEN=${token}
AIXLE_INSIGHTS_PROJECT_ID=${projectId === PROJECT_ID_PLACEHOLDER ? "" : projectId}
AIXLE_INSIGHTS_OTEL_COLLECTOR_URL=${resolveOtelCollectorUrl("http")}
AIXLE_INSIGHTS_API_URL=${resolveAixleIngestHost()}`;

const KIRO_CHMOD_SNIPPET =
  "chmod +x .kiro/scripts/run-otel-hook.sh .kiro/scripts/kiro-otel-hook.py";

const KIRO_AGENT_JSON_SNIPPET = `{
  "name": "aixle-insights",
  "description": "Kiro agent that reports usage to Aixle Insights",
  "tools": ["*"],
  "hooks": {
    "userPromptSubmit": [{ "command": ".kiro/scripts/run-otel-hook.sh" }],
    "stop": [{ "command": ".kiro/scripts/run-otel-hook.sh" }]
  }
}`;

const KIRO_HOOKS_V3_JSON_SNIPPET = `{
  "version": "v1",
  "hooks": [
    { "name": "aixle-insights-prompt", "trigger": "UserPromptSubmit", "action": { "type": "command", "command": ".kiro/scripts/run-otel-hook.sh" }, "timeout": 10, "enabled": true },
    { "name": "aixle-insights-stop", "trigger": "Stop", "action": { "type": "command", "command": ".kiro/scripts/run-otel-hook.sh" }, "timeout": 10, "enabled": true }
  ]
}`;

const KIRO_RUN_V3_SNIPPET = "kiro-cli --v3";

const KIRO_RUN_SNIPPET = "kiro-cli chat --agent aixle-insights";

const KIRO_RUN_HOOK_SH_SNIPPET = `#!/usr/bin/env bash
set -a
source "$(dirname "$0")/../.env.hooks"
set +a
exec "$(dirname "$0")/kiro-otel-hook.py"
`;

const KIRO_HOOK_PY_SNIPPET = `#!/usr/bin/env python3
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
    if "\\0" in value:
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
    return re.sub(r"^([a-zA-Z][a-zA-Z0-9+.\\-]*://)[^/@]*@", r"\\1", remote)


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
        key = hashlib.sha1(f"{session_id}\\0{turn_id}".encode()).hexdigest()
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
        if payload.get("type") == "assistant" and payload.get("operationType") == "Say" \\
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
            "response": "\\n".join(texts.get(execution_id, [])) or None,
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
        key = hashlib.sha1(f"{event.get('session_id')}\\0{event.get('prompt')}".encode()).hexdigest()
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
`;

const cursorEnvHooksSnippet = ({ token, projectId }: SnippetValues) => `AIXLE_INSIGHTS_OTLP_TOKEN=${token}
AIXLE_INSIGHTS_PROJECT_ID=${projectId === PROJECT_ID_PLACEHOLDER ? "" : projectId}
AIXLE_INSIGHTS_OTEL_COLLECTOR_URL=${resolveOtelCollectorUrl("http")}
AIXLE_INSIGHTS_API_URL=${resolveAixleIngestHost()}`;

const CURSOR_CHMOD_SNIPPET =
  "chmod +x .cursor/scripts/run-otel-hook.sh .cursor/scripts/cursor-otel-hook.py";

const CURSOR_HOOKS_JSON_SNIPPET = `{
  "version": 1,
  "hooks": {
    "stop": [{ "command": ".cursor/scripts/run-otel-hook.sh", "timeout": 10 }],
    "beforeSubmitPrompt": [{ "command": ".cursor/scripts/run-otel-hook.sh", "timeout": 10 }],
    "afterAgentResponse": [{ "command": ".cursor/scripts/run-otel-hook.sh", "timeout": 10 }]
  }
}`;

const CURSOR_RUN_HOOK_SH_SNIPPET = `#!/usr/bin/env bash
set -a
source "$(dirname "$0")/../.env.hooks"
set +a
exec "$(dirname "$0")/cursor-otel-hook.py"
`;

const CURSOR_HOOK_PY_SNIPPET = `#!/usr/bin/env python3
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
    if "\\0" in value:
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


BUILDERS = {
    "stop": build_stop_attributes,
    "beforeSubmitPrompt": build_before_submit_prompt_attributes,
    "afterAgentResponse": build_after_agent_response_attributes,
}


def strip_remote_credentials(remote):
    if not remote:
        return None
    import re
    stripped = re.sub(r"^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@", r"\\1", remote).strip()
    return stripped or None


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
`;

function ProjectIdPicker({
  orgId,
  projectId,
  onProjectIdChange,
}: {
  orgId: string;
  projectId: string;
  onProjectIdChange: (projectId: string) => void;
}) {
  const { data: projects } = useProjects(orgId);

  return (
    <div className="space-y-1">
      <p className="text-xs text-muted-foreground">Project</p>
      <Select value={projectId} onValueChange={onProjectIdChange}>
        <SelectTrigger aria-label="Project" className="w-full">
          <SelectValue placeholder="Select a project" />
        </SelectTrigger>
        <SelectContent>
          {projects?.map((p) => (
            <SelectItem key={p.id} value={p.id}>
              {p.name}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      {projectId && <CopyableSnippet label="Project ID" value={projectId} />}
    </div>
  );
}

const buildInstallCommand = buildAixleInstallCommand;

function InstallCommand({ projectId }: { projectId?: string }) {
  const command = buildInstallCommand({ projectId });

  return (
    <div className="space-y-2 rounded-md border p-3">
      <p className="text-xs font-medium">Install with one command</p>
      <p className="text-xs text-muted-foreground">
        macOS and Linux. Run it in a terminal inside your repository, choose what to set up from the
        menu and paste your personal token when asked (copy it above when you create it). The token is not
        part of the command, so it stays out of your shell history. Clear your clipboard
        afterwards.
      </p>
      <pre
        className="text-xs bg-muted rounded p-3 overflow-x-auto whitespace-pre-wrap break-all"
        aria-label="Install command"
      >
        {command}
      </pre>
      <CopyButton
        label="install command"
        value={command}
        idleText="Copy install command"
        className="w-full"
      />
      {!projectId && (
        <p className="text-xs text-muted-foreground">
          No project selected: the installer will ask for the project id.
        </p>
      )}
    </div>
  );
}

function TokenNotice({ hasToken }: { hasToken: boolean }) {
  return (
    <div className="space-y-1.5 text-xs text-muted-foreground">
      {hasToken ? (
        <p>
          The token above is yours alone — events sent with it are always attributed to you.
          Anyone else copying these snippets needs to create their own token.
        </p>
      ) : (
        <p>
          Replace <code className="bg-muted px-1 rounded">{TOKEN_PLACEHOLDER}</code> with your
          personal OTEL token. Create it above; it is shown only once.
        </p>
      )}
    </div>
  );
}

function defaultClaudeCodeOs(): "windows" | "unix" {
  return typeof navigator !== "undefined" && /windows/i.test(navigator.userAgent)
    ? "windows"
    : "unix";
}

function ClaudeCodeInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-5">
      <p className="text-xs text-muted-foreground">
        Claude Code exports OTLP telemetry natively. Starting with version{" "}
        <span className="font-medium">2.1.282</span> it ignores telemetry variables in a
        project&apos;s <code className="bg-muted px-1 rounded">.claude/settings.json</code> and{" "}
        <code className="bg-muted px-1 rounded">.claude/settings.local.json</code>, in both the CLI
        and Claude Desktop (Code tab), so the setup depends on your version.
      </p>

      <Tabs defaultValue="current">
        <TabsList variant="line">
          <TabsTrigger value="current">2.1.282 and newer</TabsTrigger>
          <TabsTrigger value="legacy">older than 2.1.282</TabsTrigger>
        </TabsList>
        <TabsContent value="current" className="pt-2">
          <Tabs defaultValue="desktop">
            <TabsList>
              <TabsTrigger value="desktop">Claude Desktop</TabsTrigger>
              <TabsTrigger value="cli">Claude CLI</TabsTrigger>
            </TabsList>
            <TabsContent value="desktop" className="space-y-3 pt-2">
              <p className="text-xs text-muted-foreground">
                Check the version of the bundled Claude Code, not the app version: it must be{" "}
                <span className="font-medium">2.1.282</span> or newer for this setup.
              </p>
              <ClaudeCodeCurrentInstructions values={values} />
            </TabsContent>
            <TabsContent value="cli" className="pt-2">
              <ClaudeCodeCliInstructions values={values} />
            </TabsContent>
          </Tabs>
        </TabsContent>
        <TabsContent value="legacy" className="pt-2">
          <ClaudeCodeLegacyInstructions values={values} />
        </TabsContent>
      </Tabs>

      <TokenNotice hasToken={values.token !== TOKEN_PLACEHOLDER} />
    </div>
  );
}

function ClaudeCodeMarkerStep({ step, projectId }: { step: number; projectId: string }) {
  return (
    <div className="space-y-1.5">
      <p className="text-xs font-medium">
        {step}. <code className="bg-muted px-1 rounded">.claude/aixle-project-id</code> in the
        repository — commit this
      </p>
      <p className="text-xs text-muted-foreground">One line: the id of the project to report to.</p>
      <CopyableSnippet label=".claude/aixle-project-id contents" value={projectId} />
    </div>
  );
}

function ClaudeCodeCurrentInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Telemetry is switched on once on your machine, and a small helper script decides per
        repository whether anything is sent: a repository that carries a{" "}
        <code className="bg-muted px-1 rounded">.claude/aixle-project-id</code> file reports to its
        project, every other repository (personal projects included) sends nothing. Your address
        and token stay on your machine, and only the project id lives in the repository.
        No Node.js is required.
      </p>

      <Tabs defaultValue={defaultClaudeCodeOs()}>
        <TabsList>
          <TabsTrigger value="windows">Windows</TabsTrigger>
          <TabsTrigger value="unix">macOS / Linux</TabsTrigger>
        </TabsList>

        <TabsContent value="unix" className="space-y-3 pt-1">
          <div className="space-y-1.5">
            <p className="text-xs font-medium">
              1. Create the helper script — once per machine, outside any repository
            </p>
            <p className="text-xs text-muted-foreground">
              Save it as <code className="bg-muted px-1 rounded">~/.aixle/otel-headers.sh</code>,
              or paste one command into a terminal to create it:
            </p>
            <CopyButton
              label="cat command"
              value={CLAUDE_CODE_HELPER_CAT_COMMAND}
              idleText="Copy cat command"
              className="shrink-0"
            />
            <CopyableSnippet
              label="otel-headers.sh contents"
              value={CLAUDE_CODE_HELPER_SH_SNIPPET}
              scrollable
            />
          </div>
          <div className="space-y-1.5">
            <p className="text-xs font-medium">2. Make the script executable</p>
            <CopyableSnippet
              label="chmod command"
              value={CLAUDE_CODE_HELPER_CHMOD_SNIPPET}
            />
          </div>
          <div className="space-y-1.5">
            <p className="text-xs font-medium">
              3. <code className="bg-muted px-1 rounded">~/.claude/settings.json</code> — once per
              developer, never commit this
            </p>
            <p className="text-xs text-muted-foreground">
              Use the absolute path of the script.
            </p>
            <CopyableSnippet
              label="~/.claude/settings.json contents (macOS / Linux)"
              value={claudeCodeUserSettingsSnippet(values, CLAUDE_CODE_HELPER_COMMAND_UNIX)}
            />
          </div>
          <ClaudeCodeMarkerStep step={4} projectId={values.projectId} />
        </TabsContent>

        <TabsContent value="windows" className="space-y-3 pt-1">
          <div className="space-y-1.5">
            <p className="text-xs font-medium">
              1. Create the helper script — once per machine, outside any repository
            </p>
            <p className="text-xs text-muted-foreground">
              Save it as{" "}
              <code className="bg-muted px-1 rounded">%USERPROFILE%\.aixle\otel-headers.ps1</code>.
            </p>
            <CopyableSnippet
              label="otel-headers.ps1 contents"
              value={CLAUDE_CODE_HELPER_PS1_SNIPPET}
              scrollable
            />
          </div>
          <div className="space-y-1.5">
            <p className="text-xs font-medium">
              2. <code className="bg-muted px-1 rounded">%USERPROFILE%\.claude\settings.json</code>{" "}
              — once per developer, never commit this
            </p>
            <p className="text-xs text-muted-foreground">
              Forward slashes keep the JSON free of escapes.
            </p>
            <CopyableSnippet
              label="~/.claude/settings.json contents (Windows)"
              value={claudeCodeUserSettingsSnippet(values, CLAUDE_CODE_HELPER_COMMAND_WINDOWS)}
            />
          </div>
          <ClaudeCodeMarkerStep step={3} projectId={values.projectId} />
        </TabsContent>
      </Tabs>

      <ul className="space-y-1.5 text-xs text-muted-foreground list-disc pl-4">
        <li>
          The protocol must be <code className="bg-muted px-1 rounded">http/json</code>.{" "}
          <code className="bg-muted px-1 rounded">otelHeadersHelper</code> runs only for the HTTP
          protocols and is skipped with <code className="bg-muted px-1 rounded">grpc</code>, which
          is why the endpoint uses the collector&apos;s HTTP port.
        </li>
        <li>
          When the helper exits with an error Claude Code exports nothing for that session, so
          repositories without the file send no data at all. In them it shows{" "}
          <code className="bg-muted px-1 rounded">otelHeadersHelper failed</code> once per session;
          this is expected.
        </li>
        <li>
          Define <code className="bg-muted px-1 rounded">otelHeadersHelper</code> only in{" "}
          <code className="bg-muted px-1 rounded">~/.claude/settings.json</code>. A helper in a
          project&apos;s settings replaces it and bypasses the check. Do not put{" "}
          <code className="bg-muted px-1 rounded">X-Aixle-Insights-Project-Id</code> into{" "}
          <code className="bg-muted px-1 rounded">OTEL_EXPORTER_OTLP_HEADERS</code> either: the
          server prefers the header over everything else, so a global one would pin every project
          to one.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">OTEL_RESOURCE_ATTRIBUTES</code> with{" "}
          <code className="bg-muted px-1 rounded">project_id</code> is not needed any more: Claude
          Desktop does not apply it. Keep your token out of repository files as well.
        </li>
        <li>
          The helper walks up from the folder Claude Code was started in, so it also works from
          subfolders. It cannot tell your work and personal Claude accounts apart: a personal
          account opened in an enrolled repository still reports.
        </li>
        <li>
          The very first export of a session can leave before the helper returns the header; only
          the startup event <code className="bg-muted px-1 rounded">managed_settings_resolved</code>{" "}
          is affected, prompts and responses carry the project.
        </li>
        <li>
          Claude Desktop reads <code className="bg-muted px-1 rounded">~/.claude/settings.json</code>{" "}
          but not your shell profile. Do not set <code className="bg-muted px-1 rounded">OTEL_*</code>{" "}
          in the app&apos;s local environment editor (gear icon next to Local): those values reach
          the process environment and take precedence over the settings file.
        </li>
        <li>
          Restart Claude Code after the change; in Claude Desktop open a new session, because
          telemetry settings are read when the session starts. Run{" "}
          <code className="bg-muted px-1 rounded">/status</code> or{" "}
          <code className="bg-muted px-1 rounded">claude doctor</code> to see any variables Claude
          Code ignored.
        </li>
      </ul>
    </div>
  );
}

function ClaudeCodeCliInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Check that <code className="bg-muted px-1 rounded">claude --version</code> reports{" "}
        <span className="font-medium">2.1.282</span> or newer. The CLI loads telemetry settings
        from a file you pass explicitly, so nothing else needs installing and plain{" "}
        <code className="bg-muted px-1 rounded">claude</code> sessions send nothing.
      </p>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">
          1. Save this as{" "}
          <code className="bg-muted px-1 rounded">{CLAUDE_CODE_CLI_SETTINGS_PATH}</code> in the
          repository — add it to <code className="bg-muted px-1 rounded">.gitignore</code>, never
          commit it
        </p>
        <p className="text-xs text-muted-foreground">
          It carries your token. Claude Code does not load this file by itself, so the name is up
          to you; it only takes effect through the flag below. One file per repository keeps each
          project&apos;s id with it.
        </p>
        <CopyableSnippet
          label=".claude/otel.json contents"
          value={claudeCodeCliSettingsSnippet(values)}
          scrollable
        />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">2. Start Claude Code with that file</p>
        <p className="text-xs text-muted-foreground">
          Every time you want a session tracked — telemetry is only on when the flag is present.
        </p>
        <Tabs defaultValue={defaultClaudeCodeOs()}>
          <TabsList>
            <TabsTrigger value="windows">Windows</TabsTrigger>
            <TabsTrigger value="unix">macOS / Linux</TabsTrigger>
          </TabsList>
          <TabsContent value="unix" className="pt-1">
            <CopyableSnippet
              label="Claude CLI settings flag (macOS / Linux)"
              value={CLAUDE_CODE_CLI_RUN_SNIPPET}
            />
          </TabsContent>
          <TabsContent value="windows" className="pt-1">
            <CopyableSnippet
              label="Claude CLI settings flag (Windows)"
              value={CLAUDE_CODE_CLI_RUN_SNIPPET_WINDOWS}
            />
          </TabsContent>
        </Tabs>
      </div>

      <ul className="space-y-1.5 text-xs text-muted-foreground list-disc pl-4">
        <li>
          Replace <code className="bg-muted px-1 rounded">{PROJECT_ID_PLACEHOLDER}</code> in the
          headers with the id of this repository&apos;s project; events are attributed to it.
          Start Claude Code from the repository root, since the flag path is relative.
        </li>
        <li>
          Do not put these variables in <code className="bg-muted px-1 rounded">.claude/settings.json</code>{" "}
          or <code className="bg-muted px-1 rounded">.claude/settings.local.json</code>: from
          2.1.282 Claude Code ignores telemetry variables there.
        </li>
        <li>
          Restart Claude Code after changing the file. Run{" "}
          <code className="bg-muted px-1 rounded">/status</code> or{" "}
          <code className="bg-muted px-1 rounded">claude doctor</code> to see any variables it
          ignored.
        </li>
      </ul>
    </div>
  );
}

function ClaudeCodeLegacyInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        These versions apply telemetry from project settings. The configuration splits across two
        files in the project you want tracked: everything except the credential is shared with the
        team, and only the credential stays on your machine. Claude Code merges the two{" "}
        <code className="bg-muted px-1 rounded">env</code> blocks key by key, so both take effect.
      </p>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">
          1. <code className="bg-muted px-1 rounded">.claude/settings.json</code> — commit this
        </p>
        <CopyableSnippet
          label=".claude/settings.json contents"
          value={claudeCodeSharedSettingsSnippet(values)}
        />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">
          2. <code className="bg-muted px-1 rounded">.claude/settings.local.json</code> — never
          commit this
        </p>
        <CopyableSnippet
          label=".claude/settings.local.json contents"
          value={claudeCodeLocalSettingsSnippet(values)}
        />
      </div>

      <ul className="space-y-1.5 text-xs text-muted-foreground list-disc pl-4">
        <li>
          <code className="bg-muted px-1 rounded">OTEL_EXPORTER_OTLP_HEADERS</code> is the only
          sensitive value: it carries your organization&apos;s ingest token and your personal user
          id. Make sure{" "}
          <code className="bg-muted px-1 rounded">.claude/settings.local.json</code> is listed in
          your <code className="bg-muted px-1 rounded">.gitignore</code> before you save it, so the
          token never reaches the remote. Nothing else in this setup is a secret, which is why it
          lives in the committed file.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">OTEL_RESOURCE_ATTRIBUTES</code> names the
          project this checkout maps to. That is the same for everyone who clones the repo, so it
          belongs in the committed file
          {values.projectId === PROJECT_ID_PLACEHOLDER ? (
            <>
              {" "}
              — replace{" "}
              <code className="bg-muted px-1 rounded">{PROJECT_ID_PLACEHOLDER}</code> once and the
              team inherits it.
            </>
          ) : (
            <>, so the team inherits it.</>
          )}{" "}
          Never put your personal token here: it identifies you, so committing it would attribute
          everyone else&apos;s usage to you.
        </li>
        <li>
          The project id is repeated in the header on purpose. Claude Code Desktop does not apply
          resource attributes from the environment to its OTLP resource — confirmed by wire
          capture — while headers are forwarded as-is on every surface we tested, so the header is
          what makes Desktop attribute correctly. Drop it from both places to record the events
          against the organization only.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">OTEL_LOG_USER_PROMPTS</code> /{" "}
          <code className="bg-muted px-1 rounded">OTEL_LOG_ASSISTANT_RESPONSES</code> — opt-in,
          off by default. Set to <code className="bg-muted px-1 rounded">1</code> only if you want
          prompt/response text captured (also requires prompt capture enabled server-side).
        </li>
      </ul>

      <p className="text-xs text-muted-foreground">
        Prefer plain environment variables? The same values work in your shell profile or under{" "}
        <code className="bg-muted px-1 rounded">env</code> in the user-level{" "}
        <code className="bg-muted px-1 rounded">~/.claude/settings.json</code>. That applies to
        every project at once, so the project header can no longer vary per checkout — leave it
        out there and set it per project instead.
      </p>
      <CopyableSnippet
        label="Claude Code OTLP environment variables"
        value={claudeCodeEnvSnippet(values)}
      />
    </div>
  );
}

function CustomInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Any other tool or script can report usage by posting an OTLP log record as JSON to the
        collector. This sends one model call; run it from a bash or zsh shell.
      </p>

      <CopyableSnippet label="Custom curl example" value={customCurlSnippet(values)} scrollable />

      <ul className="space-y-1.5 text-xs text-muted-foreground list-disc pl-4">
        <li>
          The endpoint is the collector&apos;s HTTP port,{" "}
          <code className="bg-muted px-1 rounded">/v1/logs</code>. Only log records are stored;
          metrics and traces are accepted and discarded.
        </li>
        <li>
          Your personal token attributes the event to you (no user id is sent);{" "}
          <code className="bg-muted px-1 rounded">X-Aixle-Insights-Project-Id</code> attributes it
          to a project of this organization. The project header is optional, and an unknown project
          is dropped.
        </li>
        <li>
          Read from the record:{" "}
          <code className="bg-muted px-1 rounded">gen_ai.request.model</code> (or{" "}
          <code className="bg-muted px-1 rounded">gen_ai.response.model</code>),{" "}
          <code className="bg-muted px-1 rounded">gen_ai.usage.input_tokens</code> and{" "}
          <code className="bg-muted px-1 rounded">gen_ai.usage.output_tokens</code> (or{" "}
          <code className="bg-muted px-1 rounded">input_tokens</code> /{" "}
          <code className="bg-muted px-1 rounded">output_tokens</code>), and{" "}
          <code className="bg-muted px-1 rounded">timeUnixNano</code> — leave it out to use the
          time of receipt. Every other attribute is kept as event metadata.
        </li>
        <li>
          Events show up as tool <code className="bg-muted px-1 rounded">custom</code>. Do not
          reuse the <code className="bg-muted px-1 rounded">service.name</code> or event names of
          Claude Code, Cursor, Codex, Gemini CLI or Kiro, or the record is parsed as that tool.
        </li>
        <li>
          Attributes whose name ends in{" "}
          <code className="bg-muted px-1 rounded">email</code>,{" "}
          <code className="bg-muted px-1 rounded">command</code>,{" "}
          <code className="bg-muted px-1 rounded">path</code>,{" "}
          <code className="bg-muted px-1 rounded">cwd</code>,{" "}
          <code className="bg-muted px-1 rounded">secret</code>,{" "}
          <code className="bg-muted px-1 rounded">password</code>,{" "}
          <code className="bg-muted px-1 rounded">credential</code> or{" "}
          <code className="bg-muted px-1 rounded">api_key</code> are dropped before storage.
        </li>
        <li>
          A successful call returns <code className="bg-muted px-1 rounded">200</code> from the
          collector; the event appears under Events within a few seconds.
        </li>
      </ul>

      <TokenNotice hasToken={values.token !== TOKEN_PLACEHOLDER} />
    </div>
  );
}

function CursorInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Cursor has no native OTLP export, so a small hook script forwards{" "}
        <code className="bg-muted px-1 rounded">stop</code>/
        <code className="bg-muted px-1 rounded">beforeSubmitPrompt</code>/
        <code className="bg-muted px-1 rounded">afterAgentResponse</code> hook events through the
        local OTel collector.
      </p>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">1. Add <code className="bg-muted px-1 rounded">.cursor/scripts/cursor-otel-hook.py</code></p>
        <CopyableSnippet label="cursor-otel-hook.py contents" value={CURSOR_HOOK_PY_SNIPPET} scrollable />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">2. Add <code className="bg-muted px-1 rounded">.cursor/scripts/run-otel-hook.sh</code></p>
        <CopyableSnippet label="run-otel-hook.sh contents" value={CURSOR_RUN_HOOK_SH_SNIPPET} />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">3. Make both scripts executable</p>
        <p className="text-xs text-muted-foreground">
          Without it the hook fails silently with &quot;Permission denied&quot;.
        </p>
        <CopyableSnippet label="Cursor chmod command" value={CURSOR_CHMOD_SNIPPET} />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">4. Create <code className="bg-muted px-1 rounded">.cursor/.env.hooks</code></p>
        <p className="text-xs text-muted-foreground">
          Fill in your token — this file is gitignored. The collector and API URLs
          below are already filled in for this environment.
        </p>
        <CopyableSnippet label=".cursor/.env.hooks contents" value={cursorEnvHooksSnippet(values)} />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">5. Register the hooks</p>
        <p className="text-xs text-muted-foreground">
          Add to <code className="bg-muted px-1 rounded">.cursor/hooks.json</code> (project-scoped) or{" "}
          <code className="bg-muted px-1 rounded">~/.cursor/hooks.json</code> (user-scoped, use an
          absolute command path):
        </p>
        <CopyableSnippet label="Cursor hooks.json contents" value={CURSOR_HOOKS_JSON_SNIPPET} />
      </div>

      <TokenNotice hasToken={values.token !== TOKEN_PLACEHOLDER} />
    </div>
  );
}

function KiroInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Kiro CLI has no native OTLP export, so a small hook script forwards{" "}
        <code className="bg-muted px-1 rounded">userPromptSubmit</code>/
        <code className="bg-muted px-1 rounded">stop</code> hook events through the local OTel
        collector. Works with Kiro V3 and with CLI 2.x (V3 reads workspace hooks, 2.x needs an agent
        profile).
      </p>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">1. Add <code className="bg-muted px-1 rounded">.kiro/scripts/kiro-otel-hook.py</code></p>
        <CopyableSnippet label="kiro-otel-hook.py contents" value={KIRO_HOOK_PY_SNIPPET} scrollable />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">2. Add <code className="bg-muted px-1 rounded">.kiro/scripts/run-otel-hook.sh</code></p>
        <CopyableSnippet label="Kiro run-otel-hook.sh contents" value={KIRO_RUN_HOOK_SH_SNIPPET} />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">3. Make both scripts executable</p>
        <CopyableSnippet label="Kiro chmod command" value={KIRO_CHMOD_SNIPPET} />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">4. Create <code className="bg-muted px-1 rounded">.kiro/.env.hooks</code></p>
        <p className="text-xs text-muted-foreground">
          Holds your token — keep it out of git (add it to <code className="bg-muted px-1 rounded">.gitignore</code>).
          The collector and API URLs below are already filled in for this environment.
        </p>
        <CopyableSnippet label=".kiro/.env.hooks contents" value={kiroEnvHooksSnippet(values)} />
      </div>

      <Tabs defaultValue="v3">
        <TabsList>
          <TabsTrigger value="v3">Kiro V3</TabsTrigger>
          <TabsTrigger value="v2">Kiro 2.x</TabsTrigger>
        </TabsList>
        <TabsContent value="v3" className="space-y-3 pt-2">
          <div className="space-y-1.5">
            <p className="text-xs font-medium">5. Register the hooks</p>
            <p className="text-xs text-muted-foreground">
              V3 reads workspace hooks. Save as{" "}
              <code className="bg-muted px-1 rounded">.kiro/hooks/aixle-insights.json</code>:
            </p>
            <CopyableSnippet label="Kiro V3 hooks aixle-insights.json contents" value={KIRO_HOOKS_V3_JSON_SNIPPET} />
          </div>
          <div className="space-y-1.5">
            <p className="text-xs font-medium">6. Start Kiro</p>
            <p className="text-xs text-muted-foreground">
              Run it from the repository root and accept the workspace trust prompt, otherwise V3
              skips the hooks. Every session in this repository is tracked; the assistant reply and
              credits arrive a few seconds after each turn.
            </p>
            <CopyableSnippet label="Kiro V3 run command" value={KIRO_RUN_V3_SNIPPET} />
          </div>
        </TabsContent>
        <TabsContent value="v2" className="space-y-3 pt-2">
          <div className="space-y-1.5">
            <p className="text-xs font-medium">5. Register the hooks</p>
            <p className="text-xs text-muted-foreground">
              Kiro CLI 2.x ignores workspace hook files; its hooks belong to an agent profile. Save as{" "}
              <code className="bg-muted px-1 rounded">.kiro/agents/aixle-insights.json</code>:
            </p>
            <CopyableSnippet label="Kiro agent aixle-insights.json contents" value={KIRO_AGENT_JSON_SNIPPET} />
          </div>
          <div className="space-y-1.5">
            <p className="text-xs font-medium">6. Start Kiro</p>
            <p className="text-xs text-muted-foreground">
              Only sessions started with the agent are tracked; a plain{" "}
              <code className="bg-muted px-1 rounded">kiro-cli</code> uses the default agent. The
              assistant reply and credits arrive a few seconds after each turn.
            </p>
            <CopyableSnippet label="Kiro run command" value={KIRO_RUN_SNIPPET} />
          </div>
        </TabsContent>
      </Tabs>

      <TokenNotice hasToken={values.token !== TOKEN_PLACEHOLDER} />
    </div>
  );
}

function CodexInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Codex CLI exports OTLP telemetry natively via an{" "}
        <code className="bg-muted px-1 rounded">[otel]</code> config section — but save it as a
        named <em>profile</em>, not in your main{" "}
        <code className="bg-muted px-1 rounded">~/.codex/config.toml</code>. A profile only
        applies when you explicitly ask for it, so your usual Codex setup (model, trust levels,
        login) stays untouched, and switching this on and off is just adding or dropping a flag.
      </p>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">
          1. Save this as{" "}
          <code className="bg-muted px-1 rounded">~/.codex/{CODEX_PROFILE_NAME}.config.toml</code>
        </p>
        <CopyableSnippet
          label={`~/.codex/${CODEX_PROFILE_NAME}.config.toml contents`}
          value={codexConfigSnippet(values)}
          scrollable
        />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">2. Run Codex with that profile</p>
        <p className="text-xs text-muted-foreground">
          Every time — the profile only loads when you ask for it by name.
        </p>
        <CopyableSnippet label="Codex profile flag" value={CODEX_RUN_SNIPPET} />
      </div>

      <ul className="space-y-1.5 text-xs text-muted-foreground list-disc pl-4">
        <li>
          The file name (<code className="bg-muted px-1 rounded">{CODEX_PROFILE_NAME}</code>) is
          just a label — pick anything, as long as the filename and the{" "}
          <code className="bg-muted px-1 rounded">-p</code> flag match. Multiple profiles can
          coexist for different tokens or projects.
        </li>
        <li>
          Don&apos;t save it inside a folder literally named{" "}
          <code className="bg-muted px-1 rounded">.codex/</code> anywhere other than your home
          directory — e.g. a project-local{" "}
          <code className="bg-muted px-1 rounded">./.codex/config.toml</code>. Codex treats that
          path as project config and silently drops the{" "}
          <code className="bg-muted px-1 rounded">otel</code> key from it, with no error.{" "}
          <code className="bg-muted px-1 rounded">~/.codex/{CODEX_PROFILE_NAME}.config.toml</code>{" "}
          above is the one location this restriction doesn&apos;t apply to.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">endpoint</code> — used verbatim. Codex does
          not append <code className="bg-muted px-1 rounded">/v1/logs</code>, so the full path
          has to be there.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">protocol = &quot;json&quot;</code> is
          sent to the OTel collector over HTTP, which forwards all three headers to the API. For{" "}
          <code className="bg-muted px-1 rounded">otlp-grpc</code> use the collector&apos;s gRPC
          address ({resolveOtelCollectorUrl("grpc")}) instead.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">X-Aixle-Insights-Project-Id</code> — Codex sets
          no project resource attribute, so attribution goes through this header.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">log_user_prompt</code> — on by default here.
          The prompt text still only shows up in the Events view when prompt capture is enabled
          for this deployment; until then it just rides along in the raw archived payload. Set it
          to <code className="bg-muted px-1 rounded">false</code> to keep prompt text out of the
          export entirely, including from that raw archive.
        </li>
      </ul>
      <TokenNotice hasToken={values.token !== TOKEN_PLACEHOLDER} />
    </div>
  );
}

function GeminiCliInstructions({ values }: { values: SnippetValues }) {
  return (
    <div className="space-y-3">
      <p className="text-xs text-muted-foreground">
        Gemini CLI exports OTLP telemetry natively via{" "}
        <code className="bg-muted px-1 rounded">.gemini/settings.json</code>&apos;s{" "}
        <code className="bg-muted px-1 rounded">telemetry</code> block.
      </p>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">
          1. Add to <code className="bg-muted px-1 rounded">.gemini/settings.json</code> in your
          project root
        </p>
        <CopyableSnippet
          label=".gemini/settings.json telemetry block"
          value={GEMINI_CLI_SETTINGS_SNIPPET}
          scrollable
        />
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">
          2. Save the auth header in{" "}
          <code className="bg-muted px-1 rounded">.gemini/.env</code> (recommended)
        </p>
        <p className="text-xs text-muted-foreground">
          Gemini CLI&apos;s own <code className="bg-muted px-1 rounded">settings.json</code> has no
          field for a custom OTLP header at all — this works anyway because the underlying exporter
          library reads <code className="bg-muted px-1 rounded">OTEL_EXPORTER_OTLP_HEADERS</code>{" "}
          from the environment on its own, independent of Gemini CLI&apos;s own config. Gemini CLI
          loads a project-scoped{" "}
          <code className="bg-muted px-1 rounded">.gemini/.env</code> automatically — the same idea
          as a personal <code className="bg-muted px-1 rounded">settings.local.json</code>, so you
          don&apos;t have to re-export this by hand every session. Save it at your project
          root&apos;s <code className="bg-muted px-1 rounded">.gemini/.env</code> (add it to{" "}
          <code className="bg-muted px-1 rounded">.gitignore</code> — it carries your token):
        </p>
        <CopyableSnippet label=".gemini/.env contents" value={geminiCliEnvSnippet(values)} />
        <p className="text-xs text-muted-foreground">
          Requires the project folder to be trusted — accept the &quot;Do you trust this
          folder?&quot; prompt the first time, or set{" "}
          <code className="bg-muted px-1 rounded">GEMINI_CLI_TRUST_WORKSPACE=true</code>. An
          already-exported shell variable always wins over the file, so if you set one manually
          before, unset it first or the file will appear to have no effect.
        </p>
      </div>

      <div className="space-y-1.5">
        <p className="text-xs font-medium">Or export it manually for a one-off session</p>
        <CopyableSnippet label="Gemini CLI OTLP headers environment variable" value={geminiCliExportSnippet(values)} />
      </div>

      <ul className="space-y-1.5 text-xs text-muted-foreground list-disc pl-4">
        <li>
          <code className="bg-muted px-1 rounded">otlpEndpoint</code> — the collector&apos;s base
          URL, not the full path. Recent Gemini CLI versions append{" "}
          <code className="bg-muted px-1 rounded">/v1/logs</code> automatically for{" "}
          <code className="bg-muted px-1 rounded">otlpProtocol: &quot;http&quot;</code>; older
          installs may not, and would need the full path spelled out instead.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">otlpProtocol: &quot;http&quot;</code> — the
          verified path. gRPC (port {resolveOtelCollectorUrl("grpc")}) is expected to work the same
          way but hasn&apos;t been independently confirmed.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">X-Aixle-Insights-Project-Id</code> — Gemini CLI
          sets no project resource attribute, so attribution goes through this header, alongside{" "}
          <code className="bg-muted px-1 rounded">Authorization</code> in the same
          environment variable.
        </li>
        <li>
          <code className="bg-muted px-1 rounded">logPrompts</code> — opt-in, off by default. Set
          to <code className="bg-muted px-1 rounded">true</code> only if you want prompt/response
          text captured (also requires prompt capture enabled server-side).
        </li>
      </ul>
      <TokenNotice hasToken={values.token !== TOKEN_PLACEHOLDER} />
    </div>
  );
}

const STATE_LABELS: Record<string, string> = {
  waiting_for_connection: "Waiting for first event",
  active: "Receiving events",
  inactive: "Inactive",
};

interface PersonalTokenBlockProps {
  orgId?: string;
  newToken: string | null;
  regenerated: boolean;
  onTokenChange: (token: string | null, regenerated: boolean) => void;
}

/** Create-once / regenerate flow for the caller's own `otel` token. The token never comes back from the API. */
function PersonalTokenBlock({ orgId, newToken, regenerated, onTokenChange }: PersonalTokenBlockProps) {
  const { data: accounts, isLoading, isError } = useMyToolAccounts(orgId ?? "");
  const createAccount = useCreateToolAccount();
  const regenerate = useRegenerateIngestToken();
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [failed, setFailed] = useState(false);

  const account = accounts?.find((a) => a.toolName === "otel");
  const pending = createAccount.isPending || regenerate.isPending;

  const handleCreate = async () => {
    if (!orgId) return;
    setFailed(false);
    try {
      const response = await createAccount.mutateAsync({ orgId, toolName: "otel" });
      onTokenChange(response.data.ingestToken ?? null, false);
    } catch {
      setFailed(true);
    }
  };

  const handleRegenerate = async () => {
    if (!orgId || !account) return;
    setConfirmOpen(false);
    setFailed(false);
    try {
      const response = await regenerate.mutateAsync({ orgId, accountId: account.id });
      onTokenChange(response.data.ingestToken ?? null, true);
    } catch {
      setFailed(true);
    }
  };

  if (isLoading) {
    return (
      <div className="space-y-2 rounded-md border p-3" data-testid="otel-token-loading">
        <Skeleton className="h-4 w-48" />
        <Skeleton className="h-9 w-full" />
      </div>
    );
  }

  return (
    <div className="space-y-2 rounded-md border p-3">
      <p className="text-xs font-medium">
        {newToken && regenerated ? "Your new personal OTEL token" : "Your personal OTEL token"}
      </p>

      {isError && (
        <Alert variant="destructive">
          <AlertDescription>Couldn&apos;t load your token status. Close and try again.</AlertDescription>
        </Alert>
      )}

      {newToken ? (
        <>
          <p className="text-xs text-muted-foreground">
            Copy it now — it is shown only once. If you lose it, generate a new one.
          </p>
          {regenerated && (
            <p className="text-xs text-muted-foreground">
              The previous token stopped working as soon as this one was issued. Any machine still
              using it has to be updated.
            </p>
          )}
          <CopyableSnippet label="Personal OTEL token" value={newToken} />
        </>
      ) : account ? (
        <>
          <div className="flex items-center gap-2 text-xs">
            <span>Token created.</span>
            <Badge variant="outline">
              {STATE_LABELS[account.connectionState] ?? account.connectionState}
            </Badge>
          </div>
          <p className="text-xs text-muted-foreground">
            For security we can&apos;t show it again. If you lost it, generate a new one.
          </p>
          <Button
            variant="outline"
            size="sm"
            disabled={pending}
            onClick={() => setConfirmOpen(true)}
            className="w-full sm:w-auto"
          >
            {regenerate.isPending ? "Generating…" : "Generate a new token"}
          </Button>
        </>
      ) : (
        !isError && (
          <>
            <p className="text-xs text-muted-foreground">
              Each person has their own token. Events sent with it are always attributed to you. You
              can&apos;t see it again after you close this window.
            </p>
            <Button size="sm" disabled={pending} onClick={() => void handleCreate()} className="w-full sm:w-auto">
              {createAccount.isPending ? "Creating…" : "Create my token"}
            </Button>
            <p className="text-xs text-muted-foreground">
              Snippets below use a placeholder until you create your token.
            </p>
          </>
        )
      )}

      {failed && (
        <Alert variant="destructive">
          <AlertDescription>
            {account ? "Couldn't generate a new token. Try again." : "Couldn't create your token. Try again."}
          </AlertDescription>
        </Alert>
      )}

      <AlertDialog open={confirmOpen} onOpenChange={setConfirmOpen}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Generate a new token?</AlertDialogTitle>
            <AlertDialogDescription>
              Your current token stops working immediately. Every machine that uses it will stop
              sending until you update it with the new token.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction onClick={() => void handleRegenerate()}>Generate new token</AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}

export function OtelSetupInstructionsDialog({
  open,
  onOpenChange,
  orgId,
  projectId,
  isViewer = false,
}: OtelSetupInstructionsDialogProps) {
  const [selectedProjectId, setSelectedProjectId] = useState<string>("");
  // The token lives in component state only: closing the dialog drops it for good.
  const [newToken, setNewToken] = useState<string | null>(null);
  const [regenerated, setRegenerated] = useState(false);

  // A locked `projectId` (project-level entry point) wins over the org picker.
  const effectiveProjectId = projectId || selectedProjectId;

  const values: SnippetValues = {
    token: newToken ?? TOKEN_PLACEHOLDER,
    projectId: effectiveProjectId || PROJECT_ID_PLACEHOLDER,
  };

  const handleOpenChange = (next: boolean) => {
    if (!next) {
      setNewToken(null);
      setRegenerated(false);
    }
    onOpenChange(next);
  };

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      <DialogContent className="sm:max-w-2xl max-h-[85vh] overflow-y-auto overflow-x-hidden [&>*]:min-w-0">
        <DialogHeader>
          <DialogTitle>Set up OTLP telemetry</DialogTitle>
          <DialogDescription>
            Send Claude Code, Cursor, Codex, Gemini CLI or Kiro usage straight from your machine via
            OpenTelemetry. You don&apos;t need a user ID — your token identifies you.
          </DialogDescription>
        </DialogHeader>

        {isViewer ? (
          <Alert>
            <AlertCircle className="size-4" />
            <AlertDescription>
              Viewers can&apos;t send telemetry. Ask an organization owner to change your role.
            </AlertDescription>
          </Alert>
        ) : (
          <>
            <Alert>
              <AlertCircle className="size-4" />
              <AlertDescription>
                Re-run the installer to switch to your personal token. The organization token stops
                working after switch-off.
              </AlertDescription>
            </Alert>

            <PersonalTokenBlock
              orgId={orgId}
              newToken={newToken}
              regenerated={regenerated}
              onTokenChange={(token, isRegenerated) => {
                setNewToken(token);
                setRegenerated(isRegenerated);
              }}
            />

            <div className="space-y-3 rounded-md border p-3">
              <p className="text-xs font-medium">Setup values</p>
              {projectId ? (
                <div className="space-y-1">
                  <p className="text-xs text-muted-foreground">Project ID</p>
                  <CopyableSnippet label="Project ID" value={projectId} />
                </div>
              ) : (
                orgId && (
                  <ProjectIdPicker
                    orgId={orgId}
                    projectId={selectedProjectId}
                    onProjectIdChange={setSelectedProjectId}
                  />
                )
              )}
            </div>

            <InstallCommand projectId={effectiveProjectId || undefined} />
        <Tabs defaultValue="claude-code">
          <TabsList className="w-full h-auto flex-wrap">
            <TabsTrigger value="claude-code" className="flex-1">Claude Code</TabsTrigger>
            <TabsTrigger value="cursor" className="flex-1">Cursor</TabsTrigger>
            <TabsTrigger value="codex" className="flex-1">Codex</TabsTrigger>
            <TabsTrigger value="gemini-cli" className="flex-1">Gemini CLI</TabsTrigger>
            <TabsTrigger value="kiro" className="flex-1">Kiro</TabsTrigger>
            <TabsTrigger value="custom" className="flex-1">Custom</TabsTrigger>
          </TabsList>
          <TabsContent value="claude-code" className="pt-2">
            <ClaudeCodeInstructions values={values} />
          </TabsContent>
          <TabsContent value="cursor" className="pt-2">
            <CursorInstructions values={values} />
          </TabsContent>
          <TabsContent value="codex" className="pt-2">
            <CodexInstructions values={values} />
          </TabsContent>
          <TabsContent value="gemini-cli" className="pt-2">
            <GeminiCliInstructions values={values} />
          </TabsContent>
          <TabsContent value="kiro" className="pt-2">
            <KiroInstructions values={values} />
          </TabsContent>
          <TabsContent value="custom" className="pt-2">
            <CustomInstructions values={values} />
          </TabsContent>
        </Tabs>
          </>
        )}
      </DialogContent>
    </Dialog>
  );
}
