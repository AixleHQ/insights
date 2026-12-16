import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";

vi.mock("./auth", () => ({
  getAccessToken: vi.fn().mockResolvedValue("token"),
  silentRenew: vi.fn(),
}));

import { downloadQueuedEventExport } from "./api";

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const fastPoll = { intervalMs: 0, timeoutMs: 1_000 };

describe("downloadQueuedEventExport", () => {
  const fetchMock = vi.fn();

  beforeEach(() => {
    fetchMock.mockReset();
    vi.stubGlobal("fetch", fetchMock);
    URL.createObjectURL = vi.fn(() => "blob:mock");
    URL.revokeObjectURL = vi.fn();
    vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {});
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("polls until the job is complete, then downloads the CSV", async () => {
    fetchMock
      .mockResolvedValueOnce(jsonResponse({ job_id: "j1", status: "pending" }))
      .mockResolvedValueOnce(jsonResponse({ job_id: "j1", status: "complete" }))
      .mockResolvedValueOnce(new Response("a,b\n1,2", { status: 200 }));

    await downloadQueuedEventExport("org-1", "j1", "events.csv", fastPoll);

    const urls = fetchMock.mock.calls.map(([url]) => String(url));
    expect(urls[0]).toMatch(/\/organizations\/org-1\/event_export_jobs\/j1$/);
    expect(urls[2]).toMatch(/\/organizations\/org-1\/event_export_jobs\/j1\/download$/);
    expect(HTMLAnchorElement.prototype.click).toHaveBeenCalledTimes(1);
  });

  it("throws when the job failed", async () => {
    fetchMock.mockResolvedValueOnce(jsonResponse({ job_id: "j1", status: "failed" }));

    await expect(downloadQueuedEventExport("org-1", "j1", "events.csv", fastPoll)).rejects.toThrow(
      "Export failed",
    );
    expect(HTMLAnchorElement.prototype.click).not.toHaveBeenCalled();
  });

  it("throws when the job expired (not_found)", async () => {
    fetchMock.mockResolvedValueOnce(jsonResponse({ job_id: "j1", status: "not_found" }));

    await expect(downloadQueuedEventExport("org-1", "j1", "events.csv", fastPoll)).rejects.toThrow(
      "Export expired",
    );
  });

  it("times out if the job never completes", async () => {
    fetchMock.mockImplementation(async () => jsonResponse({ job_id: "j1", status: "pending" }));

    await expect(
      downloadQueuedEventExport("org-1", "j1", "events.csv", { intervalMs: 5, timeoutMs: 30 }),
    ).rejects.toThrow("Export timed out");
  });
});
