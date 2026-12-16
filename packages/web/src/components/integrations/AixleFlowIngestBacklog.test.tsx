import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import { AixleFlowIngestBacklog } from "./AixleFlowIngestBacklog";
import { hasIngestBacklog } from "@/lib/ingestBacklog";
import type { IngestBacklog } from "@/lib/types";

function backlog(overrides: Partial<IngestBacklog> = {}): IngestBacklog {
  return {
    pendingRecords: 0,
    pendingBatches: 0,
    oldestPendingAt: null,
    failedBatches: 0,
    lastError: null,
    ...overrides,
  };
}

describe("AixleFlowIngestBacklog", () => {
  it("renders nothing for an empty or missing backlog", () => {
    const { container, rerender } = render(<AixleFlowIngestBacklog backlog={backlog()} />);
    expect(container).toBeEmptyDOMElement();
    rerender(<AixleFlowIngestBacklog backlog={null} />);
    expect(container).toBeEmptyDOMElement();
    expect(hasIngestBacklog(undefined)).toBe(false);
  });

  it("shows queued records and batches with formatted counts and the oldest age", () => {
    const oldest = new Date(Date.now() - 12 * 60_000).toISOString();
    render(<AixleFlowIngestBacklog backlog={backlog({ pendingRecords: 12_345, pendingBatches: 13, oldestPendingAt: oldest })} />);

    const status = screen.getByRole("status");
    expect(status).toHaveTextContent("Queued: 12,345 records in 13 batches · oldest 12 minutes ago");
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("reads singular for one record and one batch", () => {
    render(<AixleFlowIngestBacklog backlog={backlog({ pendingRecords: 1, pendingBatches: 1 })} />);
    expect(screen.getByRole("status")).toHaveTextContent("Queued: 1 record in 1 batch");
  });

  it("warns about failed batches with the last error class", () => {
    render(<AixleFlowIngestBacklog backlog={backlog({ failedBatches: 2, lastError: "PG::ConnectionBad" })} />);

    const alert = screen.getByRole("alert");
    expect(alert).toHaveTextContent("2 batches failed after every retry");
    expect(alert).toHaveTextContent("Kept 7 days for a manual retry · last error PG::ConnectionBad");
    expect(screen.queryByRole("status")).not.toBeInTheDocument();
  });
});
