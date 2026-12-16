import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";
import { toolStatus, SENDING_THRESHOLD_MS } from "./tool-status";

const NOW = Date.parse("2026-11-11T12:00:00.000Z");
const ago = (ms: number) => new Date(NOW - ms).toISOString();

describe("toolStatus", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(NOW);
  });
  afterEach(() => vi.useRealTimers());

  it("is Not set up without events or an account row", () => {
    expect(toolStatus(null, null, NOW)).toEqual({ kind: "not_set_up", label: "Not set up" });
  });

  it("is Waiting for first event with an account row and no events", () => {
    expect(toolStatus(null, "active", NOW).label).toBe("Waiting for first event");
  });

  it("is Sending at the threshold and for future-dated events", () => {
    expect(toolStatus(ago(SENDING_THRESHOLD_MS), null, NOW).kind).toBe("sending");
    expect(toolStatus(ago(-60_000), null, NOW).kind).toBe("sending");
  });

  it("switches to a relative label just past the threshold", () => {
    const r = toolStatus(ago(SENDING_THRESHOLD_MS + 60_000), "active", NOW);
    expect(r.kind).toBe("last_event");
    expect(r.label).toMatch(/^Last event \d+ minutes? ago$/);
  });

  it("uses days for events older than a day, never minutes", () => {
    expect(toolStatus(ago(24 * 60 * 60_000 * 2), null, NOW).label).toBe("Last event 2 days ago");
  });

  it("treats an unparseable timestamp as no events", () => {
    expect(toolStatus("garbage", null, NOW).kind).toBe("not_set_up");
  });
});
