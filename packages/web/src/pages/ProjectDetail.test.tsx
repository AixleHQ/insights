import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { render, screen, waitFor } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { toast } from "sonner";
import { ProjectDetail } from "./ProjectDetail";
import { ApiError } from "@/lib/api";

async function pick(user: ReturnType<typeof userEvent.setup>, el: HTMLElement) {
  el.focus();
  await user.keyboard("{Enter}");
}

vi.mock("sonner", () => ({
  toast: { error: vi.fn(), success: vi.fn(), info: vi.fn() },
}));

const mockNavigate = vi.fn();
const mockHasRole = vi.fn().mockReturnValue(false);

vi.mock("react-router-dom", async () => {
  const actual = await vi.importActual("react-router-dom");
  return {
    ...actual,
    useParams: () => ({ id: "proj-1" }),
    useNavigate: () => mockNavigate,
  };
});

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Test Org", slug: "test-org" },
    currentRole: "member",
    isLoading: false,
    hasRole: mockHasRole,
  }),
}));

vi.mock("@/hooks/useWebSocket", () => ({
  useEventsPageUpdates: vi.fn(),
}));

vi.mock("recharts", () => ({
  ResponsiveContainer: ({ children }: { children: React.ReactNode }) => (
    <div data-testid="chart-container">{children}</div>
  ),
  BarChart: ({
    children,
    data,
  }: {
    children: React.ReactNode;
    data?: Array<{ _group?: string }>;
  }) => (
    <div data-testid="bar-chart">
      {data?.map((row) => <span key={row._group}>{row._group}</span>)}
      {children}
    </div>
  ),
  Bar: () => null,
  CartesianGrid: () => null,
  XAxis: () => null,
  YAxis: () => null,
  Legend: () => null,
}));

vi.mock("@/components/ui/chart", () => ({
  ChartContainer: ({ children }: { children: React.ReactNode }) => (
    <div data-testid="chart">{children}</div>
  ),
  ChartTooltip: () => null,
  ChartTooltipContent: () => null,
}));

const mockUseProject = vi.fn();
const mockUseEvents = vi.fn();
const mockUseEvent = vi.fn();
const mockUseDeleteProject = vi.fn();
const mockUseProjectDailyByTool = vi.fn();
const mockUseProjectRepositories = vi.fn();
const mockUseProjectMembers = vi.fn();
const mockUseCurrentUser = vi.fn();
const mockUseEventsSummary = vi.fn();
const mockUseExportEvents = vi.fn();
const mockSyncConnectors = vi.fn();
const mockUseProjectSyncConnectors = vi.fn();
const mockUseProjectStats = vi.fn();
const mockUseProjectStatsByRepository = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useProject: (...args: unknown[]) => mockUseProject(...args),
  useEvents: (...args: unknown[]) => mockUseEvents(...args),
  useEvent: (...args: unknown[]) => mockUseEvent(...args),
  useDeleteProject: () => mockUseDeleteProject(),
  useProjectDailyByTool: (...args: unknown[]) => mockUseProjectDailyByTool(...args),
  useProjectRepositories: (...args: unknown[]) => mockUseProjectRepositories(...args),
  useProjectMembers: (...args: unknown[]) => mockUseProjectMembers(...args),
  useCurrentUser: (...args: unknown[]) => mockUseCurrentUser(...args),
  useEventsSummary: (...args: unknown[]) => mockUseEventsSummary(...args),
  useExportEvents: (...args: unknown[]) => mockUseExportEvents(...args),
  useConnectors: () => ({ data: [] }),
  useAvailableRepos: () => ({ data: [], isLoading: false }),
  useConnectRepo: () => ({ mutateAsync: vi.fn() }),
  useDisconnectRepo: () => ({ mutateAsync: vi.fn() }),
  useAddProjectMember: () => ({ mutate: vi.fn(), isPending: false }),
  useUpdateProjectMember: () => ({ mutate: vi.fn(), isPending: false }),
  useRemoveProjectMember: () => ({ mutate: vi.fn(), isPending: false }),
  useOrganizationMembers: () => ({ data: [] }),
  useProjectStats: (...args: unknown[]) => mockUseProjectStats(...args),
  useProjectMemberStats: () => ({ data: undefined, isLoading: false }),
  useProjectStatsByRepository: (...args: unknown[]) => mockUseProjectStatsByRepository(...args),
  useFavoriteProjects: () => ({ data: [] }),
  useToggleFavorite: () => ({ mutate: vi.fn() }),
  useProjectSyncConnectors: (...args: unknown[]) => mockUseProjectSyncConnectors(...args),
}));

