import { describe, it, expect, vi, beforeEach } from "vitest";
import { act, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { toast } from "sonner";
import { ApiError } from "@/lib/api";
import { Events } from "./Events";

vi.mock("sonner", () => ({
  toast: { error: vi.fn(), success: vi.fn() },
}));

async function pick(user: ReturnType<typeof userEvent.setup>, el: HTMLElement) {
  el.focus();
  await user.keyboard("{Enter}");
}

// --- mocks ---

const mockHasRole = vi.fn();
let mockRole = "member";
const mockCurrentOrg = { id: "org-1", name: "Acme", slug: "acme", is_active: true };

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: mockCurrentOrg,
    hasRole: mockHasRole,
    currentRole: mockRole,
  }),
}));

const mockCurrentUser = vi.fn();
const mockEvents = vi.fn();
const mockProjects = vi.fn();
const mockOrgMembers = vi.fn();
const mockEventsSummary = vi.fn();
const mockExportEvents = vi.fn();
const mockProjectRepositories = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useCurrentUser: () => mockCurrentUser(),
  useEvents: (...args: unknown[]) => mockEvents(...args),
  useEvent: () => ({ data: undefined, isLoading: false }),
  useProjects: () => mockProjects(),
  useProjectRepositories: (...args: unknown[]) => mockProjectRepositories(...args),
  useOrganizationMembers: () => mockOrgMembers(),
  useEventsSummary: () => mockEventsSummary(),
  useExportEvents: (...args: unknown[]) => mockExportEvents(...args),
  EXPORT_FAILED_MESSAGE: "Export failed. Please try again.",
  queryKeys: {
    events: { all: (_id: string, _params: unknown) => ["organizations", _id, "events", _params] },
  },
}));

vi.mock("./UnattributedEvents", () => ({
  UnattributedEvents: () => <div data-testid="not-assigned-list" />,
}));

vi.mock("@/components/events/AttributionRunControl", () => ({
  AttributionRunControl: () => <button type="button">Run attribution now</button>,
}));

vi.mock("@/hooks/useWebSocket", () => ({
  useEventsPageUpdates: () => undefined,
}));

vi.mock("@tanstack/react-query", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@tanstack/react-query")>();
  return { ...actual, useQueryClient: () => ({ invalidateQueries: vi.fn() }) };
});

// The "orgMembers" cache is shared with Profile/Members pages, which fetch it
// for every role — so it can be populated even when the current user is not
// an owner/platform-admin. Assert that value stays non-empty in this test to
// prove Events.tsx itself (not the query) is what withholds it from EventFilters.
const sharedOrgMembers = [
  { id: "mem-1", user: { id: "user-1", email: "jane@example.com", name: "Jane Doe" } },
];

beforeEach(() => {
  vi.clearAllMocks();
  mockRole = "member";
  mockHasRole.mockReturnValue(false);
  mockCurrentUser.mockReturnValue({ data: { globalAdmin: false, super_admin: false }, isLoading: false });
  mockEvents.mockReturnValue({
    data: { data: [], meta: { total_pages: 1, total_count: 0 } },
    isLoading: false,
    isFetching: false,
    isError: false,
    refetch: vi.fn(),
  });
  mockProjects.mockReturnValue({ data: [] });
  mockProjectRepositories.mockReturnValue({ data: undefined });
  mockOrgMembers.mockReturnValue({ data: sharedOrgMembers });
  mockEventsSummary.mockReturnValue({ data: { byTool: {} } });
  mockExportEvents.mockReturnValue({ exportEvents: vi.fn(), isExporting: false });
});

function renderPage(path = "/events") {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Events />
    </MemoryRouter>
  );
}

async function openFilters() {
  const user = userEvent.setup();
  await user.click(screen.getByRole("button", { name: "Filter" }));
  return user;
}

const lastApiParams = () => mockEvents.mock.calls.at(-1)?.[1];

describe("Events page User filter gating", () => {
  it("hides the User filter sub-menu for a plain member, even with cached member data", async () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: false, super_admin: false }, isLoading: false });
    renderPage();

    await openFilters();

    expect(screen.queryByRole("menuitem", { name: "User" })).not.toBeInTheDocument();
  });

  it("shows the User filter sub-menu for an org owner", async () => {
    mockHasRole.mockReturnValue(true);
    renderPage();

    await openFilters();

    expect(screen.getByRole("menuitem", { name: "User" })).toBeInTheDocument();
  });

  it("shows the User filter sub-menu for a platform admin (non-owner)", async () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: true }, isLoading: false });
    renderPage();

    await openFilters();

    expect(screen.getByRole("menuitem", { name: "User" })).toBeInTheDocument();
  });
});

