import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, waitFor, within } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { AixleFlowConnectionsPanel } from "./AixleFlowConnectionsPanel";
import { ApiError } from "@/lib/api";
import type { Connector } from "@/lib/types";

const apiGet = vi.hoisted(() => vi.fn());
const apiDelete = vi.hoisted(() => vi.fn());
const mockToast = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }));

vi.mock("sonner", () => ({ toast: mockToast }));

vi.mock("@/lib/api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/api")>()),
  api: { get: apiGet, post: vi.fn(), delete: apiDelete },
}));

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: { id: "org-1", name: "Org", slug: "org" } }),
}));

function connector(overrides: Partial<Connector> & { id: string }, flow: Partial<NonNullable<Connector["aixleFlow"]>> = {}): Connector {
  return {
    connectorType: "aixle_flow",
    isActive: true,
    status: "connected",
    scope: "org",
    aixleFlow: {
      companyId: `company-${overrides.id}`,
      companyName: `Company ${overrides.id}`,
      deploymentId: "dep-12345678-aaaa",
      connectedAt: "2026-11-01T10:00:00Z",
      lastSeenAt: "2026-11-01T10:00:00Z",
      lastRotatedAt: "2026-11-02T10:00:00Z",
      ...flow,
    },
    ...overrides,
  };
}

