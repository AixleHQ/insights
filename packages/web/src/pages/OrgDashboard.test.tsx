import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { OrgDashboard } from "./OrgDashboard";

let mockSearchParams = new URLSearchParams();
const mockSetSearchParams = vi.fn((next: Record<string, string>) => {
  mockSearchParams = new URLSearchParams(next);
});

vi.mock("react-router-dom", async () => {
  const actual = await vi.importActual("react-router-dom");
  return {
    ...actual,
    useSearchParams: () => [mockSearchParams, mockSetSearchParams],
  };
});

let mockHasRole = (_role: string | string[]) => true;
let mockCurrentRole: string = "owner";


vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Org One", slug: "org-one" },
    currentRole: mockCurrentRole,
    isLoading: false,
    hasRole: (role: string | string[]) => mockHasRole(role),
  }),
}));

const mockUseBillingSummary = vi.fn(() => ({ data: undefined, isLoading: false }));
const mockUseBillingByProvider = vi.fn((..._args: unknown[]) => ({ data: { data: [] }, isLoading: false }));
const mockUseProjects = vi.fn(() => ({ data: [{ id: "proj-1", name: "Project One", currentUserRole: "owner" }] }));

vi.mock("@/hooks/useApi", () => ({
  useBillingSummary: (...args: unknown[]) => mockUseBillingSummary(...args),
  useBillingByProvider: (...args: unknown[]) => mockUseBillingByProvider(...args),
  useProjects: (...args: unknown[]) => mockUseProjects(...args),
  useConnectors: () => ({ data: [{ id: "conn-1" }], isLoading: false }),
}));

// Team tab hosts the Insights layout (own tests); Personal tab hosts MemberDashboard.
// Both are stubbed so the shell test only asserts the toggle + header chrome (AIX-719).
vi.mock("@/pages/dashboard/insights/InsightsTab", () => ({
  InsightsTab: ({ orgId }: { orgId: string }) => <div data-testid="insights-tab">{orgId}</div>,
}));

vi.mock("@/pages/MemberDashboard", () => ({
  MemberDashboard: () => <div data-testid="member-dashboard" />,
}));

function setupDefaultMocks() {
  mockUseBillingSummary.mockReturnValue({ data: undefined, isLoading: false });
  mockUseProjects.mockReturnValue({ data: [{ id: "proj-1", name: "Project One", currentUserRole: "owner" }] });
}

describe("OrgDashboard", () => {
  beforeEach(() => {
    mockSearchParams = new URLSearchParams();
    mockHasRole = () => true;
    mockCurrentRole = "owner";
    setupDefaultMocks();
  });

  it("defaults to the Team tab: header + Insights layout for the current org", () => {
    render(<OrgDashboard />);

    expect(screen.getByRole("heading", { name: "Dashboard" })).toBeInTheDocument();
    expect(screen.getByText(/Org One/)).toBeInTheDocument();
    expect(screen.getByTestId("insights-tab")).toHaveTextContent("org-1");
    expect(screen.queryByTestId("member-dashboard")).not.toBeInTheDocument();
  });

  it("exposes a Team/Personal toggle and an Export action", () => {
    render(<OrgDashboard />);

    expect(screen.getByRole("tab", { name: /team/i })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: /personal/i })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /export/i })).toBeInTheDocument();
  });

  it("switches to the Personal member view", async () => {
    const user = userEvent.setup();
    render(<OrgDashboard />);

    await user.click(screen.getByRole("tab", { name: /personal/i }));
    expect(mockSetSearchParams).toHaveBeenCalledWith({ tab: "personal" });
  });

  it("renders the Personal member dashboard when tab=personal", () => {
    mockSearchParams = new URLSearchParams({ tab: "personal" });
    render(<OrgDashboard />);

    expect(screen.getByTestId("member-dashboard")).toBeInTheDocument();
    expect(screen.queryByTestId("insights-tab")).not.toBeInTheDocument();
  });

  // Regression (Period totals project filter): the summary that feeds the Period totals
  // cards must be called with the selected project id and provider, so switching the top
  // project / provider filters re-scopes Billed / AI usage / Accrued / Coverage.
  it("passes the project and provider filters through to the billing summary query", () => {
    render(<OrgDashboard />);

    expect(mockUseBillingSummary).toHaveBeenCalled();
    const args = mockUseBillingSummary.mock.calls[0];
    // (orgId, start_date, end_date, projectId, provider).
    expect(args[0]).toBe("org-1");
    expect(args).toHaveLength(5);
    expect(args[3]).toBeUndefined(); // default: All Projects
    expect(args[4]).toBeUndefined(); // default: All Providers
  });

  it("renders a Provider filter on the Team tab (no longer a disabled stub)", () => {
    render(<OrgDashboard />);

    expect(screen.getByRole("combobox", { name: /provider filter/i })).toBeEnabled();
    expect(screen.getByText("All Providers")).toBeInTheDocument();
  });

  it("renders no Repository control on the Team tab (project is the only scope filter)", () => {
    render(<OrgDashboard />);

    expect(screen.queryByText(/repositor/i)).not.toBeInTheDocument();
    expect(screen.queryByRole("combobox", { name: /repositor/i })).not.toBeInTheDocument();
  });
});