describe("Events page User filter deep-link gating (AIX-609)", () => {
  const deepLink = "/events?user_id=user-1&user_name=Jane%20Doe";

  it("strips a ?user_id= deep-link for a plain member (no chip, no user_id sent)", () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: false, super_admin: false }, isLoading: false });
    renderPage(deepLink);

    expect(screen.queryByText("Jane Doe")).not.toBeInTheDocument();
    expect(lastApiParams().user_id).toBeUndefined();
  });

  it("keeps the ?user_id= deep-link for an org owner (chip shown, user_id sent)", () => {
    mockHasRole.mockReturnValue(true);
    renderPage(deepLink);

    expect(screen.getByText("Jane Doe")).toBeInTheDocument();
    expect(lastApiParams().user_id).toBe("user-1");
  });

  it("keeps the ?user_id= deep-link for a platform admin (non-owner)", () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: true }, isLoading: false });
    renderPage(deepLink);

    expect(screen.getByText("Jane Doe")).toBeInTheDocument();
    expect(lastApiParams().user_id).toBe("user-1");
  });
});

describe("Events — Figma columns (AIX-745)", () => {
  it("does not render a Repository column on the All tab", () => {
    mockHasRole.mockReturnValue(true);
    renderPage();

    expect(screen.queryByRole("columnheader", { name: /repository/i })).not.toBeInTheDocument();
  });

  it("does not send repository_id even when the URL has it", () => {
    renderPage("/events?repository_id=repo-1");

    expect(lastApiParams().repository_id).toBeUndefined();
  });
});

describe("Events — URL filter hydration (AIX-565)", () => {
  it("hydrates projectIds and date range from a dashboard 'View all' deep-link", () => {
    renderPage("/events?project_id=proj-1&date_from=2026-07-01&date_to=2026-07-31");

    const params = lastApiParams();
    expect(params.project_id).toEqual(["proj-1"]);
    expect(params.start_date).toBe("2026-07-01");
    expect(params.end_date).toBe("2026-07-31");
  });

  it("hydrates the 'No Project' sentinel from project_id=none", () => {
    renderPage("/events?project_id=none");

    expect(lastApiParams().project_id).toEqual(["none"]);
  });

  it("leaves filters empty when no query params are present (unfiltered visit)", () => {
    renderPage("/events");

    const params = lastApiParams();
    expect(params.project_id).toBeUndefined();
    expect(params.start_date).toBeUndefined();
    expect(params.end_date).toBeUndefined();
  });
});

describe("Events — server-side search (AIX-589)", () => {
  it("passes debounced search text to useEvents (not client-side only)", async () => {
    const user = userEvent.setup();
    renderPage();

    await user.type(screen.getByPlaceholderText("Search"), "github");

    // Debounce is 350ms — wait until the list query picks up the value.
    await vi.waitFor(
      () => {
        expect(lastApiParams().search).toBe("github");
      },
      { timeout: 2000 }
    );
  });

  it("includes search in export params (immediate typed value)", async () => {
    mockHasRole.mockReturnValue(true);
    const exportEvents = vi.fn().mockResolvedValue({});
    mockExportEvents.mockReturnValue({ exportEvents, isExporting: false });
    const user = userEvent.setup();
    renderPage();

    await user.type(screen.getByPlaceholderText("Search"), "claude");
    await user.click(screen.getByRole("button", { name: /^export$/i }));

    await vi.waitFor(() => {
      expect(exportEvents).toHaveBeenCalledWith(
        expect.objectContaining({ search: "claude" }),
        expect.objectContaining({ onQueued: expect.any(Function) })
      );
    });
  });
});

