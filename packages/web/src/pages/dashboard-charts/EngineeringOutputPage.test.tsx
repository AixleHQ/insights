import { describe, it, expect, vi, beforeEach } from "vitest";
import userEvent from "@testing-library/user-event";
import { render, screen, within } from "@/test/utils";
import { EngineeringOutputPage } from "./EngineeringOutputPage";

const mocks = {
  costCommit: vi.fn(),
  overview: vi.fn(),
  summary: vi.fn(),
  byUser: vi.fn(),
  byProject: vi.fn(),
  commitsByUser: vi.fn(),
  commitsByProject: vi.fn(),
  prsByUser: vi.fn(),
  prsByProject: vi.fn(),
  linesByUser: vi.fn(),
  linesByProject: vi.fn(),
  byProvider: vi.fn(),
};

const org = { role: "owner" };

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Acme" },
    hasRole: (r: string | string[]) => (Array.isArray(r) ? r : [r]).includes(org.role),
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useCostCommitSeries: (...a: unknown[]) => mocks.costCommit(...a),
  useOverviewStats: (...a: unknown[]) => mocks.overview(...a),
  useBillingSummary: (...a: unknown[]) => mocks.summary(...a),
  useBillingByUser: (...a: unknown[]) => mocks.byUser(...a),
  useBillingByProject: (...a: unknown[]) => mocks.byProject(...a),
  useCommitsByUser: (...a: unknown[]) => mocks.commitsByUser(...a),
  useCommitsByProject: (...a: unknown[]) => mocks.commitsByProject(...a),
  usePrsByUser: (...a: unknown[]) => mocks.prsByUser(...a),
  usePrsByProject: (...a: unknown[]) => mocks.prsByProject(...a),
  useLinesByUser: (...a: unknown[]) => mocks.linesByUser(...a),
  useLinesByProject: (...a: unknown[]) => mocks.linesByProject(...a),
  useBillingByProvider: (...a: unknown[]) => mocks.byProvider(...a),
}));

vi.mock("@/components/dashboard/CostCommitOverlayChart", () => ({
  CostCommitOverlayChart: (props: { metric?: string }) => <div data-testid="output-chart" data-metric={props.metric} />,
}));

vi.mock("./ChartFilterBar", () => ({
  ChartFilterBar: () => <div />,
}));

const loaded = <T,>(data: T) => ({ data, isLoading: false, isError: false, refetch: vi.fn() });

const basePoints = [
  { date: "2026-08-01", cost_usd: 10, commit_count: 4, cost_index: 0, commit_index: 0 },
  { date: "2026-08-02", cost_usd: 20, commit_count: 6, cost_index: 0, commit_index: 0 },
];

function setup(points: object[] = basePoints) {
  mocks.costCommit.mockReturnValue(loaded({ data: points }));
  mocks.overview.mockReturnValue(loaded({ total_tokens: 141_500_000 }));
  mocks.summary.mockReturnValue(
    loaded({
      unattributed_by_bucket: { __Pooled__: 31.5, __Untracked__: 18 },
      no_project_cost_usd: 12,
      usage_cost_usd: 12.5,
      billed_cost_usd: 999,
      total_cost_usd: 888,
    })
  );
  mocks.byUser.mockReturnValue(
    loaded({
      data: [
        { user_id: "u2", name: "Santiago", email: null, cost_usd: 98, billed_cost_usd: 98.2, usage_cost_usd: 90.4, seat_cost_usd: 30, tokens_in: 7_000_000, tokens_out: 100_000, identity_source: "git_email" },
        { user_id: "u1", name: "Ana", email: null, cost_usd: 124, billed_cost_usd: 124.3, usage_cost_usd: 118.1, seat_cost_usd: 30, tokens_in: 9_000_000, tokens_out: 800_000, identity_source: "anthropic_api" },
      ],
    })
  );
  mocks.byProject.mockReturnValue(
    loaded({ data: [{ project_id: "p1", name: "Aixle Insights", slug: null, cost_usd: 50, billed_cost_usd: 50, project_source: null }] })
  );
  mocks.commitsByUser.mockReturnValue(loaded({ data: [{ user_id: "u1", name: "Ana", email: null, commit_count: 64, last_commit_at: null }] }));
  mocks.commitsByProject.mockReturnValue(loaded({ data: [], no_project_commits: 0 }));
  mocks.prsByUser.mockReturnValue(loaded({ data: [], unattributed_prs: 0 }));
  mocks.prsByProject.mockReturnValue(loaded({ data: [], no_project_prs: 0 }));
  const zeroLines = { additions: 0, deletions: 0, changed_lines: 0, partial: false };
  mocks.linesByUser.mockReturnValue(loaded({ data: [], unattributed_lines: zeroLines }));
  mocks.linesByProject.mockReturnValue(loaded({ data: [], no_project_lines: zeroLines }));
  mocks.byProvider.mockReturnValue(loaded({ data: [] }));
}

