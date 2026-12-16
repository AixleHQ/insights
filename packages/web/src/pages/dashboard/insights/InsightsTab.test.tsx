import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { InsightsTab } from "./InsightsTab";
import type { BillingSummary } from "@/lib/types";

let mockIsOwner = true;
vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: { id: "org-1", name: "Acme" }, hasRole: () => mockIsOwner }),
}));

const mockTrend = vi.fn();
const mockByModel = vi.fn();
const mockByProvider = vi.fn();
const mockTokensByProvider = vi.fn();
const mockByUser = vi.fn();
const mockHealth = vi.fn();
const mockByProject = vi.fn();
const mockCommitsByProject = vi.fn();
const mockCommitsByUser = vi.fn();
const mockCostCommitSeries = vi.fn();
const mockOverview = vi.fn();
const mockConnectors = vi.fn();
const mockCoverage = vi.fn();
const mockRiskAlerts = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useBillingTrend: () => mockTrend(),
  useBillingByModel: () => mockByModel(),
  useBillingByProvider: (...args: unknown[]) => mockByProvider(...args),
  useTokensByProvider: (...args: unknown[]) => mockTokensByProvider(...args),
  useBillingByUser: () => mockByUser(),
  useBillingHealth: (...args: unknown[]) => mockHealth(...args),
  useBillingByProject: () => mockByProject(),
  useCommitsByProject: () => mockCommitsByProject(),
  useCommitsByUser: () => mockCommitsByUser(),
  useCostCommitSeries: (...args: unknown[]) => mockCostCommitSeries(...args),
  useOverviewStats: () => mockOverview(),
  useConnectors: (...args: unknown[]) => mockConnectors(...args),
  useBillingCoverageByConnector: (...args: unknown[]) => mockCoverage(...args),
  useOrgRiskAlerts: () => mockRiskAlerts(),
  clientTimezone: "UTC",
}));

function renderTab(props: Partial<React.ComponentProps<typeof InsightsTab>> = {}) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <InsightsTab orgId="org-1" summary={summary} isLoading={false} {...props} />
      </MemoryRouter>
    </QueryClientProvider>
  );
}

const loaded = <T,>(data: T) => ({ data, isLoading: false, isError: false, refetch: vi.fn() });

const summary: BillingSummary = {
  total_cost_usd: 55,
  billed_cost_usd: 45,
  derived_cost_usd: 10,
  unattributed_cost_usd: 5,
  org_level_cost_usd: 40,
  coverage_ratio: 0.91,
  no_project_cost_usd: 3,
  premium_cost_usd: 20,
  premium_pct: 36.4,
  cache_hit_rate: 0.8,
  blended_cost_per_mtok: 3.2,
  by_billing_model: { usage: 15, seat: 40 },
  pool_vs_overage: { pool_cost_usd: 30, overage_cost_usd: 10 },
  unattributed_by_bucket: { __Untracked__: 3, __Pooled__: 2, __Deleted__: 0 },
  mappable_cost_usd: 3,
  unmapped_actor_count: 2,
  seat_waste: { dead_seats: 2, waste_usd: 40 },
  by_token_type: {
    input_uncached: 1000,
    output: 500,
    cache_read: 8000,
    cache_write_5m: 300,
    cache_write_1h: 0,
    other: 0,
  },
} as unknown as BillingSummary;