const mockProject = {
  id: "proj-1",
  name: "My Project",
  description: "A test project",
  isActive: true,
  eventCount: 42,
  totalCostUsd: 12.5,
  createdAt: "2026-01-15T00:00:00Z",
  lastEventAt: "2026-03-20T10:30:00Z",
  gitRemoteUrl: "git@github.com:org/repo.git",
  sourceControlSummary: [
    {
      provider: "gitlab",
      repositoryCount: 2,
      commitCount: 14,
      reviewCount: 3,
      pipelineCount: 5,
      lastActivityAt: "2026-03-20T10:30:00Z",
      lastSyncAt: "2026-03-20T11:00:00Z",
    },
  ],
  issueThroughputSummary: [
    {
      provider: "linear",
      issueCount: 8,
      completedCount: 3,
      stateChangeCount: 5,
      cycleCount: 2,
      lastActivityAt: "2026-03-20T10:30:00Z",
      lastSyncAt: "2026-03-20T11:00:00Z",
    },
  ],
};

const mockMembers = [
  { id: "1", userId: "user-1", email: "alice@example.com", name: "Alice Johnson", avatarUrl: null, role: "owner", joinedAt: "2024-01-01T00:00:00Z", totalEvents: 0, totalCost: 0, lastActiveAt: null },
  { id: "2", userId: "user-2", email: "bob@example.com", name: null, avatarUrl: null, role: "member", joinedAt: "2024-01-01T00:00:00Z", totalEvents: 0, totalCost: 0, lastActiveAt: null },
];

function setupDefaultMocks() {
  mockHasRole.mockReturnValue(false);
  mockUseProject.mockReturnValue({
    data: mockProject,
    isLoading: false,
    isFetching: false,
    isFetchedAfterMount: true,
  });
  mockUseEvents.mockReturnValue({ data: { data: [] }, isLoading: false });
  mockUseEvent.mockReturnValue({ data: undefined, isLoading: false });
  mockUseDeleteProject.mockReturnValue({ mutateAsync: vi.fn() });
  mockUseProjectDailyByTool.mockReturnValue({ data: undefined, isLoading: false });
  mockUseProjectStats.mockReturnValue({ data: undefined, isLoading: false });
  mockUseProjectStatsByRepository.mockReturnValue({ data: undefined, isLoading: false });
  mockUseProjectRepositories.mockReturnValue({ data: undefined, isLoading: false });
  mockUseProjectMembers.mockReturnValue({ data: mockMembers, isLoading: false });
  mockUseCurrentUser.mockReturnValue({ data: { id: "user-99", globalAdmin: false }, isLoading: false });
  mockUseEventsSummary.mockReturnValue({ data: undefined });
  mockUseExportEvents.mockReturnValue({ exportEvents: vi.fn().mockResolvedValue({}), isExporting: false });
  mockUseProjectSyncConnectors.mockReturnValue({ mutateAsync: mockSyncConnectors, isPending: false });
}

