import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import { ConnectorRejectionPanel } from "./ConnectorRejectionPanel";
import type { ConnectorRejection } from "@/lib/types";

const at = new Date(Date.now() - 60_000).toISOString();

function rejection(reason: string, count = 2): ConnectorRejection {
  return { lastRejectedAt: at, count, reason } as ConnectorRejection;
}

describe("ConnectorRejectionPanel", () => {
  it("maps a known code to its title and hint", () => {
    render(<ConnectorRejectionPanel rejection={rejection("rotated_token")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("Events rejected: A client is sending a rotated token");
    expect(screen.getByRole("alert")).toHaveTextContent("Copy the current token");
  });

  it("shows the literal reason of a Flow chunk refusal", () => {
    render(<ConnectorRejectionPanel rejection={rejection("chunk_rejected: service.name must be aixle-flow")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("A chunk was refused");
    expect(screen.getByRole("alert")).toHaveTextContent("service.name must be aixle-flow");
  });

  it("explains payload_too_large and rate_limited", () => {
    const { unmount } = render(<ConnectorRejectionPanel rejection={rejection("payload_too_large")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("A chunk was too large");
    unmount();
    render(<ConnectorRejectionPanel rejection={rejection("rate_limited")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("Rate limit reached");
  });

  it("explains the Aixle Flow record-level and async reasons", () => {
    const { unmount } = render(
      <ConnectorRejectionPanel rejection={rejection("records_rejected: aixle_flow.record.id missing")} />,
    );
    expect(screen.getByRole("alert")).toHaveTextContent("Some records were refused");
    expect(screen.getByRole("alert")).toHaveTextContent("aixle_flow.record.id missing");
    unmount();

    const second = render(
      <ConnectorRejectionPanel rejection={rejection("records_dropped_async: ActiveRecord::RangeError")} />,
    );
    expect(screen.getByRole("alert")).toHaveTextContent("Some queued records could not be stored");
    expect(screen.getByRole("alert")).toHaveTextContent("ActiveRecord::RangeError");
    second.unmount();

    render(<ConnectorRejectionPanel rejection={rejection("ingest_backlog")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("The ingest queue is full");
    expect(screen.getByRole("alert")).toHaveTextContent("INSIGHTS_RESEND=true");
  });

  it("does not throw on an unknown reason and shows the raw text", () => {
    render(<ConnectorRejectionPanel rejection={rejection("something_new")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("Request rejected: something_new");
  });

  it("does not treat object prototype keys as known reasons", () => {
    render(<ConnectorRejectionPanel rejection={rejection("constructor")} />);
    expect(screen.getByRole("alert")).toHaveTextContent("Request rejected: constructor");
  });

  it("reads singular for one rejection and plural otherwise", () => {
    const { unmount } = render(<ConnectorRejectionPanel rejection={rejection("rate_limited", 1)} />);
    expect(screen.getByRole("alert")).toHaveTextContent("1 rejected request ·");
    unmount();
    render(<ConnectorRejectionPanel rejection={rejection("rate_limited", 3)} />);
    expect(screen.getByRole("alert")).toHaveTextContent("3 rejected requests");
  });
});