beforeEach(() => {
  vi.clearAllMocks();
  mockTrend.mockReturnValue(
    loaded({ data: [{ date: "2026-08-18", billed_cost_usd: 40, derived_cost_usd: 10, cost_usd: 50 }] })
  );
  mockByModel.mockReturnValue(
    loaded({ data: [{ model: "claude-sonnet-4", cost_usd: 20, tokens_in: 100, tokens_out: 50 }] })
  );
  mockTokensByProvider.mockReturnValue(
    loaded({
      data: [{ month: "2026-08", providers: { anthropic: 1_500_000 } }],
      totals: { anthropic: 1_500_000 },
      providers: ["anthropic"],
    })
  );
  mockByProvider.mockReturnValue(
    loaded({
      data: [
        {
          provider: "anthropic",
          cost_usd: 1488.7,
          billed_cost_usd: 1488.7,
          usage_cost_usd: 0,
          tokens_in: 3_500_000,
          tokens_out: 18_400_000,
          line_item_count: 12,
          billing_models: ["usage"],
        },
        {
          provider: "cursor",
          cost_usd: 255.48,
          billed_cost_usd: 0,
          usage_cost_usd: 255.48,
          tokens_in: 0,
          tokens_out: 0,
          line_item_count: 1,
          billing_models: ["seat"],
        },
      ],
    })
  );
  mockByUser.mockReturnValue(
    loaded({
      data: [
        {
          user_id: "u-1",
          name: "Ada Lovelace",
          email: "ada@example.com",
          cost_usd: 10,
          billed_cost_usd: 10,
          usage_cost_usd: 0,
          seat_cost_usd: 0,
          tokens_in: 100,
          tokens_out: 50,
          identity_source: "email",
        },
      ],
    })
  );
  mockHealth.mockReturnValue(
    loaded({
      reconciliation: [
        { provider: "anthropic", billed_cost_usd: 100, derived_cost_usd: 80, variance_usd: 20, variance_pct: 20, status: "fail" },
      ],
      anomalies: [],
      checks: [],
    })
  );
  mockByProject.mockReturnValue(
    loaded({ data: [{ project_id: "p-1", name: "Payments API", slug: "payments-api", cost_usd: 18 }] })
  );
  mockCommitsByProject.mockReturnValue(
    loaded({
      data: [{ project_id: "p-1", name: "Payments API", slug: "payments-api", commit_count: 42, last_commit_at: "2026-08-20T10:00:00Z" }],
      no_project_commits: 3,
    })
  );
  mockCommitsByUser.mockReturnValue(
    loaded({
      data: [{ user_id: "u-1", name: "Ada Lovelace", email: "ada@example.com", commit_count: 27, last_commit_at: "2026-08-20T10:00:00Z" }],
      unattributed_commits: 4,
    })
  );
  mockCostCommitSeries.mockReturnValue(
    loaded({
      data: [{ date: "2026-08-18", cost_usd: 50, commit_count: 5, cost_index: 100, commit_index: 100 }],
      cost_source: "billing_line_items",
    })
  );
  mockOverview.mockReturnValue(
    loaded({
      total_events: 26014,
      total_cost_usd: 55,
      events_today: 0,
      cost_today_usd: 0,
      active_users: 4,
      risk_alerts: 2141,
      events_change_percent: null,
      cost_change_percent: null,
      total_tokens_in: 3_500_000,
      total_tokens_out: 18_400_000,
    })
  );
  mockConnectors.mockReturnValue(
    loaded([
      {
        id: "conn-1",
        connectorType: "anthropic",
        isActive: true,
        status: "connected",
        scope: "organization",
        label: "Anthropic Admin API",
        lastSyncAt: "2026-08-22T04:12:00Z",
      },
      {
        id: "conn-2",
        connectorType: "github",
        isActive: true,
        status: "connected",
        scope: "organization",
        label: "GitHub",
        lastSyncAt: "2026-08-22T04:12:00Z",
      },
    ])
  );
  mockCoverage.mockReturnValue(
    loaded({
      data: [
        {
          organization_connector_id: "conn-1",
          provider: "anthropic",
          label: "Anthropic Admin API",
          unlinked: false,
          cost_usd: 1488.7,
          unattributed_cost_usd: 148.87,
          coverage_ratio: 0.9,
        },
      ],
    })
  );
  mockRiskAlerts.mockReturnValue(
    loaded([
      {
        toolName: "claude_code",
        eventCount: 3,
        alertCount: 3,
        totalEvents: 100,
        scanned: 50,
        tokensIn: 1000,
        tokensOut: 500,
        costUsd: 2,
        promptContent: "captured",
      },
    ])
  );
});

