import { describe, it, expect, vi, beforeEach } from "vitest";
import userEvent from "@testing-library/user-event";
import { render, screen, within } from "@/test/utils";
import { UsageByToolPage } from "./UsageByToolPage";

const mockActiveTools = vi.fn();
const mockByProvider = vi.fn();
const mockByModel = vi.fn();

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: { id: "org-1", name: "Acme" } }),
}));

vi.mock("@/hooks/useApi", () => ({
  useActiveTools: (...a: unknown[]) => mockActiveTools(...a),
  useBillingByProvider: (...a: unknown[]) => mockByProvider(...a),
  useBillingByModel: (...a: unknown[]) => mockByModel(...a),
}));

vi.mock("@/components/dashboard/WeeklyToolUsageChart", () => ({
  WeeklyToolUsageChart: (props: { groupBy?: string; hideHeader?: boolean }) => (
    <div data-testid="usage-chart" data-group-by={props.groupBy} data-hide-header={String(!!props.hideHeader)} />
  ),
}));

vi.mock("./ChartFilterBar", () => ({
  ChartFilterBar: () => <div />,
}));

const loaded = <T,>(data: T) => ({ data, isLoading: false, isError: false, refetch: vi.fn() });

function setupLoaded() {
  mockActiveTools.mockReturnValue(
    loaded({ tools: [{ tool_name: "claude_code", total_events: 1200, total_cost_usd: 5, active_users: 2 }] })
  );
  mockByProvider.mockReturnValue(
    loaded({
      data: [
        { provider: "bedrock_api", cost_usd: 17.45, billed_cost_usd: 17.45, usage_cost_usd: 161.51, tokens_in: 5_000_000, tokens_out: 1_000_000, billing_models: ["metered"] },
        { provider: "cursor", cost_usd: 4.38, billed_cost_usd: 4.38, tokens_in: 0, tokens_out: 0, billing_models: ["seat"] },
      ],
    })
  );
  mockByModel.mockReturnValue(
    loaded({
      data: [
        { model: "claude-opus-4", cost_usd: 98.2, billed_cost_usd: 98.2, usage_cost_usd: 136.2, tokens_in: 5_000_000, tokens_out: 600_000 },
        { model: "claude-sonnet-4", cost_usd: 124.3, billed_cost_usd: 124.3, usage_cost_usd: 84.5, tokens_in: 12_000_000, tokens_out: 400_000 },
      ],
    })
  );
}

function renderAt(search = "") {
  window.history.pushState({}, "", `/dashboard/usage-by-tool${search}`);
  return render(<UsageByToolPage />);
}

describe("UsageByToolPage (Figma Usage Breakdown)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    setupLoaded();
  });

  it("renders the Tool view: page title, header-less chart and the Spend by tool table", () => {
    renderAt();
    expect(screen.getByRole("heading", { name: "Usage by tool" })).toBeInTheDocument();
    expect(screen.getByText("1,200 Events · All time")).toBeInTheDocument();
    expect(screen.getByTestId("usage-chart")).toHaveAttribute("data-hide-header", "true");
    expect(screen.getByText("Spend by tool")).toBeInTheDocument();

    const rows = screen.getAllByRole("row").slice(1);
    // Sorted by billed spend; billing model is plain text from the invoice rows.
    expect(within(rows[0]).getByText("Amazon Bedrock")).toBeInTheDocument();
    expect(within(rows[0]).getByText("6.0M")).toBeInTheDocument();
    expect(within(rows[0]).getByText("Metered")).toBeInTheDocument();
    expect(within(rows[1]).getByText("Seat")).toBeInTheDocument();
  });

  it("switches title, chart grouping and table when Model is selected", async () => {
    const user = userEvent.setup();
    renderAt();
    await user.click(screen.getByRole("tab", { name: "Model" }));

    expect(screen.getByRole("heading", { name: "Usage by model" })).toBeInTheDocument();
    expect(screen.getByTestId("usage-chart")).toHaveAttribute("data-group-by", "model");
    expect(screen.getByText("Spend by Model")).toBeInTheDocument();
    expect(screen.getByText(/Fixed plans are excluded/)).toBeInTheDocument();

    // Billed desc by default; Difference = (AI usage − billed) / billed.
    let rows = screen.getAllByRole("row").slice(1);
    expect(within(rows[0]).getByText("Claude Sonnet 4")).toBeInTheDocument();
    expect(within(rows[0]).getByText("-32%")).toBeInTheDocument();
    expect(within(rows[1]).getByText("+39%")).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: /billed/i }));
    rows = screen.getAllByRole("row").slice(1);
    expect(within(rows[0]).getByText("Claude Opus 4")).toBeInTheDocument();
  });

  it("shows loading rows while billing data loads", () => {
    mockByProvider.mockReturnValue({ data: undefined, isLoading: true, isError: false, refetch: vi.fn() });
    renderAt();
    expect(screen.queryByText("Amazon Bedrock")).not.toBeInTheDocument();
    expect(screen.queryByText("No provider spend this period")).not.toBeInTheDocument();
  });

  it("shows an error with retry when billing data fails", async () => {
    const refetch = vi.fn();
    mockByProvider.mockReturnValue({ data: undefined, isLoading: false, isError: true, refetch });
    const user = userEvent.setup();
    renderAt();
    expect(screen.getByText("Could not load spend")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: /try again|retry/i }));
    expect(refetch).toHaveBeenCalled();
  });

  it("shows the empty state when there is no spend", () => {
    mockByProvider.mockReturnValue(loaded({ data: [] }));
    renderAt();
    expect(screen.getByText("No provider spend this period")).toBeInTheDocument();
  });
});