// AIX-781 activity on top of the base fixtures: Ana has PRs + lines, Bo has output but no
// spend, unresolved authors land in the Unattributed bucket (lines partial = past the budget).
function setupActivity() {
  mocks.commitsByUser.mockReturnValue(
    loaded({
      data: [
        { user_id: "u1", name: "Ana", email: null, commit_count: 64, last_commit_at: null },
        { user_id: "u3", name: "Bo", email: null, commit_count: 7, last_commit_at: null },
      ],
      unattributed_commits: 5,
    })
  );
  mocks.prsByUser.mockReturnValue(
    loaded({
      data: [
        { user_id: "u1", name: "Ana", email: null, pr_count: 12, last_pr_at: null },
        { user_id: "u3", name: "Bo", email: null, pr_count: 2, last_pr_at: null },
      ],
      unattributed_prs: 3,
    })
  );
  mocks.linesByUser.mockReturnValue(
    loaded({
      data: [
        { user_id: "u1", name: "Ana", email: null, additions: 1_000, deletions: 234, changed_lines: 1_234, commit_count: 64, partial: false },
        { user_id: "u3", name: "Bo", email: null, additions: 80, deletions: 9, changed_lines: 89, commit_count: 7, partial: true },
      ],
      unattributed_lines: { additions: 0, deletions: 0, changed_lines: 0, partial: true },
    })
  );
  mocks.commitsByProject.mockReturnValue(
    loaded({
      data: [{ project_id: "p2", name: "FLOW-12 scm", slug: null, commit_count: 10, last_commit_at: null }],
      no_project_commits: 4,
    })
  );
  mocks.prsByProject.mockReturnValue(
    loaded({ data: [{ project_id: "p2", name: "FLOW-12 scm", slug: null, pr_count: 6, last_pr_at: null }], no_project_prs: 2 })
  );
  mocks.linesByProject.mockReturnValue(
    loaded({
      data: [{ project_id: "p2", name: "FLOW-12 scm", slug: null, additions: 150, deletions: 9, changed_lines: 159, partial: false }],
      no_project_lines: { additions: 30, deletions: 3, changed_lines: 33, partial: false },
    })
  );
}

// Two days: 5,000 changed lines and 25 PRs in total.
function withOutput(extra: Record<string, unknown> = {}) {
  return basePoints.map((p, i) => ({ ...p, pr_count: i === 0 ? 10 : 15, line_count: i === 0 ? 2000 : 3000, ...extra }));
}

function renderAt(search = "") {
  window.history.pushState({}, "", `/dashboard/engineering-output${search}`);
  return render(<EngineeringOutputPage />);
}

