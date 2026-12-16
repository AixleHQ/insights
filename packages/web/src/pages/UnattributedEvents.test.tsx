import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { UnattributedEvents } from "./UnattributedEvents";

// --- mocks ---

const mockHasRole = vi.fn();
const mockCurrentOrg = { id: "org-1", name: "Acme", slug: "acme", is_active: true };

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: mockCurrentOrg,
    hasRole: mockHasRole,
  }),
}));

const mockCurrentUser = vi.fn();
const mockUnattributedEvents = vi.fn();
const mockOrgMembers = vi.fn();
const mockAttributeEvent = vi.fn();
const mockBulkAttributeEvents = vi.fn();
const mockEventsUnmappedActors = vi.fn();
const mockEventsMapActor = vi.fn();
const mockAttributionStatus = vi.fn();
const mockRunAttribution = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useCurrentUser: () => mockCurrentUser(),
  useUnattributedEvents: () => mockUnattributedEvents(),
  useOrganizationMembers: () => mockOrgMembers(),
  useAttributeEvent: () => mockAttributeEvent(),
  useBulkAttributeEvents: () => mockBulkAttributeEvents(),
  useEventsUnmappedActors: () => mockEventsUnmappedActors(),
  useEventsMapActor: () => mockEventsMapActor(),
  useAttributionStatus: () => mockAttributionStatus(),
  useRunAttribution: () => mockRunAttribution(),
  queryKeys: {
    events: {
      unattributed: (_id: string) => ["events", "unattributed", _id],
      unmappedActors: (_id: string) => ["events", "unmapped_actors", _id],
      attributionStatus: (_id: string) => ["events", "attribution_status", _id],
    },
  },
}));

vi.mock("@tanstack/react-query", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@tanstack/react-query")>();
  return { ...actual, useQueryClient: () => ({ invalidateQueries: vi.fn() }) };
});

// --- helpers ---

function makeClient() {
  return new QueryClient({ defaultOptions: { queries: { retry: false } } });
}

function renderPage(embedded = false) {
  return render(
    <QueryClientProvider client={makeClient()}>
      <MemoryRouter initialEntries={["/events/unattributed"]}>
        <Routes>
          <Route path="/events/unattributed" element={<UnattributedEvents embedded={embedded} />} />
          <Route path="/events" element={<div data-testid="events-page">events</div>} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>
  );
}

// --- default mock state ---

beforeEach(() => {
  vi.clearAllMocks();
  mockHasRole.mockReturnValue(false);
  mockCurrentUser.mockReturnValue({ data: { globalAdmin: false, super_admin: false }, isLoading: false });
  mockUnattributedEvents.mockReturnValue({
    data: { data: [], meta: { current_page: 1, total_pages: 1, total_count: 0, per_page: 25 } },
    isLoading: false,
    isFetching: false,
  });
  mockOrgMembers.mockReturnValue({ data: [] });
  mockAttributeEvent.mockReturnValue({ mutateAsync: vi.fn(), isPending: false });
  mockBulkAttributeEvents.mockReturnValue({ mutateAsync: vi.fn(), isPending: false });
  mockEventsUnmappedActors.mockReturnValue({ data: [], isLoading: false });
  mockEventsMapActor.mockReturnValue({ mutateAsync: vi.fn(), isPending: false });
  mockAttributionStatus.mockReturnValue({ data: undefined });
  mockRunAttribution.mockReturnValue({ mutate: vi.fn(), isPending: false });
});

// --- tests ---

describe("UnattributedEvents access gate", () => {
  it("redirects member to /events", () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: false }, isLoading: false });
    renderPage();
    expect(screen.getByTestId("events-page")).toBeInTheDocument();
    expect(screen.queryByText("Not Assigned")).not.toBeInTheDocument();
  });

  it("renders page for org owner", () => {
    mockHasRole.mockReturnValue(true);
    renderPage();
    expect(screen.getByText("Not Assigned")).toBeInTheDocument();
    expect(screen.queryByTestId("events-page")).not.toBeInTheDocument();
  });

  it("renders page for platform admin (non-owner)", () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: { globalAdmin: true }, isLoading: false });
    renderPage();
    expect(screen.getByText("Not Assigned")).toBeInTheDocument();
    expect(screen.queryByTestId("events-page")).not.toBeInTheDocument();
  });

  it("shows skeleton while platform-admin status is loading (does not redirect)", () => {
    mockHasRole.mockReturnValue(false);
    mockCurrentUser.mockReturnValue({ data: undefined, isLoading: true });
    renderPage();
    expect(screen.getByText("Not Assigned")).toBeInTheDocument();
    expect(screen.queryByTestId("events-page")).not.toBeInTheDocument();
  });
});

