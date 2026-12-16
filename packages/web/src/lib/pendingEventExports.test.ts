import { describe, it, expect, beforeEach, vi } from "vitest";
import {
  addPendingEventExport,
  getPendingEventExports,
  removePendingEventExport,
} from "./pendingEventExports";

describe("pendingEventExports", () => {
  beforeEach(() => {
    localStorage.clear();
    vi.useRealTimers();
  });

  it("stores and removes entries per organization", () => {
    addPendingEventExport("org-1", { jobId: "j1", filename: "a.csv" });
    addPendingEventExport("org-2", { jobId: "j2", filename: "b.csv" });

    expect(getPendingEventExports("org-1").map((e) => e.jobId)).toEqual(["j1"]);
    removePendingEventExport("org-1", "j1");
    expect(getPendingEventExports("org-1")).toEqual([]);
    expect(getPendingEventExports("org-2")).toHaveLength(1);
  });

  it("does not duplicate the same job id", () => {
    addPendingEventExport("org-1", { jobId: "j1", filename: "a.csv" });
    addPendingEventExport("org-1", { jobId: "j1", filename: "a.csv" });
    expect(getPendingEventExports("org-1")).toHaveLength(1);
  });

  it("drops entries older than 24 hours", () => {
    vi.useFakeTimers();
    addPendingEventExport("org-1", { jobId: "j1", filename: "a.csv" });
    vi.advanceTimersByTime(24 * 60 * 60 * 1000 + 1);
    expect(getPendingEventExports("org-1")).toEqual([]);
  });

  it("ignores corrupt storage", () => {
    localStorage.setItem("pending_event_exports:org-1", "{not json");
    expect(getPendingEventExports("org-1")).toEqual([]);
  });
});