describe("AixleFlowConnectionsPanel", () => {
  const onConnect = vi.fn();

  beforeEach(() => {
    vi.clearAllMocks();
    apiGet.mockResolvedValue({ data: [] });
    apiDelete.mockResolvedValue(undefined);
  });

  it("renders company, deployment (shortened id fallback), and dates for a connected row", async () => {
    apiGet.mockResolvedValue({ data: [connector({ id: "a" })] });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Company a")).toBeInTheDocument();
    expect(screen.getByText("dep-1234")).toBeInTheDocument();
    expect(screen.getAllByText("Nov 1, 2026").length).toBeGreaterThan(0);
    expect(screen.getByText("Nov 2, 2026")).toBeInTheDocument();
  });

  it("shows the rejection count and last reason under a refused connection, even after a later event", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector(
          {
            id: "a",
            rejection: {
              count: 3,
              reason: "chunk_rejected: service.name must be aixle-flow",
              lastRejectedAt: "2026-11-01T10:00:00Z",
            },
          },
          { lastSeenAt: "2026-11-02T10:00:00Z" },
        ),
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    const alert = await screen.findByRole("alert");
    expect(alert).toHaveTextContent("3 rejected requests");
    expect(alert).toHaveTextContent("service.name must be aixle-flow");
  });

  it("shows the ingest backlog under a connection, with or without a rejection", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector({
          id: "a",
          ingestBacklog: { pendingRecords: 1200, pendingBatches: 2, oldestPendingAt: null, failedBatches: 1, lastError: "PG::ConnectionBad" },
        }),
        connector({
          id: "b",
          ingestBacklog: { pendingRecords: 0, pendingBatches: 0, oldestPendingAt: null, failedBatches: 0, lastError: null },
        }),
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);

    expect(await screen.findByRole("status")).toHaveTextContent("Queued: 1,200 records in 2 batches");
    expect(screen.getByRole("alert")).toHaveTextContent("1 batch failed after every retry");
    // An empty backlog adds no row: only connection "a" has a detail row.
    expect(screen.getAllByRole("status")).toHaveLength(1);
  });

  it("reads '1 rejected request' for a single refusal and does not crash on an unknown reason", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector({ id: "a", rejection: { count: 1, reason: "payload_too_large", lastRejectedAt: "2026-11-01T10:00:00Z" } }),
        connector({
          id: "b",
          rejection: { count: 2, reason: "brand_new_code" as never, lastRejectedAt: "2026-11-01T10:00:00Z" },
        }),
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    const alerts = await screen.findAllByRole("alert");
    expect(alerts[0]).toHaveTextContent("1 rejected request ·");
    expect(alerts[1]).toHaveTextContent("Request rejected: brand_new_code");
  });

  it("shows records Insights skipped under the connection, without a rejection (FLOW-358)", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector({
          id: "a",
          skipped: { count: 4, reason: "unsupported_runtime: copilot_cli", lastSkippedAt: "2026-12-06T10:00:00Z" },
        }),
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Records from a runtime Insights does not read yet")).toBeInTheDocument();
    expect(screen.getByText(/4 records not stored · copilot_cli/)).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("shows no rejection alert for a connection that was never refused", async () => {
    apiGet.mockResolvedValue({ data: [connector({ id: "a" }), connector({ id: "b", rejection: null })] });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Company a")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    expect(screen.queryByText(/rejected request/)).not.toBeInTheDocument();
  });

  it("shows the deployment name and kind when the API provides them", async () => {
    apiGet.mockResolvedValue({
      data: [connector({ id: "a" }, { deploymentName: "Acme prod", deploymentKind: "self_hosted" })],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Acme prod (Self-hosted)")).toBeInTheDocument();
  });

  it("never renders a disconnected row or a non-Flow connector", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector({ id: "live" }),
        connector({ id: "gone", status: "disconnected" }),
        { id: "gl", connectorType: "gitlab", status: "connected", isActive: true, scope: "project" },
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Company live")).toBeInTheDocument();
    expect(screen.queryByText("Company gone")).not.toBeInTheDocument();
    expect(screen.getAllByRole("row")).toHaveLength(2); // header + one row
  });

  it("shows one row when a company reconnected (old row disconnected, new connected)", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector({ id: "old", status: "disconnected" }, { companyId: "co-1", companyName: "Same Co" }),
        connector({ id: "new" }, { companyId: "co-1", companyName: "Same Co" }),
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Same Co")).toBeInTheDocument();
    expect(screen.getAllByRole("row")).toHaveLength(2);
  });

  it("de-duplicates two connected rows of the same company, newest wins", async () => {
    apiGet.mockResolvedValue({
      data: [
        connector({ id: "older" }, { companyId: "co-1", companyName: "Older Name", connectedAt: "2026-10-01T00:00:00Z" }),
        connector({ id: "newer" }, { companyId: "co-1", companyName: "Newer Name", connectedAt: "2026-11-01T00:00:00Z" }),
      ],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("Newer Name")).toBeInTheDocument();
    expect(screen.queryByText("Older Name")).not.toBeInTheDocument();
  });

  it('shows "Never" and "—" for null lastSeenAt / lastRotatedAt, never "Invalid Date"', async () => {
    apiGet.mockResolvedValue({
      data: [connector({ id: "a" }, { lastSeenAt: null, lastRotatedAt: null })],
    });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    const row = (await screen.findByText("Company a")).closest("tr") as HTMLElement;
    expect(within(row).getByText("Never")).toBeInTheDocument();
    expect(within(row).getByText("—")).toBeInTheDocument();
    expect(row).not.toHaveTextContent("Invalid Date");
  });

  it("shows an empty state with Connect when nothing is connected", async () => {
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    expect(await screen.findByText("No Aixle Flow companies connected")).toBeInTheDocument();
    await userEvent.click(screen.getAllByRole("button", { name: "Connect" })[0]);
    expect(onConnect).toHaveBeenCalled();
  });

  it("revoke: confirm calls DELETE and the row leaves the list after refetch", async () => {
    apiGet
      .mockResolvedValueOnce({ data: [connector({ id: "a" })] })
      .mockResolvedValue({ data: [connector({ id: "a", status: "disconnected" })] });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    await screen.findByText("Company a");
    await userEvent.click(screen.getByRole("button", { name: "Revoke Company a" }));
    const dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: "Revoke" }));
    await waitFor(() =>
      expect(apiDelete).toHaveBeenCalledWith("/organizations/org-1/connectors/a"),
    );
    await waitFor(() => expect(screen.queryByText("Company a")).not.toBeInTheDocument());
    expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
  });

  it("cancel does not call DELETE", async () => {
    apiGet.mockResolvedValue({ data: [connector({ id: "a" })] });
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    await screen.findByText("Company a");
    await userEvent.click(screen.getByRole("button", { name: "Revoke Company a" }));
    await userEvent.click(within(await screen.findByRole("alertdialog")).getByRole("button", { name: "Cancel" }));
    expect(apiDelete).not.toHaveBeenCalled();
  });

  it.each([404, 422])(
    "revoke of an already-disconnected row (%i) refetches, drops the row and closes the dialog",
    async (status) => {
      apiGet
        .mockResolvedValueOnce({ data: [connector({ id: "a" })] })
        .mockResolvedValue({ data: [] });
      apiDelete.mockRejectedValue(new ApiError("Not found", status));
      render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
      await screen.findByText("Company a");
      await userEvent.click(screen.getByRole("button", { name: "Revoke Company a" }));
      await userEvent.click(within(await screen.findByRole("alertdialog")).getByRole("button", { name: "Revoke" }));
      await waitFor(() => expect(screen.queryByText("Company a")).not.toBeInTheDocument());
      expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
      expect(apiGet).toHaveBeenCalledTimes(2);
    },
  );

  it("revoke failing with a non-stale error shows a toast and keeps the row", async () => {
    apiGet.mockResolvedValue({ data: [connector({ id: "a" })] });
    apiDelete.mockRejectedValue(new ApiError("Server error", 500));
    vi.spyOn(console, "error").mockImplementation(() => {});
    render(<AixleFlowConnectionsPanel onConnect={onConnect} />);
    await screen.findByText("Company a");
    await userEvent.click(screen.getByRole("button", { name: "Revoke Company a" }));
    await userEvent.click(within(await screen.findByRole("alertdialog")).getByRole("button", { name: "Revoke" }));
    await waitFor(() => expect(mockToast.error).toHaveBeenCalledWith("Couldn't revoke the Aixle Flow connection"));
    expect(screen.getByText("Company a")).toBeInTheDocument();
  });
});
