import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { DEFAULT_PRICING } from "../pricing.js";
import { readState, writeState } from "../state.js";

vi.mock("node:child_process", () => ({
  execFileSync: vi.fn(),
}));

import { execFileSync } from "node:child_process";
const mockExecFileSync = vi.mocked(execFileSync);

const mocks = vi.hoisted(() => ({
  findTranscriptFiles: vi.fn(),
  parseTranscriptFile: vi.fn(),
  mapClaudeTranscriptTurn: vi.fn(),
  isClaudeNoiseTranscriptTurn: vi.fn(() => false),
  lookupProjectByRemote: vi.fn(),
  enrichCommitProjectAttribution: vi.fn(),
  readCursorEvents: vi.fn(),
  readDailyStats: vi.fn(),
  readRecentCommitSnapshots: vi.fn(),
  readCursorTranscriptSessions: vi.fn(),
  mapCursorEvent: vi.fn(),
  mapCursorTranscriptTurn: vi.fn(),
  mapDailyStats: vi.fn(),
  mapRecentCommit: vi.fn(),
  readCursorActiveModel: vi.fn(),
  postEvent: vi.fn(),
}));

vi.mock("../readers/claude.js", () => ({
  findTranscriptFiles: mocks.findTranscriptFiles,
  parseTranscriptFile: mocks.parseTranscriptFile,
  mapTranscriptTurn: mocks.mapClaudeTranscriptTurn,
  isClaudeNoiseTranscriptTurn: mocks.isClaudeNoiseTranscriptTurn,
  isClaudeLocalCommandNoisePrompt: () => false,
}));

vi.mock("../readers/cursor.js", () => ({
  readEvents: mocks.readCursorEvents,
  readDailyStatsWithDedupe: mocks.readDailyStats,
  readRecentCommitSnapshots: mocks.readRecentCommitSnapshots,
  readCursorTranscriptSessions: mocks.readCursorTranscriptSessions,
  mapEvent: mocks.mapCursorEvent,
  mapTranscriptTurn: mocks.mapCursorTranscriptTurn,
  mapDailyStats: mocks.mapDailyStats,
  mapRecentCommit: mocks.mapRecentCommit,
  DEFAULT_CURSOR_PRICING: {
    tokens_per_line: 15,
    completion_output_per_mtok: 0.6,
    chat_input_per_mtok: 3.0,
    chat_output_per_mtok: 15.0,
  },
  HOOK_COST_MODEL: "cursor_hook",
}));

vi.mock("../cursor-settings.js", () => ({
  readCursorActiveModel: mocks.readCursorActiveModel,
}));

vi.mock("../client.js", () => ({
  postEvent: mocks.postEvent,
  postEvents: async (
    events: Array<{ occurred_at: string }>,
    host: string,
    token: string,
    options?: Record<string, unknown>
  ) => {
    const outcomes = await Promise.allSettled(
      events.map(async (event) => ({
        event,
        ok: await mocks.postEvent(event, host, token, options),
      }))
    );
    let sent = 0;
    let failed = 0;
    let lastSentAt: string | null = null;
    for (const outcome of outcomes) {
      if (outcome.status === "rejected") {
        failed++;
        continue;
      }
      if (outcome.value.ok) {
        sent++;
        const t = outcome.value.event.occurred_at;
        if (lastSentAt === null || t > lastSentAt) lastSentAt = t;
      } else {
        failed++;
      }
    }
    return { sent, failed, lastSentAt };
  },
}));

vi.mock("../lib/index.js", () => ({
  enrichCommitProjectAttribution: mocks.enrichCommitProjectAttribution,
  lookupProjectByRemote: mocks.lookupProjectByRemote,
  canonicalizeGitRemote: (remote: string) => remote,
  getGitRemoteForPath: (repoPath: string) => {
    try {
      const out = (execFileSync as ReturnType<typeof vi.fn>)(
        "git", ["-C", repoPath, "remote", "get-url", "origin"],
        { encoding: "utf-8", stdio: ["ignore", "pipe", "pipe"], timeout: 5000 }
      ) as string;
      return out?.trim() || null;
    } catch {
      return null;
    }
  },
  loadBaseConfig: () => ({ pricing: {} }),
}));

import {
  CURSOR_DAILY_STATS_WATERMARK_KEY,
  CURSOR_EVENTS_WATERMARK_KEY,
  CURSOR_RECENT_COMMIT_WATERMARK_KEY,
  cursorTranscriptTurnStateKey,
  sessionStateKey,
  filterRecentCommitsByHashDedup,
  syncTelemetryTools,
  resetBackoffStateForTests,
} from "../sync.js";