describe("ProjectDetail", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    setupDefaultMocks();
  });

  it("shows loading skeleton while project is loading", () => {
    mockUseProject.mockReturnValue({ data: undefined, isLoading: true });
    render(<ProjectDetail />);

    expect(screen.queryByText("My Project")).not.toBeInTheDocument();
  });

  it("shows not found when project is null", () => {
    mockUseProject.mockReturnValue({ data: null, isLoading: false });
    render(<ProjectDetail />);

    expect(screen.getByText("Project not found")).toBeInTheDocument();
  });

  describe("access denied after leaving/removed from org (AIX-611)", () => {
    it("denies access on a 404 even when stale project data is still cached", () => {
      // The user left the org; the API now 404s, but React Query may still return the
      // previously fetched project from cache. The error state must win.
      mockUseProject.mockReturnValue({
        data: mockProject,
        isLoading: false,
        isError: true,
        error: new ApiError("Not found", 404),
      });
      render(<ProjectDetail />);

      expect(screen.getByText("Project not found")).toBeInTheDocument();
      expect(screen.queryByText("A test project")).not.toBeInTheDocument();
    });

    it("denies access on a 403", () => {
      mockUseProject.mockReturnValue({
        data: mockProject,
        isLoading: false,
        isError: true,
        error: new ApiError("Forbidden", 403),
      });
      render(<ProjectDetail />);

      expect(screen.getByText("Project not found")).toBeInTheDocument();
      expect(screen.queryByText("A test project")).not.toBeInTheDocument();
    });

    it("denies access on a duck-typed 404 error (not only ApiError instanceof)", () => {
      mockUseProject.mockReturnValue({
        data: mockProject,
        isLoading: false,
        isFetching: false,
        isFetchedAfterMount: true,
        isError: true,
        // Simulate a non-ApiError shape that still carries status (HMR / rehydrate edge).
        error: { message: "Not found", status: 404 },
      });
      render(<ProjectDetail />);

      expect(screen.getByText("Project not found")).toBeInTheDocument();
      expect(screen.queryByText("A test project")).not.toBeInTheDocument();
    });

    it("shows loading skeleton while revalidating cached project access on mount", () => {
      // Cached data + in-flight mount refetch — must not flash revoked project content.
      mockUseProject.mockReturnValue({
        data: mockProject,
        isLoading: false,
        isFetching: true,
        isFetchedAfterMount: false,
        isError: false,
        error: null,
      });
      render(<ProjectDetail />);

      expect(screen.queryByText("My Project")).not.toBeInTheDocument();
      expect(screen.queryByText("Project not found")).not.toBeInTheDocument();
    });
  });

  it("renders project name and description", () => {
    render(<ProjectDetail />);

    expect(screen.getAllByText("My Project").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("A test project")).toBeInTheDocument();
  });

  it("renders stat cards with serializer-backed aggregates", () => {
    render(<ProjectDetail />);

    expect(screen.getByText("Total Events")).toBeInTheDocument();
    expect(screen.getByText("Total Cost")).toBeInTheDocument();
    expect(screen.getByText("Total Tokens")).toBeInTheDocument();
    expect(screen.getByText("Most Used Tool")).toBeInTheDocument();
    expect(screen.getByText("42")).toBeInTheDocument();
    expect(screen.getByText("$12.50")).toBeInTheDocument();
  });

  it("shows unavailable placeholders when aggregate fields are absent", () => {
    const projectWithoutAggregates = { ...mockProject };
    for (const key of ["eventCount", "totalCostUsd"] as const) {
      Reflect.deleteProperty(projectWithoutAggregates, key);
    }
    mockUseProject.mockReturnValue({
      data: projectWithoutAggregates,
      isLoading: false,
    });

    render(<ProjectDetail />);

    expect(screen.getAllByText("—").length).toBeGreaterThanOrEqual(2);
  });

  it("renders source control summary when available", () => {
    render(<ProjectDetail />);

    expect(screen.getByText("Source Control Activity")).toBeInTheDocument();
    expect(screen.getByText("14")).toBeInTheDocument();
    expect(screen.getByText("Pipelines")).toBeInTheDocument();
  });

  it("shows primary and linked repository counts separately", () => {
    mockUseProject.mockReturnValue({
      data: {
        ...mockProject,
        sourceControlSummary: [
          { ...mockProject.sourceControlSummary[0], repositoryCount: 0, linkedRepositoryCount: 3 },
        ],
      },
      isLoading: false,
    });

    render(<ProjectDetail />);

    expect(screen.getByText(/0 repos · 3 linked/)).toBeInTheDocument();
  });

  it("omits the linked suffix when there are no secondary links", () => {
    render(<ProjectDetail />);

    expect(screen.getByText(/2 repos/)).toBeInTheDocument();
    expect(screen.queryByText(/· \d+ linked/)).not.toBeInTheDocument();
  });

  it("renders issue throughput summary when available", () => {
    render(<ProjectDetail />);

    expect(screen.getByText("Issue Throughput")).toBeInTheDocument();
    expect(screen.getByText("State Changes")).toBeInTheDocument();
    expect(screen.getByText("8")).toBeInTheDocument();
  });

  it("renders repositories section on the overview", () => {
    render(<ProjectDetail />);

    expect(screen.getByText("Repositories")).toBeInTheDocument();
  });

  it("renders Leaderboard section on the overview", () => {
    mockHasRole.mockReturnValue(true);
    render(<ProjectDetail />);

    expect(screen.getByText("Leaderboard")).toBeInTheDocument();
  });

  it("navigates to settings when Settings menu item is clicked", async () => {
    mockHasRole.mockReturnValue(true);
    const user = userEvent.setup();
    render(<ProjectDetail />);

    await user.click(screen.getByRole("button", { name: /project actions/i }));
    await user.click(screen.getByText("Settings"));

    expect(mockNavigate).toHaveBeenCalledWith("/projects/proj-1/settings");
  });

  describe("Events tab export limit caption (AIX-847)", () => {
    afterEach(() => {
      // The active tab lives in the URL query string; don't leak it into later tests.
      window.history.replaceState({}, "", "/");
    });

    async function openEventsTab() {
      const user = userEvent.setup();
      render(<ProjectDetail />);
      await user.click(screen.getByRole("tab", { name: /events/i }));
    }

    it("shows the caption with the effective limit to an owner", async () => {
      mockHasRole.mockReturnValue(true);
      mockUseEventsSummary.mockReturnValue({ data: { exportMaxRows: 50000 } });
      await openEventsTab();
      expect(screen.getByTestId("export-limit-hint")).toHaveTextContent("50,000 events");
    });

    it("falls back to the generic caption when the summary has no limit", async () => {
      mockHasRole.mockReturnValue(true);
      await openEventsTab();
      expect(screen.getByTestId("export-limit-hint")).toHaveTextContent("a limited number of events");
    });

    it("renders no caption for a non-owner", async () => {
      await openEventsTab();
      expect(screen.queryByTestId("export-limit-hint")).not.toBeInTheDocument();
    });
  });

  describe("Project actions menu (AIX-501)", () => {
    it("hides the actions menu for a viewer / non-owner", () => {
      // Default: hasRole false, current user is not an owner member.
      render(<ProjectDetail />);

      expect(screen.queryByRole("button", { name: /project actions/i })).not.toBeInTheDocument();
    });

    it("hides the actions menu for a plain project member who is not an owner", () => {
      // user-2 is in mockMembers with role "member" (not owner), hasRole returns false.
      mockUseCurrentUser.mockReturnValue({ data: { id: "user-2", globalAdmin: false }, isLoading: false });
      render(<ProjectDetail />);

      expect(screen.queryByRole("button", { name: /project actions/i })).not.toBeInTheDocument();
    });

    it("shows the actions menu for an org owner", () => {
      mockHasRole.mockReturnValue(true);
      render(<ProjectDetail />);

      expect(screen.getByRole("button", { name: /project actions/i })).toBeInTheDocument();
    });

    it("shows the actions menu for a project owner member", () => {
      // user-1 is in mockMembers with role "owner".
      mockUseCurrentUser.mockReturnValue({ data: { id: "user-1", globalAdmin: false }, isLoading: false });
      render(<ProjectDetail />);

      expect(screen.getByRole("button", { name: /project actions/i })).toBeInTheDocument();
    });

    it("shows a toast with the server's validation message when delete is blocked by dependent records", async () => {
      mockHasRole.mockReturnValue(true);
      mockUseDeleteProject.mockReturnValue({
        mutateAsync: vi.fn().mockRejectedValue(
          new ApiError("Validation error", 422, {
            error: "Unprocessable Entity",
            errors: { base: [ "Cannot delete record because dependent tool events exist" ] },
          })
        ),
      });
      vi.spyOn(window, "confirm").mockReturnValue(true);
      const user = userEvent.setup();
      render(<ProjectDetail />);

      await user.click(screen.getByRole("button", { name: /project actions/i }));
      await user.click(screen.getByText("Delete project"));

      await waitFor(() => {
        expect(toast.error).toHaveBeenCalledWith("Cannot delete record because dependent tool events exist");
      });
      expect(mockNavigate).not.toHaveBeenCalledWith("/projects");
    });
  });

  describe("Events tab Repository filter", () => {
    const mkRepo = (id: string, fullName: string) => ({
      id, provider: "github", name: fullName, fullName, url: null, isActive: true, lastSyncAt: null, isPrimary: false,
    });
    const lastEventsParams = () => mockUseEvents.mock.calls.at(-1)?.[1];

    // Switching tabs writes ?tab=events to the shared jsdom URL; reset it for later tests.
    afterEach(() => window.history.replaceState({}, "", "/"));

    async function openEventsFilters() {
      const user = userEvent.setup();
      await user.click(screen.getByRole("tab", { name: "Events" }));
      await user.click(screen.getByRole("button", { name: "Filter" }));
      return user;
    }

    it("hides the Repository filter when the project has a single repository", async () => {
      mockUseProjectRepositories.mockReturnValue({ data: [mkRepo("r1", "org/one")], isLoading: false });
      render(<ProjectDetail />);
      await openEventsFilters();

      expect(screen.queryByRole("menuitem", { name: "Repository" })).not.toBeInTheDocument();
      expect(lastEventsParams().repository_id).toBeUndefined();
    });

    it("shows the filter for 2+ repositories and sends repository_id to the list and export", async () => {
      const exportEvents = vi.fn().mockResolvedValue({});
      mockUseExportEvents.mockReturnValue({ exportEvents, isExporting: false });
      mockHasRole.mockReturnValue(true);
      mockUseProjectRepositories.mockReturnValue({
        data: [mkRepo("r1", "org/one"), mkRepo("r2", "org/two")],
        isLoading: false,
      });
      mockUseEvents.mockReturnValue({ data: { data: [], meta: { total_pages: 3, total_count: 60 } }, isLoading: false });
      render(<ProjectDetail />);
      const user = userEvent.setup();
      await user.click(screen.getByRole("tab", { name: "Events" }));
      await user.click(screen.getByRole("button", { name: "Next" }));
      expect(lastEventsParams().page).toBe(2);
      await user.click(screen.getByRole("button", { name: "Filter" }));

      expect(screen.queryByRole("menuitem", { name: "Project" })).not.toBeInTheDocument();
      await user.click(screen.getByRole("menuitem", { name: "Repository" }));
      await pick(user, await screen.findByRole("menuitemcheckbox", { name: "org/two" }));
      expect(lastEventsParams().repository_id).toBe("r2");
      expect(lastEventsParams().page).toBe(1);

      await user.keyboard("{Escape}");
      await user.click(screen.getByRole("button", { name: /export/i }));
      expect(exportEvents.mock.calls[0][0].repository_id).toBe("r2");

      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(screen.getByRole("menuitem", { name: "Repository" }));
      await pick(user, await screen.findByRole("menuitemcheckbox", { name: "No repository" }));
      expect(lastEventsParams().repository_id).toBe("none");
    });
  });

  describe("Repository controls RBAC (AIX-501)", () => {
    const repos = [
      { id: "repo-1", provider: "github", name: "repo", fullName: "org/repo", url: "https://github.com/org/repo", isActive: true, lastSyncAt: null, isPrimary: true },
    ];

    it("hides Connect Repository and Disconnect for a viewer / non-owner", () => {
      mockUseProjectRepositories.mockReturnValue({ data: repos, isLoading: false });
      render(<ProjectDetail />);

      expect(screen.queryByRole("button", { name: /connect repository/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /disconnect/i })).not.toBeInTheDocument();
    });

    it("shows Connect Repository and Disconnect for an org owner", () => {
      mockHasRole.mockReturnValue(true);
      mockUseProjectRepositories.mockReturnValue({ data: repos, isLoading: false });
      render(<ProjectDetail />);

      expect(screen.getByRole("button", { name: /connect repository/i })).toBeInTheDocument();
      expect(screen.getByRole("button", { name: /disconnect/i })).toBeInTheDocument();
    });
  });

  it("renders breadcrumb with Projects link and project name", () => {
    render(<ProjectDetail />);

    expect(screen.getByRole("link", { name: "Projects" })).toBeInTheDocument();
    expect(screen.getAllByText("My Project").length).toBeGreaterThanOrEqual(1);
  });

  describe("Tab navigation", () => {
    it("renders Events tab trigger", () => {
      render(<ProjectDetail />);

      expect(screen.getByRole("tab", { name: "Events" })).toBeInTheDocument();
    });

    it("renders Members tab trigger when user is a project member", () => {
      // user-1 is in mockMembers with role "owner"
      mockUseCurrentUser.mockReturnValue({ data: { id: "user-1", globalAdmin: false }, isLoading: false });
      render(<ProjectDetail />);

      expect(screen.getByRole("tab", { name: "Members" })).toBeInTheDocument();
    });

    it("renders Members tab when project is loaded (access implies membership)", () => {
      // Any user who can load the project sees the Members tab (policy scope enforces access)
      render(<ProjectDetail />);

      expect(screen.getByRole("tab", { name: "Members" })).toBeInTheDocument();
    });

    it("renders Integrations tab for project member role (read-only view)", () => {
      // Members see Integrations in read-only mode per F7-S5 spec
      mockUseCurrentUser.mockReturnValue({ data: { id: "user-2", globalAdmin: false }, isLoading: false });
      render(<ProjectDetail />);

      expect(screen.getByRole("tab", { name: "Integrations" })).toBeInTheDocument();
    });

    describe("Members tab controls (canManageMembers)", () => {
      beforeEach(() => {
        // BrowserRouter reads the real URL; open the Members tab directly.
        window.history.replaceState({}, "", "/?tab=members");
      });

      afterEach(() => {
        window.history.replaceState({}, "", "/");
      });

      it("shows Add Member for a project owner who is not an org owner (US 41)", async () => {
        // user-1 holds the project `owner` row; hasRole(["owner"]) is false (not an org owner).
        mockUseCurrentUser.mockReturnValue({ data: { id: "user-1", globalAdmin: false }, isLoading: false });
        render(<ProjectDetail />);

        expect(await screen.findByText("Add Member")).toBeInTheDocument();
      });

      it("hides Add Member for a plain project member", async () => {
        mockUseCurrentUser.mockReturnValue({ data: { id: "user-2", globalAdmin: false }, isLoading: false });
        render(<ProjectDetail />);

        await screen.findByText("Alice Johnson");
        expect(screen.queryByText("Add Member")).not.toBeInTheDocument();
      });
    });

    it("renders Integrations tab for org owner", () => {
      mockHasRole.mockReturnValue(true);
      render(<ProjectDetail />);

      expect(screen.getByRole("tab", { name: "Integrations" })).toBeInTheDocument();
    });
  });

  describe("usage panels by project role (#83)", () => {
    const withRole = (currentUserRole?: "owner" | "member" | "viewer" | null) =>
      mockUseProject.mockReturnValue({
        data: { ...mockProject, currentUserRole },
        isLoading: false,
        isFetching: false,
        isFetchedAfterMount: true,
      });
    const lastArg = (m: ReturnType<typeof vi.fn>, i: number) => m.mock.calls.at(-1)?.[i];
    const expectEnabled = (value: boolean) => {
      expect(lastArg(mockUseProjectStats, 2)).toBe(value);
      expect(lastArg(mockUseProjectDailyByTool, 3)).toBe(value);
      expect(lastArg(mockUseProjectStatsByRepository, 2)).toBe(value);
    };
    const expectPanels = (visible: boolean) => {
      for (const text of ["Total Events", "Total Cost", "Total Tokens", "Most Used Tool", "Source Control Activity", "Usage by Repository"]) {
        if (visible) expect(screen.getByText(text)).toBeInTheDocument();
        else expect(screen.queryByText(text)).not.toBeInTheDocument();
      }
    };

    beforeEach(() => {
      mockUseProjectDailyByTool.mockReturnValue({
        data: { data: [{ date: "2026-06-01", claude_code: 5 }], tools: ["claude_code"], granularity: "day" },
        isLoading: false,
      });
    });

    it("hides usage panels and disables usage queries for a PM (member)", () => {
      withRole("member");
      render(<ProjectDetail />);

      expectPanels(false);
      expect(screen.queryByText("Usage by Tool")).not.toBeInTheDocument();
      expect(screen.queryByRole("combobox")).not.toBeInTheDocument();
      expect(screen.getAllByText("Repositories").length).toBeGreaterThan(0);
      expectEnabled(false);
    });

    it.each(["owner", "viewer"] as const)("shows usage panels for project role %s", (role) => {
      withRole(role);
      render(<ProjectDetail />);

      expectPanels(true);
      expect(screen.getByText("Usage by Tool")).toBeInTheDocument();
      expectEnabled(true);
    });

    it("shows usage panels for an org owner who is a project member", () => {
      mockHasRole.mockReturnValue(true);
      withRole("owner");
      render(<ProjectDetail />);

      expectPanels(true);
      expectEnabled(true);
    });

    it.each([undefined, null])("fails open when currentUserRole is %s", (role) => {
      withRole(role);
      render(<ProjectDetail />);

      expectPanels(true);
      expectEnabled(true);
    });

    it("shows the full overview on a project where the user is PO and the reduced one where PM (AC4)", () => {
      withRole("owner");
      const { unmount } = render(<ProjectDetail />);
      expectPanels(true);
      unmount();

      withRole("member");
      render(<ProjectDetail />);
      expectPanels(false);
    });

    it("renders no usage panels and fires no usage queries while the project loads", () => {
      mockUseProject.mockReturnValue({ data: undefined, isLoading: true });
      render(<ProjectDetail />);

      expectPanels(false);
      expectEnabled(false);
    });
  });

  describe("GroupedBarChart integration", () => {
    it("calls useProjectDailyByTool with default 7-day range and day granularity", () => {
      render(<ProjectDetail />);

      expect(mockUseProjectDailyByTool).toHaveBeenCalledWith("proj-1", 7, "day", true);
    });

    it("renders chart when data is available", () => {
      mockUseProjectDailyByTool.mockReturnValue({
        data: {
          data: [{ date: "2026-06-01", claude_code: 5, Other: 0 }],
          tools: ["claude_code", "Other"],
          granularity: "day",
        },
        isLoading: false,
      });
      render(<ProjectDetail />);

      expect(screen.getByText("Usage by Tool")).toBeInTheDocument();
      expect(screen.getByText("Timezone: UTC")).toBeInTheDocument();
    });

    it("labels 7d date buckets without shifting them backward", () => {
      mockUseProjectDailyByTool.mockReturnValue({
        data: {
          data: [{ date: "2026-08-25", claude_code: 5 }],
          tools: ["claude_code"],
          granularity: "day",
        },
        isLoading: false,
      });

      render(<ProjectDetail />);

      expect(screen.getByText("Tue")).toBeInTheDocument();
      expect(screen.queryByText("Mon")).not.toBeInTheDocument();
    });

    it("calls useProjectDailyByTool with 365 days and month granularity for 1y range", async () => {
      const user = userEvent.setup();
      mockUseProjectDailyByTool.mockReturnValue({
        data: {
          data: [{ date: "2026-06-01", claude_code: 3, Other: 0 }],
          tools: ["claude_code", "Other"],
          granularity: "month",
        },
        isLoading: false,
      });
      render(<ProjectDetail />);

      const trigger = screen.getByRole("combobox");
      await user.click(trigger);
      const option = screen.getByRole("option", { name: "1 year" });
      await user.click(option);

      expect(mockUseProjectDailyByTool).toHaveBeenCalledWith("proj-1", 365, "month", true);
    });

    it("calls useProjectDailyByTool with 90 days and day granularity for 90d range", async () => {
      const user = userEvent.setup();
      mockUseProjectDailyByTool.mockReturnValue({
        data: {
          data: [{ date: "2026-03-06", claude_code: 1, Other: 0 }],
          tools: ["claude_code", "Other"],
          granularity: "day",
        },
        isLoading: false,
      });
      render(<ProjectDetail />);

      const trigger = screen.getByRole("combobox");
      await user.click(trigger);
      const option = screen.getByRole("option", { name: "90 days" });
      await user.click(option);

      expect(mockUseProjectDailyByTool).toHaveBeenCalledWith("proj-1", 90, "day", true);
    });
  });

  describe("Sync connectors action (AIX-833)", () => {
    it("calls syncConnectors and shows success toast on click", async () => {
      mockSyncConnectors.mockResolvedValue({ data: [{ id: "c1" }] });
      mockHasRole.mockReturnValue(true);
      const user = userEvent.setup();
      render(<ProjectDetail />);

      await user.click(screen.getByRole("button", { name: /project actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /sync connectors/i }));

      expect(mockSyncConnectors).toHaveBeenCalled();
      await waitFor(() => expect(toast.success).toHaveBeenCalledWith("Connector sync started"));
    });

    it("shows info toast when there are no active connectors to sync", async () => {
      mockSyncConnectors.mockResolvedValue({ data: [] });
      mockHasRole.mockReturnValue(true);
      const user = userEvent.setup();
      render(<ProjectDetail />);

      await user.click(screen.getByRole("button", { name: /project actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /sync connectors/i }));

      await waitFor(() =>
        expect(toast.info).toHaveBeenCalledWith("No active connectors to sync")
      );
    });

    it("shows error toast when sync fails", async () => {
      mockSyncConnectors.mockRejectedValue(new ApiError("Server Error", 500));
      mockHasRole.mockReturnValue(true);
      const user = userEvent.setup();
      render(<ProjectDetail />);

      await user.click(screen.getByRole("button", { name: /project actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /sync connectors/i }));

      await waitFor(() => expect(toast.error).toHaveBeenCalled());
    });

    it("disables the menu item and spins the icon while sync is pending", async () => {
      mockUseProjectSyncConnectors.mockReturnValue({ mutateAsync: mockSyncConnectors, isPending: true });
      mockHasRole.mockReturnValue(true);
      render(<ProjectDetail />);

      await screen.findByRole("button", { name: /project actions/i });
      const trigger = screen.getByRole("button", { name: /project actions/i });
      const user = userEvent.setup();
      await user.click(trigger);

      const menuItem = screen.getByRole("menuitem", { name: /sync connectors/i });
      expect(menuItem).toHaveAttribute("aria-disabled", "true");

      const icon = menuItem.querySelector("svg");
      expect(icon).toHaveClass("animate-spin");
    });
  });

  describe("Git remote attribution warning", () => {
    it("shows warning and settings link when git remote is missing (camelCase empty)", () => {
      mockUseProject.mockReturnValue({
        data: { ...mockProject, gitRemoteUrl: null, currentUserRole: "owner" },
        isLoading: false,
      });
      render(<ProjectDetail />);

      expect(screen.getByRole("alert")).toBeInTheDocument();
      expect(screen.getByText(/No git remote configured for CLI attribution/i)).toBeInTheDocument();
      const settingsLink = screen.getByRole("link", { name: /open project settings/i });
      expect(settingsLink).toHaveAttribute("href", "/projects/proj-1/settings");
    });

    it.each(["member", "viewer", null] as const)(
      "hides the warning when git remote is missing and the current user role is %s",
      (role) => {
        mockUseProject.mockReturnValue({
          data: { ...mockProject, gitRemoteUrl: null, currentUserRole: role },
          isLoading: false,
        });
        render(<ProjectDetail />);

        expect(screen.queryByText(/No git remote configured for CLI attribution/i)).not.toBeInTheDocument();
        expect(screen.queryByRole("link", { name: /open project settings/i })).not.toBeInTheDocument();
      },
    );
  });
  describe("Events tab export gating (FLOW-60)", () => {
    it.each(["member", "viewer"] as const)("hides Export for a project %s", async (role) => {
      mockUseCurrentUser.mockReturnValue({ data: { id: "user-2", globalAdmin: false }, isLoading: false });
      mockUseProject.mockReturnValue({
        data: { ...mockProject, currentUserRole: role },
        isLoading: false,
      });
      mockUseProjectMembers.mockReturnValue({
        data: [{ ...mockMembers[1], role }],
        isLoading: false,
      });
      const user = userEvent.setup();
      render(<ProjectDetail />);

      await user.click(screen.getByRole("tab", { name: "Events" }));

      expect(screen.queryByRole("button", { name: /export/i })).not.toBeInTheDocument();
      const actions = screen.getByTestId("event-filters-actions");
      expect(actions.children).toHaveLength(1);
      expect(actions.firstElementChild).toBe(screen.getByRole("button", { name: "Filter" }));
    });

    it("shows Export for the project owner", async () => {
      mockUseCurrentUser.mockReturnValue({ data: { id: "user-1", globalAdmin: false }, isLoading: false });
      const user = userEvent.setup();
      render(<ProjectDetail />);

      await user.click(screen.getByRole("tab", { name: "Events" }));

      const exportBtn = screen.getByRole("button", { name: /export/i });
      expect(exportBtn).toBeInTheDocument();
      // FLOW-334: same toolbar layout as /events — Filter first, Export after it, inside the shared cluster.
      const actions = screen.getByTestId("event-filters-actions");
      const filter = screen.getByRole("button", { name: "Filter" });
      expect(actions.firstElementChild).toBe(filter);
      expect(actions).toContainElement(exportBtn);
      expect(filter.compareDocumentPosition(exportBtn) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    });
  });
});