describe("UnattributedEvents empty state", () => {
  it("shows empty state when all events are attributed", () => {
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: { data: [], meta: { current_page: 1, total_pages: 1, total_count: 0, per_page: 25 } },
      isLoading: false,
      isFetching: false,
    });
    renderPage();
    expect(screen.getByText("All events are attributed")).toBeInTheDocument();
    expect(
      screen.getByText("Every event has been assigned to a team member — great job!")
    ).toBeInTheDocument();
  });
});

describe("UnattributedEvents help card", () => {
  beforeEach(() => {
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: [{ id: "e1", timestamp: "2026-01-01T00:00:00Z", tool: "github", user_id: null }],
      isLoading: false,
      isFetching: false,
      meta: { total: 1 },
    });
  });

  it("does not mention Tool Accounts as an attribution fix", () => {
    renderPage();
    expect(screen.queryByText(/Settings → Tool Accounts/i)).not.toBeInTheDocument();
    expect(screen.queryByText(/link their tool account/i)).not.toBeInTheDocument();
  });

  it("names the git author email cause", () => {
    renderPage();
    expect(screen.getByText(/Git author email doesn't match a member/i)).toBeInTheDocument();
  });

  it("names the AWS identity cause in plain language", () => {
    renderPage();
    expect(screen.getByText(/AWS identity isn't an email/i)).toBeInTheDocument();
  });

  it("mentions inviting missing members", () => {
    renderPage();
    expect(screen.getByText(/Settings → Members/i)).toBeInTheDocument();
  });

  it("mentions manual assignment", () => {
    renderPage();
    expect(screen.getByText(/assign events manually/i)).toBeInTheDocument();
  });

  it("says automatic matching is retried hourly only for the last 7 days", () => {
    renderPage();
    expect(screen.getByText(/retried every hour for events from the last 7 days/i)).toBeInTheDocument();
    expect(screen.getByText(/Older events are not retried/i)).toBeInTheDocument();
  });

  it("offers the manual attribution run on the standalone page", () => {
    renderPage();
    expect(screen.getAllByRole("button", { name: /Run attribution now/i })).toHaveLength(1);
  });

  it("leaves the manual attribution run to the Events filter row when embedded", () => {
    renderPage(true);
    expect(screen.queryByRole("button", { name: /Run attribution now/i })).not.toBeInTheDocument();
  });

  it("still shows the help card when embedded on Events → Not Assigned", () => {
    renderPage(true);
    expect(screen.getByText("Why are events not assigned?")).toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: "Not Assigned" })).not.toBeInTheDocument();
    expect(screen.queryByText(/Settings → Tool Accounts/i)).not.toBeInTheDocument();
  });
});