describe("syncTelemetryTools", () => {
  let appDir: string;
  const host = "http://localhost:3000";

  beforeEach(() => {
    appDir = mkdtempSync(join(tmpdir(), "aixle-insights-sync-multi-"));
    process.env.AIXLE_INSIGHTS_HOME = appDir;
    mkdirSync(appDir, { recursive: true });
    vi.clearAllMocks();
    mockExecFileSync.mockImplementation(() => {
      throw new Error("not a git repo");
    });
    mocks.findTranscriptFiles.mockReturnValue([]);
    mocks.parseTranscriptFile.mockResolvedValue([]);
    mocks.mapClaudeTranscriptTurn.mockReturnValue([]);
    mocks.lookupProjectByRemote.mockResolvedValue("not-found");
    mocks.enrichCommitProjectAttribution.mockResolvedValue(undefined);
    mocks.readCursorEvents.mockReturnValue([]);
    mocks.readDailyStats.mockReturnValue({ raw: [], deduped: [] });
    mocks.readRecentCommitSnapshots.mockReturnValue([]);
    mocks.readCursorTranscriptSessions.mockResolvedValue([]);
    mocks.mapCursorEvent.mockReturnValue(null);
    mocks.mapCursorTranscriptTurn.mockReturnValue(null);
    mocks.mapDailyStats.mockReturnValue([]);
    mocks.mapRecentCommit.mockReturnValue(null);
    mocks.readCursorActiveModel.mockReturnValue({ model: null, source: "unresolved" });
    mocks.postEvent.mockResolvedValue(true);
  });

  afterEach(() => {
    vi.restoreAllMocks();
    delete process.env.AIXLE_INSIGHTS_HOME;
    resetBackoffStateForTests();
  });

  it("processes cursor hook queue events during cursor sync", async () => {
    const queuePath = join(appDir, "hooks-queue.ndjson");
    writeFileSync(
      queuePath,
      JSON.stringify({
        captured_at: "2026-05-27T00:01:00.000Z",
        hook_event_name: "sessionEnd",
        conversation_id: "cmp-sync",
        generation_id: "gen-sync",
        model: "claude-sonnet-4-20250514",
        workspace_roots: ["/tmp/sync-repo"],
        cursor_version: "1.7.4",
      }) + "\n",
      "utf-8"
    );

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: "aixle_cursor_token" } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(result.failed).toBe(0);
    expect(mocks.postEvent).toHaveBeenCalledTimes(1);
    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({
        tool_name: "cursor",
        event_type: "chat",
        model: "claude-sonnet-4-20250514",
        metadata: expect.objectContaining({
          cost_model: "cursor_hook",
          ingest_source: "cursor_hook",
          session_id: "cursor:hook:cmp-sync:gen-sync:sessionEnd",
        }),
      }),
      host,
      "aixle_cursor_token",
      expect.any(Object)
    );
    expect(readFileSync(queuePath, "utf-8").trim()).toBe("");

    const state = readState(appDir, host, "aixle_cursor_token");
    expect(state.sessions["cursor:hook:cmp-sync:gen-sync:sessionEnd"]).toBeDefined();
  });

  it("threads credentials.insecureHttpAllowed into postEvent as allowInsecureHttp", async () => {
    const queuePath = join(appDir, "hooks-queue.ndjson");
    writeFileSync(
      queuePath,
      JSON.stringify({
        captured_at: "2026-05-27T00:01:00.000Z",
        hook_event_name: "sessionEnd",
        conversation_id: "cmp-insecure",
        generation_id: "gen-insecure",
        model: "claude-sonnet-4-20250514",
        workspace_roots: ["/tmp/sync-repo"],
        cursor_version: "1.7.4",
      }) + "\n",
      "utf-8"
    );

    await syncTelemetryTools({
      credentials: {
        host: "http://trusted-staging.example",
        accounts: { cursor: "db90_cursor_token" },
        insecureHttpAllowed: true,
      },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.anything(),
      "http://trusted-staging.example",
      "db90_cursor_token",
      expect.objectContaining({ allowInsecureHttp: true })
    );
  });

  it("defaults allowInsecureHttp to false when the credential has no consent flag", async () => {
    const queuePath = join(appDir, "hooks-queue.ndjson");
    writeFileSync(
      queuePath,
      JSON.stringify({
        captured_at: "2026-05-27T00:01:00.000Z",
        hook_event_name: "sessionEnd",
        conversation_id: "cmp-default",
        generation_id: "gen-default",
        model: "claude-sonnet-4-20250514",
        workspace_roots: ["/tmp/sync-repo"],
        cursor_version: "1.7.4",
      }) + "\n",
      "utf-8"
    );

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: "db90_cursor_token" } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.anything(),
      host,
      "db90_cursor_token",
      expect.objectContaining({ allowInsecureHttp: false })
    );
  });

  it("does not advance the cursor events watermark when all cursor events fail", async () => {
    mocks.readCursorEvents.mockReturnValue([
      { row: { requestId: "r1" }, workspacePath: "/tmp/ws" },
      { row: { requestId: "r2" }, workspacePath: "/tmp/ws" },
    ]);
    mocks.mapCursorEvent
      .mockReturnValueOnce({
        tool_name: "cursor",
        event_type: "chat",
        model: "gpt-4.1",
        tokens_in: 1,
        tokens_out: 1,
        cost_usd: 0.1,
        occurred_at: "2026-05-19T10:00:00.000Z",
        metadata: { cursor_session_id: null, workspace: "/tmp/ws", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
      })
      .mockReturnValueOnce({
        tool_name: "cursor",
        event_type: "chat",
        model: "gpt-4.1",
        tokens_in: 1,
        tokens_out: 1,
        cost_usd: 0.1,
        occurred_at: "2026-05-19T12:00:00.000Z",
        metadata: { cursor_session_id: null, workspace: "/tmp/ws", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
      });
    mocks.postEvent.mockResolvedValue(false);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: "aixle_cursor_token" } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.failed).toBe(2);
    expect(result.sent).toBe(0);
    expect(result.skipped).toBe(0);

    const state = readState(appDir, host, "aixle_cursor_token");
    expect(state.sessions[CURSOR_EVENTS_WATERMARK_KEY]).toBeUndefined();
  });

  it("advances the cursor events watermark through partial batch failures", async () => {
    mocks.readCursorEvents.mockReturnValue([
      { row: { requestId: "r1" }, workspacePath: "/tmp/ws" },
      { row: { requestId: "r2" }, workspacePath: "/tmp/ws" },
    ]);
    mocks.mapCursorEvent
      .mockReturnValueOnce({
        tool_name: "cursor",
        event_type: "chat",
        model: "gpt-4.1",
        tokens_in: 1,
        tokens_out: 1,
        cost_usd: 0.1,
        occurred_at: "2026-05-19T10:00:00.000Z",
        metadata: { cursor_session_id: null, workspace: "/tmp/ws", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
      })
      .mockReturnValueOnce({
        tool_name: "cursor",
        event_type: "chat",
        model: "gpt-4.1",
        tokens_in: 1,
        tokens_out: 1,
        cost_usd: 0.1,
        occurred_at: "2026-05-19T12:00:00.000Z",
        metadata: { cursor_session_id: null, workspace: "/tmp/ws", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
      });
    mocks.postEvent.mockImplementation(async (payload: { occurred_at: string }) =>
      payload.occurred_at === "2026-05-19T12:00:00.000Z"
    );

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: "aixle_cursor_token" } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(result.failed).toBe(1);
    const state = readState(appDir, host, "aixle_cursor_token");
    expect(state.sessions[CURSOR_EVENTS_WATERMARK_KEY]?.sentAt).toBe("2026-05-19T12:00:00.000Z");
  });

  it("tracks cursor daily stats independently from cursor event watermarks", async () => {
    const cursorToken = "aixle_cursor_token";
    mocks.readCursorEvents.mockReturnValue([
      { row: { requestId: "r1" }, workspacePath: "/tmp/state.vscdb" },
    ]);
    mocks.mapCursorEvent.mockReturnValue({
      tool_name: "cursor",
      event_type: "chat",
      model: "gpt-4.1",
      tokens_in: 3,
      tokens_out: 1,
      cost_usd: 0.1,
      occurred_at: "2026-05-19T09:00:00.000Z",
      metadata: {
        cursor_session_id: "r1",
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
      },
    });

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    mocks.postEvent.mockClear();
    mocks.readCursorEvents.mockReturnValue([]);
    mocks.readDailyStats.mockImplementation((since: Date | null) => {
      expect(since).toBeNull();
      const entry = [{ date: "2026-05-19", value: { tabSuggestedLines: 5, tabAcceptedLines: 2 }, dbPath: "/tmp/state.vscdb" }];
      return { raw: entry, deduped: entry };
    });
    mocks.mapDailyStats.mockReturnValue([
      {
        tool_name: "cursor",
        event_type: "completion",
        model: "unknown",
        tokens_in: 5,
        tokens_out: 2,
        cost_usd: 0.1,
        occurred_at: "2026-05-19T00:00:00.000Z",
        metadata: { cursor_session_id: null, workspace: "/tmp/state.vscdb", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
      },
    ]);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    const state = readState(appDir, host, cursorToken);
    expect(state.sessions[CURSOR_EVENTS_WATERMARK_KEY]?.sentAt).toBe("2026-05-19T09:00:00.000Z");
    expect(state.sessions[CURSOR_DAILY_STATS_WATERMARK_KEY]?.sentAt).toBe("2026-05-19T00:00:00.000Z");
  });

  it("re-reads same-day daily stats after watermark is set (AIX-354)", async () => {
    const cursorToken = "aixle_cursor_token";
    const dailyDate = "2026-06-23";
    const dailyPayload = {
      tool_name: "cursor" as const,
      event_type: "completion" as const,
      model: "unknown",
      tokens_in: 5,
      tokens_out: 2,
      cost_usd: 0.1,
      occurred_at: `${dailyDate}T00:00:00.000Z`,
      metadata: {
        session_id: `cursor:daily_stats:${dailyDate}:completion`,
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count" as const,
        scannable: false,
        risk_level: "none" as const,
      },
    };

    mocks.readDailyStats.mockReturnValue({
      raw: [{ date: dailyDate, value: { tabSuggestedLines: 5, tabAcceptedLines: 2 }, dbPath: "/tmp/state.vscdb" }],
      deduped: [{ date: dailyDate, value: { tabSuggestedLines: 5, tabAcceptedLines: 2 }, dbPath: "/tmp/state.vscdb" }],
    });
    mocks.mapDailyStats.mockReturnValue([dailyPayload]);

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    mocks.postEvent.mockClear();
    mocks.readDailyStats.mockImplementation((since: Date | null) => {
      expect(since?.toISOString()).toBe(`${dailyDate}T00:00:00.000Z`);
      const entry = [{ date: dailyDate, value: { tabSuggestedLines: 12, tabAcceptedLines: 4 }, dbPath: "/tmp/state.vscdb" }];
      return { raw: entry, deduped: entry };
    });
    mocks.mapDailyStats.mockReturnValue([
      {
        ...dailyPayload,
        tokens_in: 12,
        tokens_out: 4,
      },
    ]);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({ tokens_in: 12, tokens_out: 4 }),
      host,
      cursorToken,
      expect.any(Object)
    );
  });

  it("checkpoints cursor transcript sessions by file size and suppresses aggregate chat duplicates", async () => {
    const cursorToken = "aixle_cursor_token";
    mocks.readCursorTranscriptSessions.mockResolvedValue([
      {
        sessionId: "cursor-session-1",
        turnId: "cursor-session-1:1",
        filePath: "/tmp/cursor-session-1.jsonl",
        fileSize: 321,
        workspacePath: "/tmp/ws",
        composerName: "Telemetry-mcp testing",
        occurredAt: "2026-05-20T09:10:00.000Z",
        promptText: "Inspect db90_status output",
        assistantText: "The tool is not connected in this session.",
        tokensIn: 7,
        tokensOut: 11,
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      },
    ]);
    mocks.readCursorEvents.mockReturnValue([]);
    mocks.readDailyStats.mockReturnValue({
      raw: [{ date: "2026-05-20", value: { composerSuggestedLines: 12, composerAcceptedLines: 3 }, dbPath: "/tmp/state.vscdb" }],
      deduped: [{ date: "2026-05-20", value: { composerSuggestedLines: 12, composerAcceptedLines: 3 }, dbPath: "/tmp/state.vscdb" }],
    });
    mocks.mapCursorTranscriptTurn.mockReturnValue({
      tool_name: "cursor",
      event_type: "chat",
      model: "unknown",
      tokens_in: 7,
      tokens_out: 11,
      cost_usd: 0.1,
      occurred_at: "2026-05-20T09:10:00.000Z",
      metadata: {
        session_id: "cursor-session-1:1",
        cursor_session_id: "cursor-session-1",
        workspace: "/tmp/ws",
        cost_model: "estimated_transcript_text",
        scannable: true,
        risk_level: "low",
        transcript_source: "agent_transcript",
      },
    });
    mocks.mapDailyStats.mockReturnValue([
      {
        tool_name: "cursor",
        event_type: "chat",
        model: "unknown",
        tokens_in: 12,
        tokens_out: 3,
        cost_usd: 0.1,
        occurred_at: "2026-05-20T00:00:00.000Z",
        metadata: { cursor_session_id: null, workspace: "/tmp/state.vscdb", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
      },
    ]);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(mocks.postEvent).toHaveBeenCalledTimes(1);
    expect(mocks.postEvent.mock.calls[0]?.[0]).toMatchObject({
      tool_name: "cursor",
      event_type: "chat",
      metadata: {
        cursor_session_id: "cursor-session-1",
        transcript_source: "agent_transcript",
        scannable: true,
      },
    });

    const state = readState(appDir, host, cursorToken);
    expect(state.sessions[cursorTranscriptTurnStateKey("cursor-session-1:1")]).toMatchObject({
      fileSize: 321,
    });
    expect(state.sessions[CURSOR_DAILY_STATS_WATERMARK_KEY]).toBeUndefined();
  });

  it("preserves both Claude and Cursor checkpoints when both tools share one token", async () => {
    const sharedToken = "aixle_shared_token";
    mocks.findTranscriptFiles.mockReturnValue(["/tmp/session.jsonl"]);
    mocks.parseTranscriptFile.mockResolvedValue(
      [
        {
          sessionId: "sess-1",
          turnId: "sess-1:1",
          filePath: "/tmp/session.jsonl",
          fileSize: 123,
          model: "claude-sonnet-4",
          tokensIn: 10,
          tokensOut: 5,
          cacheWriteTokens: 0,
          cacheReadTokens: 0,
          occurredAt: "2026-05-19T11:00:00.000Z",
          promptText: "What changed in the release gate?",
          assistantText: "The release gate now checks package contents.",
          riskLevel: "low",
          riskScore: 0,
          riskCategories: [],
        },
      ]
    );
    mocks.mapClaudeTranscriptTurn.mockReturnValue([{
      tool_name: "claude_code",
      event_type: "chat",
      model: "claude-sonnet-4",
      tokens_in: 10,
      tokens_out: 5,
      tokens_total: 15,
      cost_usd: 0.1,
      occurred_at: "2026-05-19T11:00:00.000Z",
      metadata: {
        session_id: "sess-1:1",
        claude_session_id: "sess-1",
        transcript_source: "claude_jsonl",
        model: "claude-sonnet-4",
        base_input_tokens: 10,
        output_tokens: 5,
        cache_write_tokens: 0,
        cache_read_tokens: 0,
        risk_level: "low",
        risk_categories: [],
        risk_score: 0,
        prompt_text: "What changed in the release gate?",
        assistant_text: "The release gate now checks package contents.",
        scannable: true,
      },
    }, {
      tool_name: "claude_code",
      event_type: "edit",
      cost_usd: 0,
      occurred_at: "2026-05-19T11:00:00.000Z",
      metadata: {
        session_id: "sess-1:1:tool:edit-1",
        claude_session_id: "sess-1",
        transcript_source: "claude_jsonl",
        cost_model: "derivative",
        parent_session_id: "sess-1:1",
        scannable: false,
        risk_level: "none",
        risk_categories: [],
        risk_score: 0,
      },
    }]);
    mocks.readCursorEvents.mockReturnValue([{ row: { requestId: "r1" }, workspacePath: "/tmp/ws" }]);
    mocks.readCursorTranscriptSessions.mockResolvedValue([]);
    mocks.mapCursorEvent.mockReturnValue({
      tool_name: "cursor",
      event_type: "chat",
      model: "gpt-4.1",
      tokens_in: 1,
      tokens_out: 1,
      cost_usd: 0.1,
      occurred_at: "2026-05-19T12:00:00.000Z",
      metadata: { cursor_session_id: null, workspace: "/tmp/ws", cost_model: "estimated_line_count", scannable: false, risk_level: "none" },
    });
    mocks.postEvent.mockImplementation(async () => {
      await new Promise((resolve) => setTimeout(resolve, 5));
      return true;
    });

    const result = await syncTelemetryTools({
      credentials: {
        host,
        accounts: {
          claude_code: sharedToken,
          cursor: sharedToken,
        },
      },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
    });

    expect(result.failed).toBe(0);
    expect(result.sent).toBe(3);
    expect(mocks.postEvent).toHaveBeenCalledTimes(3);
    const state = readState(appDir, host, sharedToken);
    expect(state.sessions[sessionStateKey("sess-1:1")]).toBeDefined();
    expect(state.sessions[CURSOR_EVENTS_WATERMARK_KEY]?.sentAt).toBe("2026-05-19T12:00:00.000Z");
  });

  it("re-emits appended derivatives when a turn grows after a mid-turn sync", async () => {
    const token = "aixle_claude_midturn_token";
    mocks.findTranscriptFiles.mockReturnValue(["/tmp/session.jsonl"]);

    const baseTurn = {
      sessionId: "sess-mt",
      turnId: "sess-mt:1",
      filePath: "/tmp/session.jsonl",
      fileSize: 100,
      model: "claude-sonnet-4",
      tokensIn: 10,
      tokensOut: 5,
      cacheWriteTokens: 0,
      cacheReadTokens: 0,
      occurredAt: "2026-05-19T11:00:00.000Z",
      promptText: "Do two things",
      assistantText: "Working on it.",
      riskLevel: "low",
      riskScore: 0,
      riskCategories: [],
      toolUses: [],
      navToolCalls: 0,
      totalToolCalls: 1,
    };
    const chatPayload = {
      tool_name: "claude_code",
      event_type: "chat",
      cost_usd: 0.1,
      occurred_at: "2026-05-19T11:00:00.000Z",
      metadata: { session_id: "sess-mt:1", claude_session_id: "sess-mt", transcript_source: "claude_jsonl", scannable: true, risk_level: "low", risk_categories: [], risk_score: 0 },
    };
    const derivative1 = {
      tool_name: "claude_code",
      event_type: "edit",
      cost_usd: 0,
      occurred_at: "2026-05-19T11:00:00.000Z",
      metadata: { session_id: "sess-mt:1:tool:edit-1", claude_session_id: "sess-mt", transcript_source: "claude_jsonl", cost_model: "derivative", parent_session_id: "sess-mt:1", scannable: false, risk_level: "none", risk_categories: [], risk_score: 0 },
    };
    const derivative2 = {
      ...derivative1,
      metadata: { ...derivative1.metadata, session_id: "sess-mt:1:tool:edit-2" },
    };

    // First sync: turn has one tool use → chat + first derivative.
    mocks.parseTranscriptFile.mockResolvedValueOnce([{ ...baseTurn, contentHash: "hash-1" }]);
    mocks.mapClaudeTranscriptTurn.mockReturnValueOnce([chatPayload, derivative1]);

    const first = await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
    });
    expect(first).toMatchObject({ sent: 2, failed: 0 });
    expect(readState(appDir, host, token).sessions[sessionStateKey("sess-mt:1")]?.contentHash).toBe("hash-1");

    mocks.postEvent.mockClear();

    // Second sync: same turnId, but Claude appended a second tool use → new hash.
    mocks.parseTranscriptFile.mockResolvedValueOnce([{ ...baseTurn, contentHash: "hash-2" }]);
    mocks.mapClaudeTranscriptTurn.mockReturnValueOnce([chatPayload, derivative1, derivative2]);

    const second = await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
    });

    // The turn must NOT be skipped: its derivatives (incl. the new one) are re-sent.
    expect(second).toMatchObject({ sent: 3, failed: 0 });
    const sentIds = mocks.postEvent.mock.calls.map((c) => (c[0] as { metadata: { session_id: string } }).metadata.session_id);
    expect(sentIds).toContain("sess-mt:1:tool:edit-2");
    expect(readState(appDir, host, token).sessions[sessionStateKey("sess-mt:1")]?.contentHash).toBe("hash-2");
  });

  it("does not checkpoint a Claude turn when a derivative payload fails", async () => {
    const token = "aixle_claude_token";
    mocks.findTranscriptFiles.mockReturnValue(["/tmp/session.jsonl"]);
    mocks.parseTranscriptFile.mockResolvedValue([{
      sessionId: "sess-fail",
      turnId: "sess-fail:1",
      filePath: "/tmp/session.jsonl",
      fileSize: 123,
      model: "claude-sonnet-4",
      tokensIn: 10,
      tokensOut: 5,
      cacheWriteTokens: 0,
      cacheReadTokens: 0,
      occurredAt: "2026-05-19T11:00:00.000Z",
      promptText: "Make a change",
      assistantText: "",
      riskLevel: "low",
      riskScore: 0,
      riskCategories: [],
    }]);
    mocks.mapClaudeTranscriptTurn.mockReturnValue([
      {
        tool_name: "claude_code",
        event_type: "chat",
        cost_usd: 0.1,
        occurred_at: "2026-05-19T11:00:00.000Z",
        metadata: {
          session_id: "sess-fail:1",
          claude_session_id: "sess-fail",
          transcript_source: "claude_jsonl",
          scannable: true,
          risk_level: "low",
          risk_categories: [],
          risk_score: 0,
        },
      },
      {
        tool_name: "claude_code",
        event_type: "edit",
        cost_usd: 0,
        occurred_at: "2026-05-19T11:00:00.000Z",
        metadata: {
          session_id: "sess-fail:1:tool:edit-1",
          claude_session_id: "sess-fail",
          transcript_source: "claude_jsonl",
          cost_model: "derivative",
          parent_session_id: "sess-fail:1",
          scannable: false,
          risk_level: "none",
          risk_categories: [],
          risk_score: 0,
        },
      },
    ]);
    mocks.postEvent.mockResolvedValueOnce(true).mockResolvedValueOnce(false);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
    });

    expect(result).toMatchObject({ sent: 0, failed: 1 });
    expect(mocks.postEvent).toHaveBeenCalledTimes(2);
    expect(readState(appDir, host, token).sessions[sessionStateKey("sess-fail:1")]).toBeUndefined();
  });

  it("dry-run logs and counts every Claude parent/derivative payload without posting", async () => {
    const token = "aixle_claude_dry_run_token";
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    mocks.findTranscriptFiles.mockReturnValue(["/tmp/session.jsonl"]);
    mocks.parseTranscriptFile.mockResolvedValue([{
      sessionId: "sess-dry",
      turnId: "sess-dry:1",
      filePath: "/tmp/session.jsonl",
      fileSize: 123,
      model: "claude-sonnet-4",
      tokensIn: 10,
      tokensOut: 5,
      cacheWriteTokens: 0,
      cacheReadTokens: 0,
      occurredAt: "2026-05-19T11:00:00.000Z",
      promptText: "Make a change",
      assistantText: "",
      riskLevel: "low",
      riskScore: 0,
      riskCategories: [],
    }]);
    mocks.mapClaudeTranscriptTurn.mockReturnValue([
      {
        tool_name: "claude_code",
        event_type: "chat",
        cost_usd: 0.1,
        occurred_at: "2026-05-19T11:00:00.000Z",
        metadata: { session_id: "sess-dry:1", claude_session_id: "sess-dry", transcript_source: "claude_jsonl", scannable: true, risk_level: "low", risk_categories: [], risk_score: 0 },
      },
      {
        tool_name: "claude_code",
        event_type: "edit",
        cost_usd: 0,
        occurred_at: "2026-05-19T11:00:00.000Z",
        metadata: { session_id: "sess-dry:1:tool:edit-1", claude_session_id: "sess-dry", transcript_source: "claude_jsonl", cost_model: "derivative", parent_session_id: "sess-dry:1", scannable: false, risk_level: "none", risk_categories: [], risk_score: 0 },
      },
    ]);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: true,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
    });

    expect(result).toMatchObject({ sent: 2, failed: 0 });
    expect(mocks.postEvent).not.toHaveBeenCalled();
    expect(logSpy.mock.calls.filter(([line]) => String(line).startsWith("[dry-run] Would send Claude"))).toHaveLength(2);
    logSpy.mockRestore();
  });

  it("posts recent-commit snapshots and advances the recent-commit watermark", async () => {
    const cursorToken = "aixle_cursor_token";
    mocks.readRecentCommitSnapshots.mockReturnValue([
      {
        dbPath: "/tmp/state.vscdb",
        value: {
          timestamp: 1716215400000,
          commitHash: "deadbeef",
          linesAdded: 8,
          linesDeleted: 2,
        },
      },
    ]);
    mocks.mapRecentCommit.mockReturnValue({
      tool_name: "cursor",
      event_type: "commit",
      model: "unknown",
      tokens_in: 8,
      tokens_out: 2,
      cost_usd: 0.1,
      occurred_at: "2026-05-20T14:30:00.000Z",
      metadata: {
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
        source: "recent_commit",
        commit_hash: "deadbeef",
      },
    });

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(mocks.mapRecentCommit).toHaveBeenCalled();
    const state = readState(appDir, host, cursorToken);
    expect(state.sessions[CURSOR_RECENT_COMMIT_WATERMARK_KEY]?.sentAt).toBe(
      "2026-05-20T14:30:00.000Z"
    );
    expect(state.lastRecentCommitHashes).toEqual(["deadbeef"]);
    expect(mocks.readRecentCommitSnapshots.mock.calls[0]?.[0]).toBeNull();
  });

  it("reads recent commits with since=null when hash dedupe is enabled", async () => {
    const cursorToken = "aixle_cursor_token";
    writeState(
      {
        version: 1,
        sessions: {
          [CURSOR_RECENT_COMMIT_WATERMARK_KEY]: {
            fileSize: 0,
            sentAt: "2026-05-19T12:00:00.000Z",
          },
        },
      },
      appDir,
      host,
      cursorToken
    );

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(mocks.readRecentCommitSnapshots.mock.calls[0]?.[0]).toBeNull();
  });

  it("skips recent commit when lastRecentCommitHashes already contains the hash", async () => {
    const cursorToken = "aixle_cursor_token";
    writeState(
      {
        version: 1,
        sessions: {
          [CURSOR_RECENT_COMMIT_WATERMARK_KEY]: {
            fileSize: 0,
            sentAt: "2026-05-19T12:00:00.000Z",
          },
        },
        lastRecentCommitHashes: ["deadbeef"],
      },
      appDir,
      host,
      cursorToken
    );
    mocks.readRecentCommitSnapshots.mockReturnValue([
      {
        dbPath: "/tmp/state.vscdb",
        value: {
          timestamp: 1716215400000,
          commitHash: "deadbeef",
          linesAdded: 8,
          linesDeleted: 2,
        },
      },
    ]);
    mocks.mapRecentCommit.mockReturnValue({
      tool_name: "cursor",
      event_type: "commit",
      model: "unknown",
      tokens_in: 8,
      tokens_out: 2,
      cost_usd: 0.1,
      occurred_at: "2026-05-20T14:30:00.000Z",
      metadata: {
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
        source: "recent_commit",
        commit_hash: "deadbeef",
      },
    });

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(mocks.readRecentCommitSnapshots.mock.calls[0]?.[0]).toBeNull();
    expect(mocks.postEvent).not.toHaveBeenCalled();
    expect(result.sent).toBe(0);
  });

  it("fullScan ignores watermarks and commit hash dedupe", async () => {
    const cursorToken = "aixle_cursor_token";
    writeState(
      {
        version: 1,
        sessions: {
          [CURSOR_EVENTS_WATERMARK_KEY]: {
            fileSize: 0,
            sentAt: "2026-05-19T12:00:00.000Z",
          },
          [CURSOR_RECENT_COMMIT_WATERMARK_KEY]: {
            fileSize: 0,
            sentAt: "2026-05-19T12:00:00.000Z",
          },
        },
        lastRecentCommitHashes: ["deadbeef"],
      },
      appDir,
      host,
      cursorToken
    );
    mocks.readRecentCommitSnapshots.mockReturnValue([
      {
        dbPath: "/tmp/state.vscdb",
        value: {
          timestamp: 1716215400000,
          commitHash: "deadbeef",
          linesAdded: 8,
          linesDeleted: 2,
        },
      },
    ]);
    mocks.mapRecentCommit.mockReturnValue({
      tool_name: "cursor",
      event_type: "commit",
      model: "unknown",
      tokens_in: 8,
      tokens_out: 2,
      cost_usd: 0.1,
      occurred_at: "2026-05-20T14:30:00.000Z",
      metadata: {
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
        source: "recent_commit",
        commit_hash: "deadbeef",
      },
    });

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
      fullScan: true,
    });

    expect(mocks.readCursorEvents.mock.calls[0]?.[0]).toBeNull();
    expect(mocks.readRecentCommitSnapshots.mock.calls[0]?.[0]).toBeNull();
    expect(result.sent).toBe(1);
  });

  it("passes active model from settings into daily stats and commit mappers", async () => {
    const cursorToken = "aixle_cursor_token";
    mocks.readCursorActiveModel.mockReturnValue({ model: "claude-4-sonnet", source: "settings_json" });
    mocks.readDailyStats.mockReturnValue({
      raw: [
        {
          date: "2026-05-20",
          value: { tabSuggestedLines: 5, tabAcceptedLines: 2 },
          dbPath: "/tmp/state.vscdb",
        },
      ],
      deduped: [
        {
          date: "2026-05-20",
          value: { tabSuggestedLines: 5, tabAcceptedLines: 2 },
          dbPath: "/tmp/state.vscdb",
        },
      ],
    });
    mocks.mapDailyStats.mockReturnValue([
      {
        tool_name: "cursor",
        event_type: "completion",
        model: "claude-4-sonnet",
        tokens_in: 5,
        tokens_out: 2,
        cost_usd: 0.1,
        occurred_at: "2026-05-20T00:00:00.000Z",
        metadata: {
          cursor_session_id: null,
          workspace: "/tmp/state.vscdb",
          cost_model: "estimated_line_count",
          scannable: false,
          risk_level: "none",
        },
      },
    ]);
    mocks.readRecentCommitSnapshots.mockReturnValue([
      {
        dbPath: "/tmp/state.vscdb",
        value: {
          timestamp: 1716215400000,
          commitHash: "deadbeef",
          linesAdded: 8,
          linesDeleted: 2,
        },
      },
    ]);
    mocks.mapRecentCommit.mockReturnValue({
      tool_name: "cursor",
      event_type: "commit",
      model: "claude-4-sonnet",
      tokens_in: 8,
      tokens_out: 2,
      cost_usd: 0.1,
      occurred_at: "2026-05-20T14:30:00.000Z",
      metadata: {
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
        source: "recent_commit",
        commit_hash: "deadbeef",
      },
    });

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(mocks.readCursorActiveModel).toHaveBeenCalledTimes(1);
    expect(mocks.mapDailyStats).toHaveBeenCalledWith(
      expect.anything(),
      undefined,
      expect.anything(),
      "claude-4-sonnet",
      "settings_json"
    );
    expect(mocks.mapRecentCommit).toHaveBeenCalledWith(
      expect.anything(),
      undefined,
      expect.anything(),
      "claude-4-sonnet",
      "settings_json"
    );
  });

  it("overrides Claude auto-detected cwd project instead of reusing the sync cwd project", async () => {
    const sharedToken = "aixle_shared_token";
    mocks.findTranscriptFiles.mockReturnValue(["/tmp/session.jsonl"]);
    mocks.parseTranscriptFile.mockResolvedValue([
      {
        sessionId: "sess-claude",
        turnId: "sess-claude:1",
        filePath: "/tmp/session.jsonl",
        fileSize: 123,
        cwd: "/repos/right-project",
        model: "claude-sonnet-4",
        tokensIn: 10,
        tokensOut: 5,
        cacheWriteTokens: 0,
        cacheReadTokens: 0,
        occurredAt: "2026-05-19T11:00:00.000Z",
        promptText: "Check project attribution",
        assistantText: "Using the repo-specific cwd.",
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      },
    ]);
    mockExecFileSync.mockReturnValue("git@github.com:org/right-project.git\n" as unknown as Buffer);
    mocks.lookupProjectByRemote.mockResolvedValue({ project_id: "proj-from-cwd", name: "Right Project" });
    mocks.mapClaudeTranscriptTurn.mockImplementation((_turn, options) => ([{
      tool_name: "claude_code",
      event_type: "chat",
      model: "claude-sonnet-4",
      tokens_in: 10,
      tokens_out: 5,
      tokens_total: 15,
      cost_usd: 0.1,
      occurred_at: "2026-05-19T11:00:00.000Z",
      project_id: options?.projectId ?? undefined,
      metadata: {
        session_id: "sess-claude:1",
        claude_session_id: "sess-claude",
        transcript_source: "claude_jsonl",
        model: "claude-sonnet-4",
        base_input_tokens: 10,
        output_tokens: 5,
        cache_write_tokens: 0,
        cache_read_tokens: 0,
        risk_level: "low",
        risk_categories: [],
        risk_score: 0,
        prompt_text: "Check project attribution",
        assistant_text: "Using the repo-specific cwd.",
        scannable: true,
      },
    }]));

    await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: sharedToken } },
      dryRun: false,
      verbose: false,
      projectId: "wrong-sync-cwd-project",
      projectIdSource: "auto-detect",
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
    });

    expect(mocks.mapClaudeTranscriptTurn).toHaveBeenCalledWith(
      expect.objectContaining({ cwd: "/repos/right-project" }),
      expect.objectContaining({ projectId: "proj-from-cwd" })
    );
  });

  it("overrides Cursor workspace payloads with workspace-specific project attribution", async () => {
    const cursorToken = "aixle_cursor_token";
    mocks.readCursorEvents.mockReturnValue([
      { row: { requestId: "r1" }, workspacePath: "/tmp/storage/workspace-a" },
    ]);
    mocks.mapCursorEvent.mockReturnValue({
      tool_name: "cursor",
      event_type: "chat",
      model: "gpt-4.1",
      tokens_in: 3,
      tokens_out: 1,
      cost_usd: 0.1,
      occurred_at: "2026-05-19T09:00:00.000Z",
      project_id: "wrong-sync-cwd-project",
      metadata: {
        cursor_session_id: "r1",
        workspace: "/tmp/storage/workspace-a",
        workspace_folder: "/repos/right-project",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
      },
    });
    mockExecFileSync.mockReturnValue("git@github.com:org/right-project.git\n" as unknown as Buffer);
    mocks.lookupProjectByRemote.mockResolvedValue({ project_id: "proj-from-workspace", name: "Right Project" });

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: "wrong-sync-cwd-project",
      projectIdSource: "auto-detect",
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({
        project_id: "proj-from-workspace",
        metadata: expect.objectContaining({ workspace_folder: "/repos/right-project" }),
      }),
      host,
      cursorToken,
      expect.any(Object)
    );
  });

  it("sets validationFailed on cursor dry-run when payload contract fails", async () => {
    const cursorToken = "aixle_cursor_token";
    mocks.readCursorEvents.mockReturnValue([{ row: { requestId: "r1" }, workspacePath: "/tmp/ws" }]);
    mocks.mapCursorEvent.mockReturnValue({
      tool_name: "cursor",
      event_type: "completion",
      model: "unknown",
      tokens_in: 1,
      tokens_out: 1,
      cost_usd: 0.01,
      occurred_at: "2026-05-20T00:00:00.000Z",
      metadata: {
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count",
        scannable: false,
        risk_level: "none",
      },
    });

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: true,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(result.validationFailed).toBe(true);
  });

  it("scopeDir: only syncs Claude turns whose cwd matches and resolves the project per turn (not the pre-resolved one)", async () => {
    const token = "aixle_scoped_token";
    mockExecFileSync.mockImplementation(() => "git@github.com:org/test-repo.git\n");
    mocks.lookupProjectByRemote.mockResolvedValue({ project_id: "project-of-turn-cwd", name: "T" });
    mocks.findTranscriptFiles.mockReturnValue(["/transcripts/a.jsonl"]);
    mocks.parseTranscriptFile.mockResolvedValueOnce([
      {
        sessionId: "sess-a",
        turnId: "sess-a:1",
        filePath: "/transcripts/a.jsonl",
        fileSize: 100,
        cwd: "/repos/test-repo",
        model: "claude-sonnet-4",
        tokensIn: 10,
        tokensOut: 5,
        cacheWriteTokens: 0,
        cacheReadTokens: 0,
        occurredAt: "2026-05-19T10:00:00.000Z",
        promptText: "in scope",
        assistantText: "yes",
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      },
      {
        sessionId: "sess-b",
        turnId: "sess-b:1",
        filePath: "/transcripts/a.jsonl",
        fileSize: 100,
        cwd: "/repos/insights",
        model: "claude-sonnet-4",
        tokensIn: 8,
        tokensOut: 3,
        cacheWriteTokens: 0,
        cacheReadTokens: 0,
        occurredAt: "2026-05-19T10:01:00.000Z",
        promptText: "out of scope",
        assistantText: "no",
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      },
    ]);
    mocks.mapClaudeTranscriptTurn.mockImplementation((_turn, options) => ([{
      tool_name: "claude_code",
      event_type: "chat",
      occurred_at: "2026-05-19T10:00:00.000Z",
      cost_usd: null,
      project_id: options?.projectId ?? undefined,
      metadata: {
        session_id: _turn.turnId,
        claude_session_id: _turn.sessionId,
        transcript_source: "claude_jsonl",
        model: null,
        base_input_tokens: 0,
        output_tokens: 0,
        cache_write_tokens: 0,
        cache_read_tokens: 0,
        risk_level: "low",
        risk_categories: [],
        risk_score: 0,
        scannable: true as const,
      },
    }]));

    await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: false,
      verbose: false,
      projectId: "scoped-project-id",
      projectIdSource: "auto-detect",
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
      scopeDir: "/repos/test-repo",
    });

    expect(mocks.postEvent).toHaveBeenCalledTimes(1);
    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({ project_id: "project-of-turn-cwd" }),
      host,
      token,
      expect.any(Object)
    );
    expect(mockExecFileSync).toHaveBeenCalledTimes(1);
  });

  describe("per-item project resolution (AIX-538)", () => {
    const token = "aixle_per_item_token";
    const turn = (id: string, cwd: string | undefined, contentHash = "h1") => ({
      sessionId: "sess-1",
      turnId: id,
      filePath: "/transcripts/a.jsonl",
      fileSize: 100,
      cwd,
      contentHash,
      model: "claude-sonnet-4",
      tokensIn: 10,
      tokensOut: 5,
      cacheWriteTokens: 0,
      cacheReadTokens: 0,
      occurredAt: "2026-05-19T10:00:00.000Z",
      promptText: "p",
      assistantText: "a",
      riskLevel: "low",
      riskScore: 0,
      riskCategories: [],
    });
    const run = (extra: Record<string, unknown> = {}) =>
      syncTelemetryTools({
        credentials: { host, accounts: { claude_code: token } },
        dryRun: false,
        verbose: false,
        projectId: "proj-A",
        projectIdSource: "auto-detect",
        pricing: DEFAULT_PRICING,
        appDir,
        tools: ["claude_code"],
        scopeDir: "/repos/a",
        ...extra,
      } as never);
    const posted = () =>
      mocks.postEvent.mock.calls.map((c) => ({
        turn: (c[0] as { metadata: { session_id: string } }).metadata.session_id,
        project: (c[0] as { project_id?: string }).project_id,
      }));
    const remotes: Record<string, string | Error> = {
      "/repos/a": "git@github.com:org/a.git\n",
      "/repos/a/vendor/b": "git@github.com:org/b.git\n",
    };
    const projects: Record<string, string> = { "org/a": "proj-A", "org/b": "proj-B" };

    beforeEach(() => {
      mocks.findTranscriptFiles.mockReturnValue(["/transcripts/a.jsonl"]);
      mocks.mapClaudeTranscriptTurn.mockImplementation((t, options) => [
        {
          tool_name: "claude_code",
          event_type: "chat",
          occurred_at: "2026-05-19T10:00:00.000Z",
          cost_usd: null,
          project_id: options?.projectId ?? undefined,
          metadata: {
            session_id: t.turnId,
            claude_session_id: t.sessionId,
            transcript_source: "claude_jsonl",
            model: null,
            base_input_tokens: 0,
            output_tokens: 0,
            cache_write_tokens: 0,
            cache_read_tokens: 0,
            risk_level: "low",
            risk_categories: [],
            risk_score: 0,
            scannable: true as const,
          },
        },
      ]);
      mockExecFileSync.mockImplementation((cmd: unknown, args?: readonly unknown[]) => {
        const path = Array.isArray(args) ? String(args[1]) : "";
        const r = cmd === "git" ? remotes[path] : undefined;
        if (typeof r === "string") return r;
        throw new Error("no origin");
      });
      mocks.lookupProjectByRemote.mockImplementation(async (remote: string) => {
        const key = Object.keys(projects).find((k) => String(remote).includes(k));
        return key ? { project_id: projects[key], name: key } : null;
      });
    });

    it("one session spanning two repos sends each turn with its own project", async () => {
      mocks.parseTranscriptFile.mockResolvedValueOnce([
        turn("sess-1:1", "/repos/a"),
        turn("sess-1:2", "/repos/a/vendor/b"),
      ]);
      await run();
      expect(posted()).toEqual([
        { turn: "sess-1:1", project: "proj-A" },
        { turn: "sess-1:2", project: "proj-B" },
      ]);
    });

    it("explicit flag/config project wins for every item with no lookups", async () => {
      mocks.parseTranscriptFile.mockResolvedValueOnce([
        turn("sess-1:1", "/repos/a"),
        turn("sess-1:2", "/repos/a/vendor/b"),
      ]);
      await run({ projectId: "proj-FLAG", projectIdSource: "flag" });
      expect(posted().map((p) => p.project)).toEqual(["proj-FLAG", "proj-FLAG"]);
      expect(mocks.lookupProjectByRemote).not.toHaveBeenCalled();
    });

    it("a nested cwd with no origin or an unknown remote is unattributed, not the scope project", async () => {
      remotes["/repos/a/no-origin"] = new Error("x");
      remotes["/repos/a/unknown"] = "git@github.com:org/unknown.git\n";
      try {
        mocks.parseTranscriptFile.mockResolvedValueOnce([
          turn("sess-1:1", "/repos/a/no-origin"),
          turn("sess-1:2", "/repos/a/unknown"),
        ]);
        await run();
        expect(posted()).toEqual([
          { turn: "sess-1:1", project: undefined },
          { turn: "sess-1:2", project: undefined },
        ]);
      } finally {
        delete remotes["/repos/a/no-origin"];
        delete remotes["/repos/a/unknown"];
      }
    });

    it("a lookup failure for one cwd leaves other items alone and is retried on the next sync", async () => {
      let failB = true;
      mocks.lookupProjectByRemote.mockImplementation(async (remote: string) => {
        if (String(remote).includes("org/b")) {
          if (failB) throw new Error("503");
          return { project_id: "proj-B", name: "b" };
        }
        return { project_id: "proj-A", name: "a" };
      });
      mocks.parseTranscriptFile.mockResolvedValue([
        turn("sess-1:1", "/repos/a"),
        turn("sess-1:2", "/repos/a/vendor/b"),
      ]);
      await run();
      expect(posted()[0]).toEqual({ turn: "sess-1:1", project: "proj-A" });
      expect(posted()[1]?.project).toBeUndefined();

      failB = false;
      mocks.postEvent.mockClear();
      mocks.parseTranscriptFile.mockResolvedValue([turn("sess-1:2", "/repos/a/vendor/b", "h2")]);
      await run();
      expect(posted()).toEqual([{ turn: "sess-1:2", project: "proj-B" }]);
    });

    it("a re-emitted turn (changed content hash) re-resolves from its own cwd", async () => {
      mocks.parseTranscriptFile.mockResolvedValue([turn("sess-1:2", "/repos/a/vendor/b", "h1")]);
      await run();
      mocks.postEvent.mockClear();
      mocks.parseTranscriptFile.mockResolvedValue([turn("sess-1:2", "/repos/a/vendor/b", "h2")]);
      await run();
      expect(posted()).toEqual([{ turn: "sess-1:2", project: "proj-B" }]);
    });

    it("a turn without a usable cwd is skipped by the scope check (no foreign attribution)", async () => {
      mocks.parseTranscriptFile.mockResolvedValueOnce([turn("sess-1:1", undefined)]);
      await run();
      expect(mocks.postEvent).not.toHaveBeenCalled();
    });

    describe("Cursor payloads under scopeDir", () => {
      const cursorSession = (id: string, workspacePath: string) => ({
        sessionId: id,
        turnId: `${id}:1`,
        filePath: `/tmp/${id}.jsonl`,
        fileSize: 200,
        workspacePath,
        composerName: "c",
        occurredAt: "2026-05-20T09:10:00.000Z",
        promptText: "p",
        assistantText: "a",
        tokensIn: 5,
        tokensOut: 3,
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      });
      const runCursor = (extra: Record<string, unknown> = {}) =>
        syncTelemetryTools({
          credentials: { host, accounts: { cursor: token } },
          dryRun: false,
          verbose: false,
          projectId: "proj-A",
          projectIdSource: "auto-detect",
          pricing: DEFAULT_PRICING,
          appDir,
          tools: ["cursor"],
          scopeDir: "/repos/a",
          ...extra,
        } as never);
      const postedCursor = () =>
        mocks.postEvent.mock.calls.map((c) => ({
          turn: (c[0] as { metadata: { session_id: string } }).metadata.session_id,
          project: (c[0] as { project_id?: string }).project_id,
        }));

      beforeEach(() => {
        mocks.readCursorTranscriptSessions.mockResolvedValue([
          cursorSession("cur-1", "/repos/a"),
          cursorSession("cur-2", "/repos/a/vendor/b"),
        ]);
        mocks.mapCursorTranscriptTurn.mockImplementation((t: { turnId: string; workspacePath: string }) => ({
          tool_name: "cursor",
          event_type: "chat",
          model: "unknown",
          tokens_in: 5,
          tokens_out: 3,
          cost_usd: 0.05,
          occurred_at: "2026-05-20T09:10:00.000Z",
          // Simulates a payload pre-stamped with the scope project; per-item resolution must override it.
          project_id: "proj-A",
          metadata: {
            session_id: t.turnId,
            cursor_session_id: t.turnId.split(":")[0],
            workspace: t.workspacePath,
            cost_model: "estimated_transcript_text",
            scannable: true,
            risk_level: "low",
            transcript_source: "agent_transcript",
          },
        }));
      });

      it("resolves each payload from its own workspace, not the pre-resolved scope project", async () => {
        await runCursor();
        expect(postedCursor()).toEqual([
          { turn: "cur-1:1", project: "proj-A" },
          { turn: "cur-2:1", project: "proj-B" },
        ]);
      });

      it("explicit flag/config project wins for every payload with no lookups", async () => {
        await runCursor({ projectId: "proj-FLAG", projectIdSource: "flag" });
        expect(postedCursor().map((p) => p.project)).toEqual(["proj-FLAG", "proj-FLAG"]);
        expect(mocks.lookupProjectByRemote).not.toHaveBeenCalled();
      });
    });
  });

  it("scopeDir + null projectId: falls back to per-turn cwd lookup for Claude turns", async () => {
    const token = "aixle_scoped_token";
    mockExecFileSync.mockImplementation((cmd: unknown, args?: readonly unknown[]) => {
      if (
        cmd === "git" &&
        Array.isArray(args) &&
        args[0] === "-C" &&
        args[1] === "/repos/test-repo" &&
        args[2] === "remote" &&
        args[3] === "get-url"
      ) {
        return "git@github.com:org/test-repo.git\n";
      }
      throw new Error("not a git repo");
    });
    mocks.lookupProjectByRemote.mockResolvedValue({
      project_id: "recovered-from-cwd",
      name: "Test Repo",
    });
    mocks.findTranscriptFiles.mockReturnValue(["/transcripts/a.jsonl"]);
    mocks.parseTranscriptFile.mockResolvedValueOnce([
      {
        sessionId: "sess-a",
        turnId: "sess-a:1",
        filePath: "/transcripts/a.jsonl",
        fileSize: 100,
        cwd: "/repos/test-repo",
        model: "claude-sonnet-4",
        tokensIn: 10,
        tokensOut: 5,
        cacheWriteTokens: 0,
        cacheReadTokens: 0,
        occurredAt: "2026-05-19T10:00:00.000Z",
        promptText: "in scope",
        assistantText: "yes",
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      },
    ]);
    mocks.mapClaudeTranscriptTurn.mockImplementation((_turn, options) => ([{
      tool_name: "claude_code",
      event_type: "chat",
      occurred_at: "2026-05-19T10:00:00.000Z",
      cost_usd: null,
      project_id: options?.projectId ?? undefined,
      metadata: {
        session_id: _turn.turnId,
        claude_session_id: _turn.sessionId,
        transcript_source: "claude_jsonl",
        model: null,
        base_input_tokens: 0,
        output_tokens: 0,
        cache_write_tokens: 0,
        cache_read_tokens: 0,
        risk_level: "low",
        risk_categories: [],
        risk_score: 0,
        scannable: true as const,
      },
    }]));

    await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: false,
      verbose: false,
      projectId: null,
      projectIdSource: "none",
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
      scopeDir: "/repos/test-repo",
    });

    expect(mocks.postEvent).toHaveBeenCalledTimes(1);
    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({ project_id: "recovered-from-cwd" }),
      host,
      token,
      expect.any(Object)
    );
    expect(mockExecFileSync).toHaveBeenCalledWith(
      "git",
      ["-C", "/repos/test-repo", "remote", "get-url", "origin"],
      expect.any(Object)
    );
  });

  it("scopeDir + null projectId: falls back to per-payload workspace lookup for Cursor transcripts", async () => {
    const cursorToken = "aixle_cursor_scoped_token";
    mockExecFileSync.mockImplementation((cmd: unknown, args?: readonly unknown[]) => {
      if (
        cmd === "git" &&
        Array.isArray(args) &&
        args[0] === "-C" &&
        args[1] === "/repos/cursor-repo" &&
        args[2] === "remote" &&
        args[3] === "get-url"
      ) {
        return "git@github.com:org/cursor-repo.git\n";
      }
      throw new Error("not a git repo");
    });
    mocks.lookupProjectByRemote.mockResolvedValue({
      project_id: "cursor-recovered-project",
      name: "Cursor Repo",
    });
    mocks.readCursorTranscriptSessions.mockResolvedValue([
      {
        sessionId: "cursor-sess-1",
        turnId: "cursor-sess-1:1",
        filePath: "/tmp/cursor-sess-1.jsonl",
        fileSize: 200,
        workspacePath: "/repos/cursor-repo",
        composerName: "Test composer",
        occurredAt: "2026-05-20T09:10:00.000Z",
        promptText: "in scope",
        assistantText: "ok",
        tokensIn: 5,
        tokensOut: 3,
        riskLevel: "low",
        riskScore: 0,
        riskCategories: [],
      },
    ]);
    mocks.mapCursorTranscriptTurn.mockReturnValue({
      tool_name: "cursor",
      event_type: "chat",
      model: "unknown",
      tokens_in: 5,
      tokens_out: 3,
      cost_usd: 0.05,
      occurred_at: "2026-05-20T09:10:00.000Z",
      metadata: {
        session_id: "cursor-sess-1:1",
        cursor_session_id: "cursor-sess-1",
        workspace: "/repos/cursor-repo",
        cost_model: "estimated_transcript_text",
        scannable: true,
        risk_level: "low",
        transcript_source: "agent_transcript",
      },
    });

    await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      projectIdSource: "none",
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
      scopeDir: "/repos/cursor-repo",
    });

    expect(mocks.postEvent).toHaveBeenCalledTimes(1);
    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({ project_id: "cursor-recovered-project" }),
      host,
      cursorToken,
      expect.any(Object)
    );
    expect(mockExecFileSync).toHaveBeenCalledWith(
      "git",
      ["-C", "/repos/cursor-repo", "remote", "get-url", "origin"],
      expect.any(Object)
    );
  });

  it("skips Claude noise turns returned by parseTranscriptFile and does not POST them", async () => {
    const token = "aixle_noise_token";
    mocks.findTranscriptFiles.mockReturnValue(["/transcripts/noise.jsonl"]);
    const noiseTurn = {
      sessionId: "sess-noise",
      turnId: "sess-noise:1",
      filePath: "/transcripts/noise.jsonl",
      fileSize: 50,
      cwd: "/repos/test",
      model: null,
      tokensIn: 0,
      tokensOut: 0,
      cacheWriteTokens: 0,
      cacheReadTokens: 0,
      occurredAt: "2026-06-01T10:00:00.000Z",
      promptText: "<local-command-caveat>Caveat text</local-command-caveat>",
      assistantText: "",
      riskLevel: "low" as const,
      riskScore: 0,
      riskCategories: [] as string[],
    };
    const realTurn = {
      sessionId: "sess-real",
      turnId: "sess-real:1",
      filePath: "/transcripts/noise.jsonl",
      fileSize: 50,
      cwd: "/repos/test",
      model: "claude-sonnet-4-6",
      tokensIn: 20,
      tokensOut: 8,
      cacheWriteTokens: 0,
      cacheReadTokens: 0,
      occurredAt: "2026-06-01T10:01:00.000Z",
      promptText: "Real question",
      assistantText: "Real answer",
      riskLevel: "low" as const,
      riskScore: 0,
      riskCategories: [] as string[],
    };
    mocks.parseTranscriptFile.mockResolvedValueOnce([noiseTurn, realTurn]);
    // Noise predicate: true only for the noise turn (identified by sessionId)
    mocks.isClaudeNoiseTranscriptTurn.mockImplementation(
      (turn: { sessionId: string }) => turn.sessionId === "sess-noise"
    );
    mocks.mapClaudeTranscriptTurn.mockImplementation((turn) => ([{
      tool_name: "claude_code",
      event_type: "chat",
      occurred_at: turn.occurredAt,
      cost_usd: null,
      metadata: {
        session_id: turn.turnId,
        claude_session_id: turn.sessionId,
        transcript_source: "claude_jsonl",
        model: turn.model,
        base_input_tokens: turn.tokensIn,
        output_tokens: turn.tokensOut,
        cache_write_tokens: 0,
        cache_read_tokens: 0,
        risk_level: "low",
        risk_categories: [],
        risk_score: 0,
        scannable: true as const,
      },
    }]));
    mocks.postEvent.mockResolvedValue(true);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { claude_code: token } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["claude_code"],
    });

    expect(result.skipped).toBeGreaterThanOrEqual(1);
    expect(result.sent).toBe(1);
    // Only the real turn should have been POSTed
    expect(mocks.postEvent).toHaveBeenCalledTimes(1);
    expect(mocks.postEvent).toHaveBeenCalledWith(
      expect.objectContaining({ metadata: expect.objectContaining({ session_id: "sess-real:1" }) }),
      host,
      token,
      expect.any(Object)
    );

    // Restore mock to default stub
    mocks.isClaudeNoiseTranscriptTurn.mockImplementation(() => false);
  });
});