describe("Events — Not Assigned tab attribution run (AIX-789)", () => {
  beforeEach(() => {
    mockHasRole.mockReturnValue(true);
  });

  it("puts Run attribution now in the tab row, above the filters, once Not Assigned is open", async () => {
    const user = userEvent.setup();
    renderPage();
    expect(screen.queryByRole("button", { name: "Run attribution now" })).not.toBeInTheDocument();

    await user.click(screen.getByRole("tab", { name: "Not Assigned" }));

    const runButton = screen.getByRole("button", { name: "Run attribution now" });
    const tabList = screen.getByRole("tablist");
    expect(tabList.parentElement?.parentElement).toContainElement(runButton);
    expect(runButton.compareDocumentPosition(screen.getByRole("button", { name: "Refresh" })) &
      Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });
});

describe("Events page export gating (FLOW-60)", () => {
  it("shows no Export button for a plain member or viewer", () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: false, super_admin: false }, isLoading: false });
    renderPage();

    expect(screen.queryByRole("button", { name: /download|export/i })).not.toBeInTheDocument();
  });

  it("shows the Export button for an org owner", () => {
    mockHasRole.mockReturnValue(true);
    renderPage();

    expect(screen.getByRole("button", { name: /^export$/i })).toBeInTheDocument();
  });

  it("shows Exporting… and disables the button while the export runs", () => {
    mockHasRole.mockReturnValue(true);
    mockExportEvents.mockReturnValue({ exportEvents: vi.fn(), isExporting: true });
    renderPage();

    expect(screen.getByRole("button", { name: "Exporting…" })).toBeDisabled();
    expect(screen.queryByRole("button", { name: /download/i })).not.toBeInTheDocument();
  });

  it("shows Preparing… once the export is queued", () => {
    mockHasRole.mockReturnValue(true);
    let onQueued: (() => void) | undefined;
    mockExportEvents.mockImplementation((_orgId: string, opts?: { onQueued?: () => void }) => {
      onQueued = opts?.onQueued;
      return { exportEvents: vi.fn(), isExporting: false };
    });
    renderPage();

    act(() => onQueued?.());

    expect(screen.getByRole("button", { name: "Preparing…" })).toBeDisabled();
  });
});

describe("Events toolbar layout (FLOW-334)", () => {
  beforeEach(() => {
    mockHasRole.mockReturnValue(true);
  });

  it("keeps Filter first in the shared actions cluster, with Export after it", () => {
    renderPage();
    const actions = screen.getByTestId("event-filters-actions");
    const filter = screen.getByRole("button", { name: "Filter" });
    expect(actions.firstElementChild).toBe(filter);
    expect(filter.compareDocumentPosition(screen.getByRole("button", { name: /^export$/i })) &
      Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });

  it("keeps Filter first on the Not Assigned tab", async () => {
    const user = userEvent.setup();
    renderPage();
    await user.click(screen.getByRole("tab", { name: "Not Assigned" }));
    const actions = screen.getByTestId("event-filters-actions");
    expect(actions.firstElementChild).toBe(screen.getByRole("button", { name: "Filter" }));
  });
});

describe("Events — User column visibility (FLOW-237)", () => {
  const eventsWithAuthor = {
    data: {
      data: [
        {
          id: "e1",
          tool_name: "Edit",
          risk_level: "low",
          created_at: "2026-11-18T10:00:00Z",
          user: { id: "user-2", name: "Pat Colleague", email: "pat@example.com" },
        },
      ],
      meta: { total_pages: 1, total_count: 1 },
    },
    isLoading: false,
    isFetching: false,
    isError: false,
    refetch: vi.fn(),
  };

  beforeEach(() => {
    mockEvents.mockReturnValue(eventsWithAuthor);
  });

  const userHeader = () => screen.queryByRole("columnheader", { name: "User" });

  it("shows the column with author names to a project owner who is an org member", () => {
    mockProjects.mockReturnValue({ data: [{ id: "p1", currentUserRole: "owner" }] });
    renderPage();

    expect(userHeader()).toBeInTheDocument();
    expect(screen.getByText("Pat Colleague")).toBeInTheDocument();
  });

  it("hides the column for a project member who owns no project", () => {
    mockProjects.mockReturnValue({ data: [{ id: "p1", currentUserRole: "member" }] });
    renderPage();

    expect(userHeader()).not.toBeInTheDocument();
  });

  it("hides the column for a viewer", () => {
    mockRole = "viewer";
    mockProjects.mockReturnValue({ data: [{ id: "p1", currentUserRole: "viewer" }] });
    renderPage();

    expect(userHeader()).not.toBeInTheDocument();
  });

  it("hides the column for a member while projects are still loading, without crashing", () => {
    mockProjects.mockReturnValue({ data: undefined });
    renderPage();

    expect(userHeader()).not.toBeInTheDocument();
  });

  it("shows the column for an org owner without waiting for projects", () => {
    mockRole = "owner";
    mockProjects.mockReturnValue({ data: undefined });
    renderPage();

    expect(userHeader()).toBeInTheDocument();
  });

  it("shows the column for a super admin with no owned projects", () => {
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: true }, isLoading: false });
    mockProjects.mockReturnValue({ data: [] });
    renderPage();

    expect(userHeader()).toBeInTheDocument();
  });

  it("keeps the user_id deep-link stripped for a project owner (AIX-609)", () => {
    mockProjects.mockReturnValue({ data: [{ id: "p1", currentUserRole: "owner" }] });
    renderPage("/events?user_id=user-2&user_name=Pat");

    expect(lastApiParams().user_id).toBeUndefined();
    expect(userHeader()).toBeInTheDocument();
  });
});

