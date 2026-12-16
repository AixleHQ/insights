import { describe, it, expect, vi, beforeEach, beforeAll } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { MemberRole } from "@/contexts/OrgContext";
import type { OrganizationMember } from "@/lib/types";
import { Members } from "./Members";

beforeAll(() => {
  window.Element.prototype.hasPointerCapture = vi.fn(() => false);
  window.Element.prototype.setPointerCapture = vi.fn();
  window.Element.prototype.releasePointerCapture = vi.fn();
  window.Element.prototype.scrollIntoView = vi.fn();
});

const orgMock = vi.hoisted(() => ({
  currentRole: "owner" as MemberRole,
  currentOrg: { id: "org-1", name: "Test Org", slug: "test-org" },
  currentMembership: { role: "owner" as MemberRole, organization: { id: "org-1" } },
  organizations: [{ id: "org-1" }],
  setCurrentOrg: vi.fn(),
  refreshOrganizations: vi.fn(),
}));

const mockUseOrganizationMembers = vi.fn();
const mockUseInvitations = vi.fn();
const mockUseMemberRemovalPreview = vi.fn();

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => orgMock,
}));

vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => ({
    profile: { sub: "user-owner", email: "owner@example.com", name: "Owner User" },
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useOrganizationMembers: (...args: unknown[]) => mockUseOrganizationMembers(...args),
  useInvitations: (...args: unknown[]) => mockUseInvitations(...args),
  useCreateInvitation: () => ({ mutateAsync: vi.fn().mockResolvedValue({}), isPending: false }),
  useUpdateMemberRole: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useRemoveMember: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useMemberRemovalPreview: (...args: unknown[]) => mockUseMemberRemovalPreview(...args),
  useRevokeInvitation: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useCurrentUser: () => ({
    data: { id: "user-owner", email: "owner@example.com", name: "Owner User" },
    isLoading: false,
  }),
}));

vi.mock("sonner", () => ({
  toast: { success: vi.fn(), error: vi.fn() },
}));

const mockMembers: OrganizationMember[] = [
  {
    id: "mem-owner",
    organization_id: "org-1",
    role: "owner",
    created_at: "2024-01-01T00:00:00Z",
    updated_at: "2024-01-01T00:00:00Z",
    user: { id: "user-owner", email: "owner@example.com", name: "Owner User", avatarUrl: null },
    total_events: 120,
    total_cost: 45.5,
    last_active_at: new Date().toISOString(),
  },
  {
    id: "mem-alice",
    organization_id: "org-1",
    role: "member",
    created_at: "2024-02-01T00:00:00Z",
    updated_at: "2024-02-01T00:00:00Z",
    user: { id: "user-alice", email: "alice@example.com", name: "Alice Member", avatarUrl: "https://example.com/alice-avatar.png" },
    total_events: 42,
    total_cost: 12.25,
    last_active_at: null,
  },
  {
    id: "mem-viewer",
    organization_id: "org-1",
    role: "viewer",
    created_at: "2024-03-01T00:00:00Z",
    updated_at: "2024-03-01T00:00:00Z",
    user: { id: "user-viewer", email: "viewer@example.com", name: "Viewer User" },
    total_events: 0,
    total_cost: 0,
    last_active_at: null,
  },
];

function renderMembers(initialEntry = "/members") {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, gcTime: 0 } },
  });
  return render(
    <QueryClientProvider client={queryClient}>
      <MemoryRouter initialEntries={[initialEntry]}>
        <Routes>
          <Route path="/members" element={<Members />} />
          <Route path="/members/:id" element={<div>Member profile page</div>} />
          <Route path="/profile" element={<div>Profile page</div>} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>
  );
}

function setupDefaultMocks() {
  mockUseOrganizationMembers.mockReturnValue({ data: mockMembers, isLoading: false });
  mockUseInvitations.mockReturnValue({ data: [], isLoading: false });
  mockUseMemberRemovalPreview.mockReturnValue({
    data: { sole_owner_projects: [], new_owner: null },
    isLoading: false,
  });
}