describe("filterRecentCommitsByHashDedup", () => {
  it("drops payloads whose commit_hash is in the seen set", () => {
    const payloads = [
      {
        metadata: { commit_hash: "deadbeef" },
      },
      {
        metadata: { commit_hash: "cafebabe" },
      },
    ] as Parameters<typeof filterRecentCommitsByHashDedup>[0];

    const filtered = filterRecentCommitsByHashDedup(payloads, ["deadbeef"]);
    expect(filtered).toHaveLength(1);
    expect(filtered[0]?.metadata.commit_hash).toBe("cafebabe");
  });

  it("passes through payloads with undefined commit_hash even when seen set contains empty string", () => {
    const payloads = [
      { metadata: {} },
      { metadata: { commit_hash: "cafebabe" } },
    ] as Parameters<typeof filterRecentCommitsByHashDedup>[0];

    // "" in the seen set must not match a payload with no commit_hash
    const filtered = filterRecentCommitsByHashDedup(payloads, ["", "deadbeef"]);
    expect(filtered).toHaveLength(2);
    expect(filtered[1]?.metadata.commit_hash).toBe("cafebabe");
  });

  it("passes all payloads through when seen list is empty", () => {
    const payloads = [
      { metadata: { commit_hash: "abc" } },
    ] as Parameters<typeof filterRecentCommitsByHashDedup>[0];

    expect(filterRecentCommitsByHashDedup(payloads, [])).toHaveLength(1);
    expect(filterRecentCommitsByHashDedup(payloads, undefined)).toHaveLength(1);
  });
});