describe("OrgDashboard — role-based tab visibility (AIX-843)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockSearchParams = new URLSearchParams();
    mockHasRole = () => true;
    mockCurrentRole = "owner";
    setupDefaultMocks();
  });

  it("hides Team tab for an org member with no owned projects", async () => {
    mockHasRole = () => false;
    mockUseProjects.mockReturnValue({
      data: [{ id: "proj-1", name: "Project One", currentUserRole: null }],
    });

    render(<OrgDashboard />);

    // The entire Team/Personal toggle is hidden when canSeeTeamTab is false;
    // the member lands directly on the Personal (MemberDashboard) view.
    expect(screen.queryByRole("tab", { name: /team/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: /personal/i })).not.toBeInTheDocument();
    expect(screen.getByTestId("member-dashboard")).toBeInTheDocument();
  });

  it("shows Team tab for a project owner (not org owner)", () => {
    mockHasRole = () => false;
    mockUseProjects.mockReturnValue({
      data: [
        { id: "proj-1", name: "My Project", currentUserRole: "owner" },
        { id: "proj-2", name: "Other Project", currentUserRole: null },
      ],
    });

    render(<OrgDashboard />);

    expect(screen.getByRole("tab", { name: /team/i })).toBeInTheDocument();
  });

  it("auto-selects the first owned project for a project owner on first render", () => {
    mockHasRole = () => false;
    mockUseProjects.mockReturnValue({
      data: [{ id: "proj-42", name: "My Project", currentUserRole: "owner" }],
    });

    render(<OrgDashboard />);

    // effectiveProjectId = proj-42 is passed to useBillingSummary as the 4th arg.
    // start_date and end_date are undefined for the default "all_time" period.
    expect(mockUseBillingSummary).toHaveBeenCalledWith(
      "org-1",
      undefined,
      undefined,
      "proj-42",
      undefined,
    );
  });

  it("scopes the provider-options call to the project for a project owner", () => {
    mockHasRole = () => false;
    mockUseProjects.mockReturnValue({
      data: [{ id: "proj-42", name: "My Project", currentUserRole: "owner" }],
    });

    render(<OrgDashboard />);

    expect(mockUseBillingByProvider).toHaveBeenCalledWith("org-1", undefined, undefined, "proj-42");
  });

  it("keeps the provider-options call org-wide for an org owner with no project selected", () => {
    mockHasRole = () => true;

    render(<OrgDashboard />);

    expect(mockUseBillingByProvider).toHaveBeenCalledWith("org-1", undefined, undefined, undefined);
  });

  it("shows full Team tab for an org owner", () => {
    mockHasRole = () => true;
    mockUseProjects.mockReturnValue({
      data: [
        { id: "proj-1", name: "Project One", currentUserRole: "owner" },
        { id: "proj-2", name: "Project Two", currentUserRole: "member" },
      ],
    });

    render(<OrgDashboard />);

    expect(screen.getByRole("tab", { name: /team/i })).toBeInTheDocument();
  });
});