describe("Events — export limit toast and hint (AIX-847)", () => {
  const limitMessage = "Too many events (more than 25,000). Narrow the date range or add filters.";

  async function clickDownloadWith(error: unknown) {
    mockHasRole.mockReturnValue(true);
    mockExportEvents.mockReturnValue({ exportEvents: vi.fn().mockRejectedValue(error), isExporting: false });
    const user = userEvent.setup();
    renderPage();
    await user.click(screen.getByRole("button", { name: /^export$/i }));
  }

  it("toasts the server's limit message verbatim", async () => {
    await clickDownloadWith(
      new ApiError(limitMessage, 422, { error: "export_limit_exceeded", message: limitMessage, limit: 25000 })
    );
    await vi.waitFor(() => expect(toast.error).toHaveBeenCalledWith(limitMessage));
  });

  it("falls back to the generic message when the 422 has no JSON message", async () => {
    await clickDownloadWith(new ApiError("Unprocessable", 422, null));
    await vi.waitFor(() => expect(toast.error).toHaveBeenCalledTimes(1));
    expect(toast.error).not.toHaveBeenCalledWith(limitMessage);
    expect(vi.mocked(toast.error).mock.calls[0][0]).toMatch(/export failed/i);
  });

  it("shows a visible limit caption with the effective limit to an owner", () => {
    mockHasRole.mockReturnValue(true);
    mockEventsSummary.mockReturnValue({ data: { byTool: {}, exportMaxRows: 50000 } });
    renderPage();
    expect(screen.getByTestId("export-limit-hint")).toHaveTextContent("50,000 events");
  });

  it("falls back to the generic caption when the summary has no limit", () => {
    mockHasRole.mockReturnValue(true);
    mockEventsSummary.mockReturnValue({ data: undefined });
    renderPage();
    expect(screen.getByTestId("export-limit-hint")).toHaveTextContent("a limited number of events");
    expect(screen.getByRole("button", { name: /^export$/i })).toBeEnabled();
  });

  it("renders no caption for roles without the Download button", () => {
    mockHasRole.mockReturnValue(false);
    renderPage();
    expect(screen.queryByTestId("export-limit-hint")).not.toBeInTheDocument();
  });
});