describe("lastRecentCommitHashes partial batch failure guard", () => {
  let appDir: string;
  const host = "http://localhost:3000";
  const cursorToken = "aixle_cursor_token";

  function makeCommitPayload(hash: string, occurredAt: string) {
    return {
      tool_name: "cursor" as const,
      event_type: "commit" as const,
      model: "unknown",
      tokens_in: 1,
      tokens_out: 1,
      cost_usd: 0.01,
      occurred_at: occurredAt,
      metadata: {
        cursor_session_id: null,
        workspace: "/tmp/state.vscdb",
        cost_model: "estimated_line_count" as const,
        scannable: false as const,
        risk_level: "none" as const,
        source: "recent_commit",
        commit_hash: hash,
      },
    };
  }

  beforeEach(() => {
    appDir = mkdtempSync(join(tmpdir(), "aixle-insights-partial-"));
    process.env.AIXLE_INSIGHTS_HOME = appDir;
    mkdirSync(appDir, { recursive: true });
    vi.clearAllMocks();
    mockExecFileSync.mockImplementation(() => { throw new Error("not a git repo"); });
    mocks.findTranscriptFiles.mockReturnValue([]);
    mocks.parseTranscriptFile.mockResolvedValue([]);
    mocks.mapClaudeTranscriptTurn.mockReturnValue([]);
    mocks.lookupProjectByRemote.mockResolvedValue("not-found");
    mocks.enrichCommitProjectAttribution.mockResolvedValue(undefined);
    mocks.readCursorEvents.mockReturnValue([]);
    mocks.readDailyStats.mockReturnValue({ raw: [], deduped: [] });
    mocks.readRecentCommitSnapshots.mockReturnValue([]);
    mocks.readCursorTranscriptSessions.mockResolvedValue([]);
    mocks.mapCursorEvent.mockReturnValue(null);
    mocks.mapCursorTranscriptTurn.mockReturnValue(null);
    mocks.mapDailyStats.mockReturnValue([]);
    mocks.mapRecentCommit.mockReturnValue(null);
    mocks.readCursorActiveModel.mockReturnValue({ model: null, source: "unresolved" });
    mocks.postEvent.mockResolvedValue(true);
  });

  afterEach(() => {
    vi.restoreAllMocks();
    delete process.env.AIXLE_INSIGHTS_HOME;
    resetBackoffStateForTests();
  });

  it("does not persist lastRecentCommitHashes when batch partially fails", async () => {
    mocks.readRecentCommitSnapshots.mockReturnValue([
      { dbPath: "/tmp/state.vscdb", value: { timestamp: 1716215400000, commitHash: "aaa", linesAdded: 1, linesDeleted: 0 } },
      { dbPath: "/tmp/state.vscdb", value: { timestamp: 1716215401000, commitHash: "bbb", linesAdded: 1, linesDeleted: 0 } },
    ]);
    mocks.mapRecentCommit
      .mockReturnValueOnce(makeCommitPayload("aaa", "2026-05-20T14:30:00.000Z"))
      .mockReturnValueOnce(makeCommitPayload("bbb", "2026-05-20T14:31:00.000Z"));

    // First commit succeeds, second fails — partial batch
    mocks.postEvent
      .mockResolvedValueOnce(true)
      .mockResolvedValueOnce(false);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(1);
    expect(result.failed).toBe(1);

    const state = readState(appDir, host, cursorToken);
    // Hashes must NOT be persisted — the failed commit (bbb) must remain retryable
    expect(state.lastRecentCommitHashes).toBeUndefined();
  });

  it("persists lastRecentCommitHashes only when the entire batch succeeds", async () => {
    mocks.readRecentCommitSnapshots.mockReturnValue([
      { dbPath: "/tmp/state.vscdb", value: { timestamp: 1716215400000, commitHash: "aaa", linesAdded: 1, linesDeleted: 0 } },
      { dbPath: "/tmp/state.vscdb", value: { timestamp: 1716215401000, commitHash: "bbb", linesAdded: 1, linesDeleted: 0 } },
    ]);
    mocks.mapRecentCommit
      .mockReturnValueOnce(makeCommitPayload("aaa", "2026-05-20T14:30:00.000Z"))
      .mockReturnValueOnce(makeCommitPayload("bbb", "2026-05-20T14:31:00.000Z"));

    mocks.postEvent.mockResolvedValue(true);

    const result = await syncTelemetryTools({
      credentials: { host, accounts: { cursor: cursorToken } },
      dryRun: false,
      verbose: false,
      projectId: null,
      pricing: DEFAULT_PRICING,
      appDir,
      tools: ["cursor"],
    });

    expect(result.sent).toBe(2);
    expect(result.failed).toBe(0);

    const state = readState(appDir, host, cursorToken);
    expect(state.lastRecentCommitHashes).toEqual(["aaa", "bbb"]);
  });
});
