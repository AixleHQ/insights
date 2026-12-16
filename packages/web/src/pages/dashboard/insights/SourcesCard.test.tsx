import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { SourcesCard } from "./SourcesCard";
import type { BillingProviderSlice, Connector, SourceHealth, SourceHealthState } from "@/lib/types";

function connector(overrides: Partial<Connector> & { id: string }): Connector {
  return {
    connectorType: "anthropic",
    isActive: true,
    status: "connected",
    scope: "organization",
    label: overrides.id,
    lastSyncAt: null,
    lastError: null,
    ...overrides,
  } as Connector;
}

function healthRow(connector_id: string, state: SourceHealthState, overrides: Partial<SourceHealth> = {}): SourceHealth {
  return {
    connector_id,
    provider: "anthropic",
    label: connector_id,
    state,
    stale: false,
    last_sync_at: null,
    last_event_at: null,
    last_error: null,
    ...overrides,
  };
}

const minutesAgo = (m: number) => new Date(Date.now() - m * 60_000).toISOString();

describe("SourcesCard health states", () => {
  it("renders each derived state with its label and detail", () => {
    const connectors = [
      connector({ id: "pending", connectorType: "openrouter", status: "testing" }),
      connector({ id: "revoked", connectorType: "openai", status: "error", lastError: "HTTP 401 revoked" }),
      connector({ id: "quiet", connectorType: "anthropic" }),
      connector({ id: "live", connectorType: "gemini" }),
      connector({ id: "broken", connectorType: "github_copilot", status: "error", lastError: "HTTP 500 upstream" }),
    ];
    const health = [
      healthRow("pending", "data_pending"),
      healthRow("revoked", "key_revoked", { last_error: "HTTP 401 revoked" }),
      healthRow("quiet", "no_usage_detected", { last_sync_at: minutesAgo(5) }),
      healthRow("live", "healthy", { last_sync_at: minutesAgo(5), last_event_at: minutesAgo(30) }),
      healthRow("broken", "error", { last_error: "HTTP 500 upstream" }),
    ];

    render(<SourcesCard connectors={connectors} health={health} />);

    expect(screen.getByText("Data pending")).toBeInTheDocument();
    expect(screen.getByText("Key revoked at vendor")).toBeInTheDocument();
    expect(screen.getByText("No usage detected")).toBeInTheDocument();
    expect(screen.getByText("Live")).toBeInTheDocument();
    expect(screen.getByText("Error")).toBeInTheDocument();
    expect(screen.getByText(/no usage in this period/)).toBeInTheDocument();
    expect(screen.getByText(/Synced 5m ago · last event 30m ago/)).toBeInTheDocument();
    expect(screen.getByText("HTTP 401 revoked")).toBeInTheDocument();
    expect(screen.getByText("4 of 5 sources need attention")).toBeInTheDocument();
  });

  it("keeps a generic error as Error, not key revoked", () => {
    render(
      <SourcesCard
        connectors={[connector({ id: "a", status: "error", lastError: "timeout" })]}
        health={[healthRow("a", "error", { last_error: "timeout" })]}
      />,
    );
    expect(screen.getByText("Error")).toBeInTheDocument();
    expect(screen.queryByText("Key revoked at vendor")).not.toBeInTheDocument();
  });

  it("keeps disconnected connectors as Not in use and out of the attention count", () => {
    render(
      <SourcesCard
        connectors={[connector({ id: "off", status: "disconnected" })]}
        health={[healthRow("off", "data_pending")]}
      />,
    );
    expect(screen.getByText("Not in use")).toBeInTheDocument();
    expect(screen.getByText("All 1 sources healthy")).toBeInTheDocument();
  });

  it("falls back to the four-state rendering without health data (e.g. 403)", () => {
    render(
      <SourcesCard
        connectors={[
          connector({ id: "t", connectorType: "openrouter", status: "testing" }),
          connector({ id: "e", status: "error", lastError: "boom" }),
        ]}
      />,
    );
    expect(screen.getByText("Waiting for data")).toBeInTheDocument();
    expect(screen.getByText("Error")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("sanitizes raw HTML error bodies in every error state", () => {
    const html = "HTTP 403 <!DOCTYPE html><html><body>challenge</body></html>";
    render(
      <SourcesCard
        connectors={[connector({ id: "r", status: "error", lastError: html })]}
        health={[healthRow("r", "key_revoked", { last_error: html })]}
      />,
    );
    expect(screen.getByText("HTTP 403 · vendor blocked the request")).toBeInTheDocument();
    expect(screen.queryByText(/DOCTYPE/)).not.toBeInTheDocument();
  });

  it("shows the empty text when there are no sources, and the Integrations link", () => {
    render(<SourcesCard connectors={[]} health={[]} />);
    expect(screen.getByText(/No billing sources connected/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Manage in Integrations" })).toHaveAttribute("href");
  });

  it("documents the state definitions in the help popover", async () => {
    const user = userEvent.setup();
    render(<SourcesCard connectors={[]} />);
    await user.click(screen.getByRole("button", { name: "What do the source states mean?" }));
    expect(await screen.findByText(/no usage events fall in the selected date range/)).toBeInTheDocument();
    expect(screen.getByText("Key revoked at vendor")).toBeInTheDocument();
    expect(screen.getByText("Data pending")).toBeInTheDocument();
  });
});

function seatSlice(overrides: Partial<BillingProviderSlice>): BillingProviderSlice {
  return {
    provider: "anthropic",
    cost_usd: 375,
    billed_cost_usd: 375,
    line_item_count: 1,
    billing_models: ["seat"],
    ...overrides,
  };
}

describe("SourcesCard fixed cost source", () => {
  it("names the invoice as the seat cost source for a provider with a parsed invoice", () => {
    render(
      <SourcesCard
        connectors={[connector({ id: "c1", connectorType: "anthropic" })]}
        providers={[seatSlice({ fixed_cost_source: "invoice" })]}
      />,
    );

    expect(screen.getByText(/seat plan · from invoice/)).toBeInTheDocument();
  });

  it("names the connector as the seat cost source where no invoice was parsed", () => {
    render(
      <SourcesCard
        connectors={[connector({ id: "c2", connectorType: "github_copilot" })]}
        providers={[seatSlice({ provider: "github_copilot", cost_usd: 40, fixed_cost_source: "connector" })]}
      />,
    );

    expect(screen.getByText(/seat plan · from connector/)).toBeInTheDocument();
  });

  it("omits the source when the API does not report one", () => {
    render(
      <SourcesCard
        connectors={[connector({ id: "c1", connectorType: "anthropic" })]}
        providers={[seatSlice({ fixed_cost_source: null })]}
      />,
    );

    expect(screen.getByText(/seat plan$/)).toBeInTheDocument();
  });
});