describe("Events — Repository filter", () => {
  const repoA = { id: "repo-a", name: "a", fullName: "org/a" };
  const repoB = { id: "repo-b", name: "b", fullName: "org/b" };
  const twoRepos = [repoA, repoB];

  beforeEach(() => {
    mockHasRole.mockReturnValue(true);
    mockProjects.mockReturnValue({
      data: [
        { id: "proj-1", name: "Alpha" },
        { id: "proj-2", name: "Beta" },
      ],
    });
    mockProjectRepositories.mockImplementation((projectId: string) => ({
      data: projectId === "proj-1" ? twoRepos : projectId === "proj-2" ? [repoA] : undefined,
    }));
  });

  const hasRepositoryMenu = () => screen.queryByRole("menuitem", { name: "Repository" });

  it("hides the control when no project is chosen", async () => {
    renderPage();
    await openFilters();
    expect(hasRepositoryMenu()).not.toBeInTheDocument();
  });

  it("hides the control for a project with a single repository", async () => {
    renderPage("/events?project_id=proj-2");
    await openFilters();
    expect(hasRepositoryMenu()).not.toBeInTheDocument();
  });

  it("hides the control for the 'No Project' sentinel", async () => {
    renderPage("/events?project_id=none");
    await openFilters();
    expect(hasRepositoryMenu()).not.toBeInTheDocument();
    expect(mockProjectRepositories).not.toHaveBeenCalledWith("none");
  });

  it("hides the control and sends no repository_id while repositories are loading or failed", async () => {
    mockProjectRepositories.mockReturnValue({ data: undefined });
    renderPage("/events?project_id=proj-1");
    await openFilters();
    expect(hasRepositoryMenu()).not.toBeInTheDocument();
    expect(lastApiParams().repository_id).toBeUndefined();
  });

  it("shows the control for a project with 2+ repositories, 'No repository' last", async () => {
    renderPage("/events?project_id=proj-1");
    const user = await openFilters();
    await user.click(screen.getByRole("menuitem", { name: "Repository" }));
    const items = await screen.findAllByRole("menuitemcheckbox");
    const labels = items.map((i) => i.textContent);
    expect(labels).toEqual(expect.arrayContaining(["org/a", "org/b", "No repository"]));
    expect(labels.at(-1)).toBe("No repository");
  });

  it("sends the repository UUID when a repository is selected and passes it to export", async () => {
    const exportEvents = vi.fn().mockResolvedValue(undefined);
    mockExportEvents.mockReturnValue({ exportEvents, isExporting: false });
    renderPage("/events?project_id=proj-1");
    const user = await openFilters();
    await user.click(screen.getByRole("menuitem", { name: "Repository" }));
    await pick(user, await screen.findByRole("menuitemcheckbox", { name: "org/b" }));
    expect(lastApiParams().repository_id).toBe("repo-b");
    expect(screen.getByText("Repository:")).toBeInTheDocument();

    await user.keyboard("{Escape}");
    await user.click(screen.getByRole("button", { name: /^export$/i }));
    expect(exportEvents.mock.calls[0][0].repository_id).toBe("repo-b");
  });

  it("sends repository_id=none for 'No repository' and resets page to 1", async () => {
    mockEvents.mockReturnValue({
      data: { data: [], meta: { total_pages: 3, total_count: 60 } },
      isLoading: false,
      isFetching: false,
      isError: false,
      refetch: vi.fn(),
    });
    renderPage("/events?project_id=proj-1");
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "Next" }));
    expect(lastApiParams().page).toBe(2);

    await user.click(screen.getByRole("button", { name: "Filter" }));
    await user.click(screen.getByRole("menuitem", { name: "Repository" }));
    await pick(user, await screen.findByRole("menuitemcheckbox", { name: "No repository" }));
    expect(lastApiParams().repository_id).toBe("none");
    expect(lastApiParams().page).toBe(1);
    await user.keyboard("{Escape}");
    expect(screen.getByRole("button", { name: "Remove Repository filter" })).toBeInTheDocument();
  });

  it("resets the repository when a second project is checked", async () => {
    renderPage("/events?project_id=proj-1");
    const user = await openFilters();
    await user.click(screen.getByRole("menuitem", { name: "Repository" }));
    await pick(user, await screen.findByRole("menuitemcheckbox", { name: "org/a" }));
    expect(lastApiParams().repository_id).toBe("repo-a");

    await user.keyboard("{Escape}");
    await user.click(screen.getByRole("button", { name: "Filter" }));
    await user.click(screen.getByRole("menuitem", { name: "Project" }));
    await pick(user, await screen.findByRole("menuitemcheckbox", { name: "Beta" }));
    expect(lastApiParams().repository_id).toBeUndefined();
  });

  it("resets to all when the selected repository disappears from the project", async () => {
    const { rerender } = renderPage("/events?project_id=proj-1");
    const user = await openFilters();
    await user.click(screen.getByRole("menuitem", { name: "Repository" }));
    await pick(user, await screen.findByRole("menuitemcheckbox", { name: "org/b" }));
    expect(lastApiParams().repository_id).toBe("repo-b");

    mockProjectRepositories.mockImplementation(() => ({ data: [repoA, { id: "repo-c", name: "c", fullName: "org/c" }] }));
    rerender(
      <MemoryRouter initialEntries={["/events?project_id=proj-1"]}>
        <Events />
      </MemoryRouter>,
    );
    expect(lastApiParams().repository_id).toBeUndefined();
  });

  it("resets the repository when switching to the Not Assigned tab", async () => {
    renderPage("/events?project_id=proj-1");
    const user = await openFilters();
    await user.click(screen.getByRole("menuitem", { name: "Repository" }));
    await pick(user, await screen.findByRole("menuitemcheckbox", { name: "org/a" }));
    await user.keyboard("{Escape}");
    await user.click(screen.getByRole("tab", { name: "Not Assigned" }));
    await user.click(screen.getByRole("tab", { name: "All" }));
    expect(lastApiParams().repository_id).toBeUndefined();
  });
});