describe("OrgDashboard — viewers (FLOW-60)", () => {
  const EMPTY = "Nothing to show for a viewer yet";

  beforeEach(() => {
    vi.clearAllMocks();
    mockSearchParams = new URLSearchParams();
    mockHasRole = () => false;
    mockCurrentRole = "viewer";
    setupDefaultMocks();
  });

  function expectViewerEmptyState() {
    expect(screen.getByText(EMPTY)).toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: /personal/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: /team/i })).not.toBeInTheDocument();
    expect(screen.queryByTestId("member-dashboard")).not.toBeInTheDocument();
    expect(screen.queryByTestId("insights-tab")).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /export/i })).not.toBeInTheDocument();
    expect(mockUseBillingSummary).not.toHaveBeenCalled();
  }

  it("org viewer sees the empty state, no tabs, no billing requests", () => {
    render(<OrgDashboard />);
    expectViewerEmptyState();
  });

  it("org viewer opening ?tab=personal still gets the empty state", () => {
    mockSearchParams = new URLSearchParams({ tab: "personal" });
    render(<OrgDashboard />);
    expectViewerEmptyState();
  });

  it("project-level viewer (all project roles viewer) gets the empty state", () => {
    mockCurrentRole = "member";
    mockUseProjects.mockReturnValue({
      data: [
        { id: "p1", name: "A", currentUserRole: "viewer" },
        { id: "p2", name: "B", currentUserRole: "viewer" },
      ],
    });
    render(<OrgDashboard />);
    expectViewerEmptyState();
  });

  it("mixed viewer/member roles is not a viewer: Personal view as today", () => {
    mockCurrentRole = "member";
    mockUseProjects.mockReturnValue({
      data: [
        { id: "p1", name: "A", currentUserRole: "viewer" },
        { id: "p2", name: "B", currentUserRole: "member" },
      ],
    });
    render(<OrgDashboard />);
    expect(screen.queryByText(EMPTY)).not.toBeInTheDocument();
    expect(screen.getByTestId("member-dashboard")).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /export/i })).not.toBeInTheDocument();
  });

  it("project owner who is a viewer elsewhere keeps Team and Personal tabs, no Export", () => {
    mockCurrentRole = "member";
    mockUseProjects.mockReturnValue({
      data: [
        { id: "p1", name: "A", currentUserRole: "owner" },
        { id: "p2", name: "B", currentUserRole: "viewer" },
      ],
    });
    render(<OrgDashboard />);
    expect(screen.getByRole("tab", { name: /team/i })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: /personal/i })).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /export/i })).not.toBeInTheDocument();
  });

  it("org owner who is a viewer in some projects is unchanged and keeps Export", () => {
    mockHasRole = () => true;
    mockCurrentRole = "owner";
    mockUseProjects.mockReturnValue({
      data: [{ id: "p1", name: "A", currentUserRole: "viewer" }],
    });
    render(<OrgDashboard />);
    expect(screen.getByRole("tab", { name: /team/i })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /export/i })).toBeInTheDocument();
  });

  it("shows a skeleton, never Personal or the empty state, while projects load", () => {
    mockCurrentRole = "member";
    mockUseProjects.mockReturnValue({ data: undefined, isLoading: true } as never);
    render(<OrgDashboard />);
    expect(screen.getByTestId("dashboard-loading")).toBeInTheDocument();
    expect(screen.queryByText(EMPTY)).not.toBeInTheDocument();
    expect(screen.queryByTestId("member-dashboard")).not.toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: /personal/i })).not.toBeInTheDocument();
  });

  it("plain member with zero projects keeps the Personal view", () => {
    mockCurrentRole = "member";
    mockUseProjects.mockReturnValue({ data: [] });
    render(<OrgDashboard />);
    expect(screen.getByTestId("member-dashboard")).toBeInTheDocument();
    expect(screen.queryByText(EMPTY)).not.toBeInTheDocument();
  });

  it("plain member whose projects query is disabled or errored (no data, not loading) is not stuck on the skeleton", () => {
    mockCurrentRole = "member";
    mockUseProjects.mockReturnValue({ data: undefined, isLoading: false } as never);
    render(<OrgDashboard />);
    // Same as develop: without project data the body renders (Team view), not the skeleton or the viewer empty state.
    expect(screen.getByRole("heading", { name: "Dashboard" })).toBeInTheDocument();
    expect(screen.queryByTestId("dashboard-loading")).not.toBeInTheDocument();
    expect(screen.queryByText(EMPTY)).not.toBeInTheDocument();
  });
});