describe("EngineeringOutputPage (Figma Cost vs Output)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    org.role = "owner";
    setup();
  });

  it("titles the page by metric and keeps PRs / Lines disabled without AIX-781 data", () => {
    renderAt("?metric=prs");
    // A stale ?metric=prs falls back to Commits on develop.
    expect(screen.getByRole("heading", { name: "Cost x Commits" })).toBeInTheDocument();
    expect(screen.getByTestId("output-chart")).toHaveAttribute("data-metric", "commits");
    expect(screen.getByRole("radio", { name: "PRs" })).toBeDisabled();
    expect(screen.getByRole("radio", { name: "Lines" })).toBeDisabled();
  });

  it("lights up PRs when the series carries pr_count", async () => {
    setup(basePoints.map((p) => ({ ...p, pr_count: 3 })));
    const user = userEvent.setup();
    renderAt();
    await user.click(screen.getByRole("radio", { name: "PRs" }));
    expect(screen.getByRole("heading", { name: "Cost x PRs" })).toBeInTheDocument();
    expect(screen.getByTestId("output-chart")).toHaveAttribute("data-metric", "prs");
  });

  it("shows only develop-backed KPI values", () => {
    renderAt();
    expect(screen.getByText("10")).toBeInTheDocument(); // commits 4 + 6
    expect(screen.getByText("141.5M")).toBeInTheDocument();
    expect(screen.getAllByText("No data yet")).toHaveLength(2); // PRs, Lines
    expect(screen.queryByText("Coming soon")).not.toBeInTheDocument();
  });

  it("captions the PRs and Lines tiles when the series carries them", () => {
    setup(withOutput());
    renderAt();
    expect(screen.getByText("All PRs, by creation date")).toBeInTheDocument();
    expect(screen.getByText("Changed lines, all commits")).toBeInTheDocument();
  });

  it("renders the 4 per-unit tiles in order after the top row, from usage_cost_usd", () => {
    setup(withOutput());
    mocks.overview.mockReturnValue(loaded({ total_tokens: 2_000_000 }));
    renderAt("?period=2026-08");
    const labels = screen.getAllByText(/^(EST\. \$ per .+|Tokens per .+)$/).map((e) => e.textContent);
    expect(labels).toEqual([
      "EST. $ per 1K changed lines",
      "Tokens per 1K changed lines",
      "EST. $ per PR",
      "Tokens per PR",
    ]);
    // usage 12.5, lines 5,000, PRs 25, tokens 2M — billed (999) / total (888) never used.
    expect(screen.getByText("$2.50")).toBeInTheDocument();
    expect(screen.getByText("400,000")).toBeInTheDocument();
    expect(screen.getByText("$0.50")).toBeInTheDocument();
    expect(screen.getByText("80,000")).toBeInTheDocument();
  });

  it("asks for AI usage without provider, scoped to the project, and keeps the reconciliation call org-wide", () => {
    setup(withOutput());
    renderAt("?projectId=p1&provider=openai");
    expect(mocks.summary).toHaveBeenCalledWith("org-1", undefined, undefined, "p1", undefined);
    expect(mocks.summary).toHaveBeenCalledWith("org-1", undefined, undefined, undefined, "openai");
  });

  it("shows — on per-1K tiles for zero lines and on per-PR tiles for zero PRs", () => {
    setup(withOutput({ line_count: 0, pr_count: 0 }));
    renderAt("?period=2026-08");
    expect(screen.getByText("EST. $ per 1K changed lines").parentElement).toHaveTextContent("—");
    expect(screen.getByText("Tokens per 1K changed lines").parentElement).toHaveTextContent("—");
    expect(screen.getByText("EST. $ per PR").parentElement).toHaveTextContent("—");
    expect(screen.getByText("Tokens per PR").parentElement).toHaveTextContent("—");
  });

  it("shows — on per-1K tiles when lines are missing but keeps per-PR tiles", () => {
    setup(withOutput({ line_count: undefined }));
    renderAt("?period=2026-08");
    expect(screen.getByText("EST. $ per 1K changed lines").parentElement).toHaveTextContent("—");
    expect(screen.getByText("EST. $ per PR").parentElement).toHaveTextContent("$0.50");
  });

  it("prefixes per-1K tiles with ~ when lines are partial, not per-PR tiles", () => {
    setup(withOutput({ line_partial: true }));
    renderAt("?period=2026-08");
    expect(screen.getByText("EST. $ per 1K changed lines").parentElement).toHaveTextContent("~$2.50");
    expect(screen.getByText("Tokens per 1K changed lines").parentElement).toHaveTextContent("~");
    expect(screen.getByText("EST. $ per PR").parentElement).not.toHaveTextContent("~");
  });

  it("shows $0.00 for zero AI usage but — while the usage summary loads or fails", () => {
    setup(withOutput());
    mocks.summary.mockReturnValue(loaded({ usage_cost_usd: 0 }));
    const { unmount } = renderAt("?period=2026-08");
    expect(screen.getByText("EST. $ per PR").parentElement).toHaveTextContent("$0.00");
    unmount();

    mocks.summary.mockReturnValue({ data: undefined, isLoading: true, isError: false, refetch: vi.fn() });
    const second = renderAt("?period=2026-08");
    expect(screen.getByText("EST. $ per PR").parentElement).toHaveTextContent("—");
    expect(screen.getByText("Tokens per PR").parentElement).toHaveTextContent("5,660,000");
    second.unmount();

    mocks.summary.mockReturnValue({ data: undefined, isLoading: false, isError: true, refetch: vi.fn() });
    renderAt("?period=2026-08");
    expect(screen.getByText("EST. $ per 1K changed lines").parentElement).toHaveTextContent("—");
  });

  it("shows — on token tiles when the overview failed", () => {
    setup(withOutput());
    mocks.overview.mockReturnValue({ data: undefined, isLoading: false, isError: true, refetch: vi.fn() });
    renderAt("?period=2026-08");
    expect(screen.getByText("Tokens per 1K changed lines").parentElement).toHaveTextContent("—");
    expect(screen.getByText("Tokens per PR").parentElement).toHaveTextContent("—");
    expect(screen.getByText("EST. $ per PR").parentElement).toHaveTextContent("$0.50");
  });

  it("shows — on every per-unit tile in All Time, where billing falls back to a 30-day window", () => {
    setup(withOutput());
    mocks.overview.mockReturnValue(loaded({ total_tokens: 2_000_000 }));
    renderAt("?period=all_time");
    expect(screen.getByText("Tokens per 1K changed lines").parentElement).toHaveTextContent("—");
    expect(screen.getByText("Tokens per PR").parentElement).toHaveTextContent("—");
    expect(screen.getByText("EST. $ per PR").parentElement).toHaveTextContent("—");
    expect(screen.getByText("EST. $ per 1K changed lines").parentElement).toHaveTextContent("—");
  });

  it("lets KPI tile values wrap instead of truncating with an ellipsis", () => {
    renderAt();
    // Wiring check: the page opts every KPI tile into wrapValue, so no value carries truncate/nowrap.
    for (const text of ["10", "141.5M"]) {
      const value = screen.getByText(text);
      expect(value).toHaveClass("break-all");
      expect(value).not.toHaveClass("truncate");
      expect(value).not.toHaveClass("whitespace-nowrap");
    }
  });

  it("lists members by Billed desc with identity badges and reconciliation rows", async () => {
    const user = userEvent.setup();
    renderAt();
    const table = screen.getByRole("table");
    let rows = within(table).getAllByRole("row").slice(1);
    expect(within(rows[0]).getByText("Ana")).toBeInTheDocument();
    expect(within(rows[0]).getByText("$124.30")).toBeInTheDocument();
    expect(within(rows[0]).getByText("$30.00")).toBeInTheDocument();
    expect(within(rows[0]).getByText("64")).toBeInTheDocument();
    expect(within(rows[0]).getByText("Anthropic API")).toBeInTheDocument();
    expect(within(rows[1]).getByText("Git email")).toBeInTheDocument();
    expect(within(table).getByText("Pooled")).toBeInTheDocument();
    expect(within(table).getByText("Unattributed")).toBeInTheDocument();

    await user.click(within(table).getByRole("button", { name: /billed/i }));
    rows = within(table).getAllByRole("row").slice(1);
    expect(within(rows[0]).getByText("Santiago")).toBeInTheDocument();
  });

  it("switches to By Project with the project-signal fallback", async () => {
    const user = userEvent.setup();
    renderAt();
    await user.click(screen.getByRole("radio", { name: "By Project" }));
    const table = screen.getByRole("table");
    expect(within(table).getByText("Aixle Insights")).toBeInTheDocument();
    expect(within(table).getByText("No project")).toBeInTheDocument();
    expect(within(table).getAllByText("No project signal").length).toBeGreaterThanOrEqual(1);
  });

  it("scopes the reconciliation summary like the breakdown rows (org-wide, not by project)", () => {
    renderAt("?projectId=p1");
    expect(mocks.summary).toHaveBeenCalledWith("org-1", undefined, undefined, undefined, undefined);
  });

  it("shows a Lines column and no money- or tokens-per-line column (AIX-781)", () => {
    renderAt();
    const table = screen.getByRole("table");
    const headers = within(table).getAllByRole("columnheader").map((h) => h.textContent);
    expect(headers).toEqual(expect.arrayContaining(["Commits", "PRs", "Lines"]));
    expect(headers.join(" ")).not.toMatch(/1k lines|\$\//);
  });

  it("shows PR and changed-line counts per member, including members with output but no spend", () => {
    setupActivity();
    renderAt();
    const table = screen.getByRole("table");
    const anaRow = within(table).getByText("Ana").closest("tr")!;
    expect(within(anaRow).getByText("12")).toBeInTheDocument();
    expect(within(anaRow).getByText("1,234")).toBeInTheDocument();
    const boRow = within(table).getByText("Bo").closest("tr")!;
    expect(within(boRow).getByText("7")).toBeInTheDocument();
    expect(within(boRow).getByText("2")).toBeInTheDocument();
    expect(within(boRow).getByText("~89")).toBeInTheDocument();
    // Activity-only rows sort after every row with spend.
    const names = within(table).getAllByRole("row").slice(1, 4).map((r) => r.cells[0].textContent);
    expect(names).toEqual(["Ana", "Santiago", "Bo"]);
  });

  it("surfaces unattributed commits, PRs and partial lines on the Unattributed row", () => {
    setupActivity();
    renderAt();
    const row = within(screen.getByRole("table")).getByText("Unattributed").closest("tr")!;
    expect(within(row).getByText("5")).toBeInTheDocument();
    expect(within(row).getByText("3")).toBeInTheDocument();
    expect(within(row).getByText("~0")).toBeInTheDocument();
  });

  it("gives an activity-only project a row and fills the No project activity", async () => {
    setupActivity();
    const user = userEvent.setup();
    renderAt();
    await user.click(screen.getByRole("radio", { name: "By Project" }));
    const table = screen.getByRole("table");
    const projectRow = within(table).getByText("FLOW-12 scm").closest("tr")!;
    expect(within(projectRow).getByText("10")).toBeInTheDocument();
    expect(within(projectRow).getByText("6")).toBeInTheDocument();
    expect(within(projectRow).getByText("159")).toBeInTheDocument();
    const noProjectRow = within(table).getByText("No project").closest("tr")!;
    expect(within(noProjectRow).getByText("4")).toBeInTheDocument();
    expect(within(noProjectRow).getByText("2")).toBeInTheDocument();
    expect(within(noProjectRow).getByText("33")).toBeInTheDocument();
  });

  it("shows the Unattributed row for activity alone, with no Billed figure", () => {
    setupActivity();
    mocks.summary.mockReturnValue(loaded({ unattributed_by_bucket: {}, no_project_cost_usd: 0 }));
    renderAt();
    const table = screen.getByRole("table");
    expect(within(table).queryByText("Pooled")).not.toBeInTheDocument();
    const row = within(table).getByText("Unattributed").closest("tr")!;
    expect(row.cells[1].textContent).toBe("—");
  });

  it("marks the Lines KPI as a floor when any day is partial", () => {
    setup(basePoints.map((p, i) => ({ ...p, pr_count: 1, line_count: 100, line_partial: i === 1 })));
    renderAt();
    expect(screen.getByText("~200")).toBeInTheDocument();
  });

  it("shows loading, error and empty states for the table", () => {
    mocks.byUser.mockReturnValue({ data: undefined, isLoading: false, isError: true, refetch: vi.fn() });
    const { unmount } = renderAt();
    expect(screen.getByText("Could not load spend")).toBeInTheDocument();
    unmount();

    setup();
    mocks.byUser.mockReturnValue(loaded({ data: [] }));
    // Activity alone also makes a row (AIX-781), so the empty state needs no commits either.
    mocks.commitsByUser.mockReturnValue(loaded({ data: [], unattributed_commits: 0 }));
    renderAt();
    expect(screen.getByText("Nothing attributed this period")).toBeInTheDocument();
  });

  it.each(["member", "viewer"])("shows a permission message to a %s and loads no billing data", (role) => {
    org.role = role;
    renderAt();
    expect(screen.getByText("Access Denied")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Back to dashboard" })).toHaveAttribute("href", "/");
    expect(screen.queryByText(/Something went wrong|Could not load|Try again/i)).not.toBeInTheDocument();
    expect(screen.queryByTestId("output-chart")).not.toBeInTheDocument();
    for (const m of Object.values(mocks)) expect(m).not.toHaveBeenCalled();
  });

  it("shows the permission message when the role drops from owner to member on the same page", () => {
    const { rerender } = renderAt();
    expect(screen.getByTestId("output-chart")).toBeInTheDocument();
    org.role = "member";
    rerender(<EngineeringOutputPage />);
    expect(screen.getByText("Access Denied")).toBeInTheDocument();
    expect(screen.queryByTestId("output-chart")).not.toBeInTheDocument();
  });

  it("shows Unavailable instead of Coming soon on PR and Lines tiles when the series fails", () => {
    mocks.costCommit.mockReturnValue({ data: undefined, isLoading: false, isError: true, refetch: vi.fn() });
    renderAt();
    expect(screen.getAllByText("Unavailable")).toHaveLength(2);
    expect(screen.queryByText("Coming soon")).not.toBeInTheDocument();
  });

  it("disabled PRs and Lines options carry no Coming soon tooltip", () => {
    renderAt();
    expect(screen.getByRole("radio", { name: "PRs" })).toHaveAttribute("title", "No data yet");
    expect(document.querySelector('[title="Coming soon"]')).toBeNull();
  });
});