describe("UnattributedEvents pagination", () => {
  it("badge shows total_count from meta, not the page array length", () => {
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: {
        data: [
          { id: "e1", toolName: "cursor", riskLevel: "low", createdAt: new Date().toISOString() },
        ],
        meta: { current_page: 1, total_pages: 10, total_count: 247, per_page: 25 },
      },
      isLoading: false,
      isFetching: false,
    });
    renderPage();
    expect(screen.getByText(/247 not assigned/)).toBeInTheDocument();
  });

  it("badge does not equal page-array length when total exceeds page size", () => {
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: {
        data: Array.from({ length: 25 }, (_, i) => ({
          id: `e${i}`,
          toolName: "cursor",
          riskLevel: "low",
          createdAt: new Date().toISOString(),
        })),
        meta: { current_page: 1, total_pages: 10, total_count: 247, per_page: 25 },
      },
      isLoading: false,
      isFetching: false,
    });
    renderPage();
    expect(screen.queryByText(/^25 not assigned/)).not.toBeInTheDocument();
    expect(screen.getByText(/247 not assigned/)).toBeInTheDocument();
  });

  it("shows Previous and Next buttons when total_pages > 1", () => {
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: {
        data: [{ id: "e1", toolName: "cursor", riskLevel: "low", createdAt: new Date().toISOString() }],
        meta: { current_page: 1, total_pages: 3, total_count: 75, per_page: 25 },
      },
      isLoading: false,
      isFetching: false,
    });
    renderPage();
    expect(screen.getByRole("button", { name: "Previous" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Next" })).toBeInTheDocument();
  });

  it("Previous is disabled on page 1 and Next is enabled", () => {
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: {
        data: [{ id: "e1", toolName: "cursor", riskLevel: "low", createdAt: new Date().toISOString() }],
        meta: { current_page: 1, total_pages: 3, total_count: 75, per_page: 25 },
      },
      isLoading: false,
      isFetching: false,
    });
    renderPage();
    expect(screen.getByRole("button", { name: "Previous" })).toBeDisabled();
    expect(screen.getByRole("button", { name: "Next" })).not.toBeDisabled();
  });

  it("Next is disabled after navigating to the last page", async () => {
    const { default: userEvent } = await import("@testing-library/user-event");
    const user = userEvent.setup();
    mockHasRole.mockReturnValue(true);
    mockUnattributedEvents.mockReturnValue({
      data: {
        data: [{ id: "e1", toolName: "cursor", riskLevel: "low", createdAt: new Date().toISOString() }],
        meta: { current_page: 1, total_pages: 2, total_count: 50, per_page: 25 },
      },
      isLoading: false,
      isFetching: false,
    });
    renderPage();
    await user.click(screen.getByRole("button", { name: "Next" }));
    expect(screen.getByRole("button", { name: "Next" })).toBeDisabled();
    expect(screen.getByRole("button", { name: "Previous" })).not.toBeDisabled();
  });
});

describe("UnattributedEvents unmapped connector identities panel (AIX-637 tier 2)", () => {
  beforeEach(() => {
    mockHasRole.mockReturnValue(true);
  });

  it("does not render the panel when there are no unmapped actors", () => {
    mockEventsUnmappedActors.mockReturnValue({ data: [], isLoading: false });
    renderPage();
    expect(screen.queryByText("Unlinked connector identities")).not.toBeInTheDocument();
  });

  it("renders one row per unmapped actor, ranked as returned by the API", () => {
    mockEventsUnmappedActors.mockReturnValue({
      data: [
        { identifier: "octocat", tool_name: "github", event_count: 3, candidate_user_id: null },
        { identifier: "557058:abc-123", tool_name: "bitbucket", event_count: 1, candidate_user_id: null },
      ],
      isLoading: false,
    });
    renderPage();

    expect(screen.getByText("Unlinked connector identities")).toBeInTheDocument();
    expect(screen.getByText("octocat")).toBeInTheDocument();
    expect(screen.getByText("557058:abc-123")).toBeInTheDocument();
  });

  it("does not promise to resolve events older than the 7-day retry window", () => {
    mockEventsUnmappedActors.mockReturnValue({
      data: [{ identifier: "octocat", tool_name: "github", event_count: 3, candidate_user_id: null }],
      isLoading: false,
    });
    renderPage();

    expect(screen.getByText(/resolves matching events from the last 7 days; assign older ones manually/i))
      .toBeInTheDocument();
    expect(screen.queryByText(/including past ones/i)).not.toBeInTheDocument();
  });

  it("opens the link dialog and calls map_actor with the chosen member on Link", async () => {
    const user = userEvent.setup();
    const mutateAsync = vi.fn().mockResolvedValue({});
    mockEventsMapActor.mockReturnValue({ mutateAsync, isPending: false });
    mockEventsUnmappedActors.mockReturnValue({
      data: [{ identifier: "octocat", tool_name: "github", event_count: 3, candidate_user_id: null }],
      isLoading: false,
    });
    mockOrgMembers.mockReturnValue({
      data: [{ id: "m1", user: { id: "u1", name: "Dev User", email: "dev@example.com" } }],
    });

    renderPage();

    await user.click(screen.getByRole("button", { name: /link to member/i }));
    await user.click(await screen.findByText("Dev User"));
    await user.click(screen.getByRole("button", { name: /^link$/i }));

    expect(mutateAsync).toHaveBeenCalledWith({
      toolName: "github",
      identifier: "octocat",
      userId: "u1",
    });
  });
});
