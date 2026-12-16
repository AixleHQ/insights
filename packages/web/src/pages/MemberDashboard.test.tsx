import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import { MemberDashboard } from "./MemberDashboard";

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Org One", slug: "org-one" },
  }),
}));

const mockUseCurrentUser = vi.fn();
const mockUseMemberDashboardStats = vi.fn();
const mockUseMemberHeatmap = vi.fn();
const mockUseMemberCostProfile = vi.fn();
const mockUseBillingUserDetail = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useCurrentUser: () => mockUseCurrentUser(),
  useMemberDashboardStats: (...args: unknown[]) => mockUseMemberDashboardStats(...args),
  useMemberHeatmap: (...args: unknown[]) => mockUseMemberHeatmap(...args),
  useMemberCostProfile: (...args: unknown[]) => mockUseMemberCostProfile(...args),
  useBillingUserDetail: (...args: unknown[]) => mockUseBillingUserDetail(...args),
}));

vi.mock("@/pages/dashboard/insights/UsageByToolCard", () => ({
  UsageByToolCard: () => <div data-testid="usage-by-tool-card" />,
}));

vi.mock("@/components/dashboard/WeeklyToolUsageChart", () => ({
  WeeklyToolUsageChart: () => <div data-testid="weekly-tool-usage-chart" />,
}));

vi.mock("@/components/dashboard", () => ({
  MetricCard: (props: { label?: string; title?: string; value?: string | number }) => (
    <div data-testid="metric-card">
      <span>{props.label ?? props.title}</span>
      <span data-testid="metric-value">{props.value}</span>
    </div>
  ),
  MetricGrid: ({ children }: { children?: React.ReactNode }) => <div>{children}</div>,
  ActivityHeatmap: () => null,
  ProjectFilterDropdown: () => <div data-testid="project-filter-dropdown" />,
  MemberPeriodSelect: () => <div data-testid="member-period-select" />,
  MEMBER_PERIOD_LABELS: { "7d": "7 days", "30d": "30 days", "90d": "90 days", all_time: "All Time" },
  PersonalProjectsSection: () => <div>Projects</div>,
  PersonalOrganizationsSection: () => <div>Organizations</div>,
  PersonalConnectedToolsSection: () => <div>Connected Tools</div>,
}));

function setupDefaultMocks() {
  mockUseCurrentUser.mockReturnValue({ data: { id: "user-1", organizations: [] }, isLoading: false });
  mockUseMemberDashboardStats.mockReturnValue({ data: undefined, isLoading: false });
  mockUseMemberHeatmap.mockReturnValue({ data: undefined });
  mockUseMemberCostProfile.mockReturnValue({ data: undefined, isLoading: false });
  mockUseBillingUserDetail.mockReturnValue({ data: undefined, isLoading: false, isError: false, refetch: vi.fn() });
}

describe("MemberDashboard", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    setupDefaultMocks();
  });

  it("does not render the Prompt Insights card (AIX-572: backend score is a stub)", () => {
    render(<MemberDashboard />);
    expect(screen.queryByTestId("prompt-insights-section")).not.toBeInTheDocument();
  });

  it("renders the Usage by tool card (chart + billing-truth table)", () => {
    render(<MemberDashboard />);
    expect(screen.getByTestId("usage-by-tool-card")).toBeInTheDocument();
  });

  it("renders the weekly usage-by-tool chart above the provider table (spec §3.4)", () => {
    render(<MemberDashboard />);
    const chart = screen.getByTestId("weekly-tool-usage-chart");
    const card = screen.getByTestId("usage-by-tool-card");
    expect(chart).toBeInTheDocument();
    expect(chart.compareDocumentPosition(card) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });

  it("renders sections in the Figma Personal order (cost profile before the events heatmap)", () => {
    const { container } = render(<MemberDashboard />);
    const ids = Array.from(container.querySelectorAll("section[id]")).map((el) => el.id);
    expect(ids).toEqual(["overview", "cost-profile", "activity", "usage", "workspace"]);
  });

  it("labels the KPI row as in Figma and keeps Commits in place of Prompt quality", () => {
    render(<MemberDashboard />);
    expect(screen.getByText("Total events")).toBeInTheDocument();
    expect(screen.getByText("Total costs")).toBeInTheDocument();
    expect(screen.getByText("Total tokens")).toBeInTheDocument();
    expect(screen.getByText("Commits")).toBeInTheDocument();
    expect(screen.queryByText(/prompt quality/i)).not.toBeInTheDocument();
  });

  it("renders Projects, Organizations and Connected Tools sections", () => {
    render(<MemberDashboard />);
    expect(screen.getByText("Projects")).toBeInTheDocument();
    expect(screen.getByText("Organizations")).toBeInTheDocument();
    expect(screen.getByText("Connected Tools")).toBeInTheDocument();
  });

  it("shows project and period filters in the standalone header (AIX-607)", () => {
    render(<MemberDashboard />);
    expect(screen.getByTestId("project-filter-dropdown")).toBeInTheDocument();
    expect(screen.getByTestId("member-period-select")).toBeInTheDocument();
  });

  it("hides filter chrome when embedded via hideHeader", () => {
    render(<MemberDashboard hideHeader period="30d" projectId={undefined} />);
    expect(screen.queryByTestId("project-filter-dropdown")).not.toBeInTheDocument();
    expect(screen.queryByTestId("member-period-select")).not.toBeInTheDocument();
  });

  it("passes the selected period dates into billing user detail (AIX-823)", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 9, 4));
    render(<MemberDashboard hideHeader period="7d" />);
    expect(mockUseBillingUserDetail).toHaveBeenCalledWith("org-1", "user-1", "2026-09-27", "2026-10-04", undefined);
    vi.useRealTimers();
  });

  it("does not omit dates for all_time (billing API would default to 30 days)", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 9, 4));
    render(<MemberDashboard hideHeader period="all_time" />);
    expect(mockUseBillingUserDetail).toHaveBeenCalledWith(
      "org-1",
      "user-1",
      "2010-01-01",
      "2026-10-04",
      undefined,
    );
    vi.useRealTimers();
  });

  it("passes the project filter into billing user detail", () => {
    render(<MemberDashboard hideHeader period="30d" projectId="proj-9" />);
    expect(mockUseBillingUserDetail.mock.calls[0][4]).toBe("proj-9");
  });
});
