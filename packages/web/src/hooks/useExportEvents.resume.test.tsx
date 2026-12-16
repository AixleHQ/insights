import { describe, it, expect, beforeEach, vi } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";

const mockToast = vi.hoisted(() => ({ loading: vi.fn(), success: vi.fn(), dismiss: vi.fn(), error: vi.fn() }));
vi.mock("sonner", () => ({ toast: mockToast }));

const mockDownloadQueued = vi.fn();
vi.mock("@/lib/api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/api")>()),
  downloadQueuedEventExport: (...args: unknown[]) => mockDownloadQueued(...args),
}));

import { useExportEvents } from "./useApi";
import { addPendingEventExport, getPendingEventExports } from "@/lib/pendingEventExports";

const handlers = () => ({ onQueued: vi.fn(), onError: vi.fn(), onSettled: vi.fn() });

describe("useExportEvents — resuming queued exports", () => {
  beforeEach(() => {
    localStorage.clear();
    mockDownloadQueued.mockReset();
    Object.values(mockToast).forEach((fn) => fn.mockReset());
  });

  it("resumes a pending export on mount, downloads it and clears the entry", async () => {
    addPendingEventExport("org-1", { jobId: "j1", filename: "events.csv" });
    mockDownloadQueued.mockResolvedValue(undefined);
    const h = handlers();

    renderHook(() => useExportEvents("org-1", h));

    await waitFor(() => expect(h.onSettled).toHaveBeenCalled());
    expect(mockDownloadQueued).toHaveBeenCalledWith("org-1", "j1", "events.csv");
    expect(h.onQueued).toHaveBeenCalled();
    expect(h.onError).not.toHaveBeenCalled();
    expect(getPendingEventExports("org-1")).toEqual([]);
    expect(mockToast.loading).toHaveBeenCalledWith("Preparing your export…", expect.objectContaining({ id: "j1" }));
    expect(mockToast.success).toHaveBeenCalledWith("Export downloaded", expect.objectContaining({ id: "j1" }));
  });

  it("reports an error and drops the entry when the resumed job failed", async () => {
    addPendingEventExport("org-1", { jobId: "j2", filename: "events.csv" });
    mockDownloadQueued.mockRejectedValue(new Error("Export failed"));
    const h = handlers();

    renderHook(() => useExportEvents("org-1", h));

    await waitFor(() => expect(h.onError).toHaveBeenCalled());
    expect(mockToast.dismiss).toHaveBeenCalledWith("j2");
    expect(getPendingEventExports("org-1")).toEqual([]);
  });

  it("does nothing when there are no pending exports", () => {
    const h = handlers();
    renderHook(() => useExportEvents("org-1", h));
    expect(mockDownloadQueued).not.toHaveBeenCalled();
    expect(h.onQueued).not.toHaveBeenCalled();
  });
});