describe("InsightsTab (Dashboard layout)", () => {
  it("scopes health, coverage and cost×commits to the selected project", () => {
    renderTab({ projectId: "proj-1" });

    expect(mockHealth).toHaveBeenCalledWith("org-1", undefined, undefined, "proj-1", undefined);
    expect(mockCoverage).toHaveBeenCalledWith("org-1", undefined, undefined, "proj-1", undefined);
    expect(mockCostCommitSeries).toHaveBeenCalledWith(
      "org-1",
      { type: "project", id: "proj-1" },
      undefined,
      undefined,
      undefined
    );
  });

  it("keeps org-wide cost×commits unscoped without a project", () => {
    renderTab();

    expect(mockCostCommitSeries).toHaveBeenCalledWith("org-1", undefined, undefined, undefined, undefined);
  });

  it("does not enable the owner-only connector list for a non-owner and still renders", () => {
    mockIsOwner = false;
    try {
      renderTab();
      expect(screen.getByText("Cost trend")).toBeInTheDocument();
      expect(mockConnectors).toHaveBeenCalled();
      for (const call of mockConnectors.mock.calls) expect(call[1]).toEqual({ enabled: false });
    } finally {
      mockIsOwner = true;
    }
  });

  it("renders the Figma Team structure: KPIs, charts row and the section cards", () => {
    renderTab();

    // Overview KPIs (Figma Team): four money tiles + Events + Risk alerts, no tier chips.
    expect(screen.getByText("Billed · provider")).toBeInTheDocument();
    expect(screen.getAllByText("AI usage").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Accrued · not invoiced")).toBeInTheDocument();
    expect(screen.getByText("Coverage · by project")).toBeInTheDocument();
    expect(screen.getAllByText("Events").length).toBeGreaterThanOrEqual(1);
    expect(screen.queryByText("Runtime")).not.toBeInTheDocument();
    expect(screen.queryByText("Gap")).not.toBeInTheDocument();
    // Regression: the AI usage card shows the derived token estimate ($10, = derived_cost_usd /
    // Cost trend), never the billed+accrued total. The total ($55) appears only in the
    // Billing-models "Cost basis" line, explicitly labelled.
    expect(screen.getAllByText("$45.00").length).toBeGreaterThanOrEqual(1); // Billed
    expect(screen.getAllByText("$10.00").length).toBeGreaterThanOrEqual(1); // AI usage estimate
    expect(screen.getAllByText("26,014").length).toBeGreaterThanOrEqual(1); // Events
    expect(screen.getAllByText("2,141").length).toBeGreaterThanOrEqual(1); // Risk alerts

    // Charts row: three mini cards titled as in Figma.
    expect(screen.getByText("Cost trend")).toBeInTheDocument();
    expect(screen.getByText("Usage by provider")).toBeInTheDocument();
    expect(screen.getByText("Cost vs Output")).toBeInTheDocument();

    expect(screen.getAllByText("Billing models").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("Sources").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Anthropic Admin API")).toBeInTheDocument();
    expect(screen.getByText("$1,488.70 billed")).toBeInTheDocument();
    expect(screen.queryByText("GitHub")).not.toBeInTheDocument();
    expect(screen.getAllByText("Billing attribution").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByRole("tab", { name: /by project/i }).length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("Token economics").length).toBeGreaterThanOrEqual(1);

    // Cards outside the Figma Team frame are gone (AIX-877).
    expect(screen.queryByText("Spend breakdown")).not.toBeInTheDocument();
    expect(screen.queryByText("Model & token economics")).not.toBeInTheDocument();
  });

  it("renders sections in the Figma Team order", () => {
    const { container } = renderTab();
    const ids = Array.from(container.querySelectorAll("section[id]")).map((el) => el.id);
    expect(ids).toEqual([
      "period-totals",
      "charts",
      "billing-models",
      "sources-coverage",
      "attribution",
      "economics",
      "risk-alerts",
    ]);
  });

  it("renders the Risk alerts table and no Recent Activity", () => {
    renderTab();

    expect(screen.getAllByText("Risk alerts").length).toBeGreaterThanOrEqual(1);
    // Enriched risk row: alert count only counts against scanned events; captured status shown.
    expect(screen.getByText("captured")).toBeInTheDocument();
    // Recent Activity was removed from the redesign (AIX-877).
    expect(screen.queryByText(/recent activity/i)).not.toBeInTheDocument();
  });

  it("opens the KPI drill-down dialog when a tile is clicked", async () => {
    const user = userEvent.setup();
    renderTab();

    await user.click(screen.getByText("Billed · provider"));
    expect(await screen.findByText("Billed by provider")).toBeInTheDocument();
    expect(screen.getByText("Reconciliation vs estimate")).toBeInTheDocument();
  });

  describe("Usage Breakdown, Provider view", () => {
    const tokens = (totals: Record<string, number>, month = "2026-07") => ({
      data: [{ month, providers: totals }],
      totals,
      providers: Object.keys(totals),
    });

    it("feeds the legend from tokens_by_provider filtered by project, period and provider", () => {
      mockTokensByProvider.mockReturnValue(loaded(tokens({ anthropic: 1_500_000, cursor: 30_000 })));
      renderTab({
        projectId: "p-1",
        period: { type: "month", value: "2026-07" },
        provider: "anthropic",
      });

      expect(mockTokensByProvider).toHaveBeenCalledWith("org-1", "2026-07-01", "2026-07-31", "p-1", "anthropic");
      expect(screen.getByText("1.5M")).toBeInTheDocument();
      expect(screen.getByText("30.0K")).toBeInTheDocument();
      expect(screen.getByText("Tokens per provider")).toBeInTheDocument();
      // Tokens, not money.
      expect(screen.queryByText("$1,500,000.00")).not.toBeInTheDocument();
    });

    it("changes the legend when the filters change", () => {
      mockTokensByProvider.mockReturnValue(loaded(tokens({ anthropic: 1_500_000 })));
      const first = renderTab({ projectId: "p-1" });
      expect(screen.getByText("1.5M")).toBeInTheDocument();
      first.unmount();

      mockTokensByProvider.mockReturnValue(loaded(tokens({ openai: 7 })));
      renderTab({ projectId: "p-2" });
      expect(screen.getByText("7")).toBeInTheDocument();
      expect(screen.queryByText("1.5M")).not.toBeInTheDocument();
    });

    it("passes the 'No project' filter value to the hook", () => {
      renderTab({ projectId: "__none__" });
      expect(mockTokensByProvider).toHaveBeenCalledWith("org-1", undefined, undefined, "__none__", undefined);
      expect(mockByModel).toHaveBeenCalled();
    });

    it("shows 'No usage data' when there is nothing in range, not 'No spend this period'", () => {
      mockTokensByProvider.mockReturnValue(loaded({ data: [], totals: {}, providers: [] }));
      renderTab({ period: { type: "month", value: "2020-01" } });
      expect(screen.getAllByText("No usage data").length).toBeGreaterThanOrEqual(1);
      expect(screen.queryByText("No spend this period")).not.toBeInTheDocument();
    });

    it("shows the error state with Retry when the request fails, never the empty text", async () => {
      const refetch = vi.fn();
      mockTokensByProvider.mockReturnValue({ data: undefined, isLoading: false, isError: true, refetch });
      const user = userEvent.setup();
      renderTab();

      expect(screen.queryByText("No usage data")).not.toBeInTheDocument();
      await user.click(screen.getByRole("button", { name: "Try again" }));
      expect(refetch).toHaveBeenCalledTimes(1);
    });

    it("keeps unmapped providers with a humanized name and no crash", () => {
      mockTokensByProvider.mockReturnValue(loaded(tokens({ gemini_cli: 50_000, other: 10 })));
      renderTab();
      expect(screen.getByText(/Gemini CLI/)).toBeInTheDocument();
      expect(screen.queryByText(/Unknown Tool/)).not.toBeInTheDocument();
    });

    it("Model mode still reads by_model and shows dollars", async () => {
      const user = userEvent.setup();
      renderTab();
      await user.click(screen.getByRole("tab", { name: "Model" }));

      expect(mockByModel).toHaveBeenCalled();
      expect(screen.getByText("Usage Breakdown")).toBeInTheDocument();
      expect(screen.getByText("$20.00")).toBeInTheDocument();
    });

    it("keeps the selected mode when the filters change", async () => {
      const user = userEvent.setup();
      const client = new QueryClient();
      const ui = (projectId: string) => (
        <QueryClientProvider client={client}>
          <MemoryRouter>
            <InsightsTab orgId="org-1" summary={summary} isLoading={false} projectId={projectId} />
          </MemoryRouter>
        </QueryClientProvider>
      );
      const { rerender } = render(ui("p-1"));
      await user.click(screen.getByRole("tab", { name: "Model" }));
      rerender(ui("p-2"));
      expect(screen.getByRole("tab", { name: "Model", selected: true })).toBeInTheDocument();
    });
  });
});

describe("InsightsTab Aixle Flow share (FLOW-140)", () => {
  it("shows the Flow share and basis breakdown under AI usage, and nothing when there is no Flow cost", () => {
    renderTab({
      summary: {
        ...summary,
        partner_usage_cost_usd: 1234,
        partner_cost_by_basis: { reported: 1000, estimated: 100, credit_based: 100, unknown: 34 },
      },
    });

    expect(
      screen.getByText("incl. $1,234.00 Aixle Flow · Reported $1,000.00 · Estimated $134.00 · Credit-based $100.00"),
    ).toBeInTheDocument();
  });

  it("omits the Flow subtitle without Flow cost", () => {
    renderTab();

    expect(screen.queryByText(/Aixle Flow/)).not.toBeInTheDocument();
  });
});