describe("Members", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    orgMock.currentRole = "owner";
    orgMock.currentMembership = { role: "owner", organization: { id: "org-1" } };
    setupDefaultMocks();
  });

  describe("owner access", () => {
    it("renders the page heading with separate Name and Email columns", () => {
      renderMembers();
      expect(screen.getByRole("heading", { name: "Members" })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /^name$/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /^email$/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /seat type/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /last active/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /events/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /cost/i })).toBeInTheDocument();
    });

    it("renders member names and emails in separate columns", () => {
      renderMembers();
      // Name cell should show display name
      expect(screen.getByText("Alice Member")).toBeInTheDocument();
      expect(screen.getAllByText("alice@example.com").length).toBeGreaterThan(0);
    });

    it("renders member rows with events and cost", () => {
      renderMembers();
      expect(screen.getByText("42")).toBeInTheDocument();
      expect(screen.getByText("$12.25")).toBeInTheDocument();
      expect(screen.getAllByText("Never").length).toBeGreaterThan(0);
    });

    it("Add Member button opens invite modal instead of navigating", async () => {
      const user = userEvent.setup();
      renderMembers();

      // Button is a button, not a link
      const addBtn = screen.getByRole("button", { name: /add member/i });
      expect(addBtn).toBeInTheDocument();

      await user.click(addBtn);
      expect(screen.getByText("Invite Team Members")).toBeInTheDocument();
    });

    it("renders Team Members and Pending Invitations tabs", () => {
      renderMembers();
      expect(screen.getByRole("tab", { name: /team members/i })).toBeInTheDocument();
      expect(screen.getByRole("tab", { name: /pending invitations/i })).toBeInTheDocument();
    });

    it("shows only the active-member subtitle", () => {
      renderMembers();
      expect(screen.getByText("3 active members")).toBeInTheDocument();
      expect(screen.queryByText(/active members, /i)).not.toBeInTheDocument();
    });

    it("switches to Pending Invitations tab and shows pending table columns", async () => {
      const user = userEvent.setup();
      mockUseInvitations.mockReturnValue({
        data: [
          {
            id: "inv-1",
            email: "pending@example.com",
            role: "member",
            createdAt: new Date(Date.now() - 3600000).toISOString(),
            expiresAt: new Date(Date.now() + 86400000 * 6).toISOString(),
            status: "pending",
          },
        ],
        isLoading: false,
      });
      renderMembers();

      await user.click(screen.getByRole("tab", { name: /pending invitations/i }));

      expect(screen.getByRole("columnheader", { name: /^email$/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /seat type/i })).toBeInTheDocument();
      expect(screen.getByRole("columnheader", { name: /invitation sent/i })).toBeInTheDocument();
      expect(screen.getByText("pending@example.com")).toBeInTheDocument();
      expect(screen.getByText("1 hour ago")).toBeInTheDocument();
    });

    it("filters pending invitations by search text", async () => {
      const user = userEvent.setup();
      mockUseInvitations.mockReturnValue({
        data: [
          {
            id: "inv-1",
            email: "pending@example.com",
            role: "member",
            createdAt: new Date(Date.now() - 3600000).toISOString(),
            expiresAt: new Date(Date.now() + 86400000 * 6).toISOString(),
            status: "pending",
          },
          {
            id: "inv-2",
            email: "other@example.com",
            role: "owner",
            createdAt: new Date(Date.now() - 7200000).toISOString(),
            expiresAt: new Date(Date.now() + 86400000 * 6).toISOString(),
            status: "pending",
          },
        ],
        isLoading: false,
      });
      renderMembers();

      await user.click(screen.getByRole("tab", { name: /pending invitations/i }));
      await user.type(screen.getByPlaceholderText(/^search$/i), "other");

      expect(screen.getByText("other@example.com")).toBeInTheDocument();
      expect(screen.queryByText("pending@example.com")).not.toBeInTheDocument();
    });

    it("filters members by search text", async () => {
      const user = userEvent.setup();
      renderMembers();

      await user.type(screen.getByPlaceholderText(/^search$/i), "alice");

      expect(screen.getByText("Alice Member")).toBeInTheDocument();
      expect(screen.queryByText("Viewer User")).not.toBeInTheDocument();
    });

    it("filters members by seat type", async () => {
      const user = userEvent.setup();
      renderMembers();

      await user.click(screen.getByRole("button", { name: /filter by seat type/i }));
      await user.click(screen.getByRole("menuitemradio", { name: "Viewer" }));

      expect(screen.getByText("Viewer User")).toBeInTheDocument();
      expect(screen.queryByText("Alice Member")).not.toBeInTheDocument();
    });

    it("renders one AvatarWithBadge per member row with chart-color initials fallback", () => {
      const { container } = renderMembers();
      const avatars = container.querySelectorAll('[data-slot="avatar-with-badge"]');
      expect(avatars.length).toBe(mockMembers.length);
      const fallback = avatars[0]?.querySelector('[data-slot="avatar-fallback"]');
      expect(fallback?.className).toMatch(/bg-chart-\d/);
      expect(fallback?.className).toMatch(/text-white/);
    });

    it("right-aligns Events and Cost column headers to match numeric cells", () => {
      renderMembers();
      const eventsHead = screen.getByRole("columnheader", { name: /events/i });
      const costHead = screen.getByRole("columnheader", { name: /cost/i });
      expect(eventsHead.className).toMatch(/text-right/);
      expect(costHead.className).toMatch(/text-right/);
    });

    it("matches Figma toolbar: Add Member on title row, search+⌘K with filter on the right, then tabs (no range)", () => {
      renderMembers();
      expect(screen.getByRole("button", { name: /add member/i })).toBeInTheDocument();
      expect(screen.getByPlaceholderText("Search")).toBeInTheDocument();
      expect(screen.getByText("K")).toBeInTheDocument();
      expect(screen.getByRole("button", { name: /filter by seat type/i })).toBeInTheDocument();
      expect(screen.getByRole("tab", { name: /team members/i })).toBeInTheDocument();
      expect(screen.queryByText(/Events & Cost/i)).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: "30d" })).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: "All time" })).not.toBeInTheDocument();
    });

    it("navigates to member profile when a row is clicked", async () => {
      const user = userEvent.setup();
      renderMembers();

      const aliceRow = screen.getByText("Alice Member").closest("tr");
      expect(aliceRow).not.toBeNull();
      await user.click(aliceRow!);

      expect(screen.getByText("Member profile page")).toBeInTheDocument();
    });

    it("does not render org-admin sections that belong in Settings", () => {
      renderMembers();
      expect(screen.queryByText(/leave organization/i)).not.toBeInTheDocument();
      expect(screen.queryByText(/organization policy/i)).not.toBeInTheDocument();
      expect(screen.queryByText(/notification routes/i)).not.toBeInTheDocument();
      expect(screen.queryByText(/you are the sole owner/i)).not.toBeInTheDocument();
    });

    it("shows sole-owner project transfer details in the remove confirmation", async () => {
      const user = userEvent.setup();
      mockUseMemberRemovalPreview.mockReturnValue({
        data: {
          sole_owner_projects: [{ id: "proj-1", name: "Alpha Project" }],
          new_owner: { id: "user-owner", name: "Owner User", email: "owner@example.com" },
        },
        isLoading: false,
      });

      renderMembers();

      // Hover the row to reveal the actions button, then open it
      const aliceRow = screen.getByText("Alice Member").closest("tr")!;
      const actionsBtn = aliceRow.querySelector("button[aria-label='Actions']") as HTMLButtonElement;
      await user.click(actionsBtn);
      await user.click(screen.getByRole("menuitem", { name: /^remove$/i }));

      const dialog = screen.getByRole("alertdialog");
      expect(dialog).toHaveTextContent(/they are the sole owner of this project/i);
      expect(dialog).toHaveTextContent("Alpha Project");
    });
  });

  describe("hidden per-person totals", () => {
    const hidden = (id: string, name: string, events: number | null, cost: number | null) => ({
      id,
      organization_id: "org-1",
      role: "member" as const,
      created_at: "2024-01-02T00:00:00Z",
      updated_at: "2024-01-02T00:00:00Z",
      user: { id: `u-${id}`, email: `${id}@example.com`, name, avatarUrl: null },
      total_events: events,
      total_cost: cost,
      last_active_at: null,
    });

    it("renders an em dash (never 0) for null totals", () => {
      mockUseOrganizationMembers.mockReturnValue({
        data: [hidden("h1", "Hidden Person", null, null)],
        isLoading: false,
      });

      renderMembers();

      const row = screen.getByText("Hidden Person").closest("tr")!;
      expect(row).toHaveTextContent("—");
      expect(row).not.toHaveTextContent("$0");
    });

    it.each([["Events"], ["Cost"]])("sorts null %s last in both directions", async (label) => {
      mockUseOrganizationMembers.mockReturnValue({
        data: [hidden("h1", "Hidden Person", null, null), hidden("h2", "Visible Low", 1, 1), hidden("h3", "Visible High", 9, 9)],
        isLoading: false,
      });
      const user = userEvent.setup();

      renderMembers();
      const names = () =>
        screen.getAllByRole("row").slice(1).map((r) => r.textContent ?? "");

      await user.click(screen.getByRole("button", { name: new RegExp(label) }));
      const first = names();
      expect(first[first.length - 1]).toContain("Hidden Person");

      await user.click(screen.getByRole("button", { name: new RegExp(label) }));
      const second = names();
      expect(second[second.length - 1]).toContain("Hidden Person");
    });
  });

  describe("self-row role-change control", () => {
    const secondOwner = {
      id: "mem-owner-2",
      organization_id: "org-1",
      role: "owner" as const,
      created_at: "2024-01-02T00:00:00Z",
      updated_at: "2024-01-02T00:00:00Z",
      user: {
        id: "user-owner-2",
        email: "owner2@example.com",
        name: "Second Owner",
        avatarUrl: null,
      },
      total_events: 0,
      total_cost: 0,
      last_active_at: null,
    };

    it("hides the actions menu on the current user's own row when another owner exists", () => {
      mockUseOrganizationMembers.mockReturnValue({
        data: [...mockMembers, secondOwner],
        isLoading: false,
      });

      renderMembers();

      const ownRow = screen.getByText("Owner User").closest("tr");
      expect(ownRow).not.toBeNull();
      expect(ownRow!.querySelector("button[aria-label='Actions']")).toBeNull();
    });

    it("shows the actions menu on other members' rows", () => {
      mockUseOrganizationMembers.mockReturnValue({
        data: [...mockMembers, secondOwner],
        isLoading: false,
      });

      renderMembers();

      const aliceRow = screen.getByText("Alice Member").closest("tr");
      expect(aliceRow).not.toBeNull();
      expect(aliceRow!.querySelector("button[aria-label='Actions']")).not.toBeNull();

      const otherOwnerRow = screen.getByText("Second Owner").closest("tr");
      expect(otherOwnerRow).not.toBeNull();
      expect(otherOwnerRow!.querySelector("button[aria-label='Actions']")).not.toBeNull();
    });
  });

  describe("non-owner access", () => {
    beforeEach(() => {
      orgMock.currentRole = "member";
      orgMock.currentMembership = { role: "member", organization: { id: "org-1" } };
    });

    it("redirects to profile", () => {
      renderMembers();
      expect(screen.getByText("Profile page")).toBeInTheDocument();
      expect(screen.queryByRole("heading", { name: "Members" })).not.toBeInTheDocument();
    });
  });

  describe("loading state", () => {
    it("shows skeleton rows while loading", () => {
      mockUseOrganizationMembers.mockReturnValue({ data: undefined, isLoading: true });
      const { container } = renderMembers();
      expect(screen.getByRole("heading", { name: "Members" })).toBeInTheDocument();
      expect(container.querySelectorAll('[class*="animate-pulse"]').length).toBeGreaterThan(0);
    });
  });
});
