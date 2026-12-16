import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, fireEvent } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { ProjectMembersTab } from "./ProjectMembersTab";
import {
  useProjectMembers,
  useProjectMemberStats,
  useAddProjectMember,
  useRemoveProjectMember,
  useUpdateProjectMember,
  useOrganizationMembers,
  useAssignUnattributedAuthor,
} from "@/hooks/useApi";

vi.mock("@/hooks/useApi", () => ({
  useProjectMembers: vi.fn(),
  useProjectMemberStats: vi.fn(),
  useAddProjectMember: vi.fn(),
  useRemoveProjectMember: vi.fn(),
  useUpdateProjectMember: vi.fn(),
  useOrganizationMembers: vi.fn(),
  useAssignUnattributedAuthor: vi.fn(),
}));

const mockNavigate = vi.fn();

vi.mock("react-router-dom", async () => {
  const actual = await vi.importActual<typeof import("react-router-dom")>("react-router-dom");
  return {
    ...actual,
    useNavigate: () => mockNavigate,
  };
});

const mockRemoveMutate = vi.fn();
const mockAddMutate = vi.fn();
const mockAssignMutate = vi.fn();

const mockMembers = [
  { id: "m1", userId: "user-1", email: "alice@example.com", name: "Alice Johnson", avatarUrl: null, role: "owner", joinedAt: "2024-01-01T00:00:00Z", totalEvents: 0, totalCost: 0, lastActiveAt: null, cliConnected: true },
  { id: "m2", userId: "user-2", email: "bob@example.com", name: "Bob Smith", avatarUrl: null, role: "member", joinedAt: "2024-01-01T00:00:00Z", totalEvents: 0, totalCost: 0, lastActiveAt: null, cliConnected: false },
];

const mockStats = [
  { userId: "user-1", email: "alice@example.com", name: "Alice Johnson", role: "owner",
    eventCount: 42, inputTokens: 1500, outputTokens: 3000, costUsd: 0.05, lastEventAt: "2026-03-20T10:00:00Z", primaryTool: "claude_code" },
  { userId: "user-2", email: "bob@example.com", name: "Bob Smith", role: "member",
    eventCount: 0, inputTokens: 0, outputTokens: 0, costUsd: 0, lastEventAt: null, primaryTool: null },
];

function setupDefaultMocks() {
  vi.mocked(useProjectMembers).mockReturnValue({ data: mockMembers } as ReturnType<typeof useProjectMembers>);
  vi.mocked(useProjectMemberStats).mockReturnValue({ data: undefined } as ReturnType<typeof useProjectMemberStats>);
  vi.mocked(useAddProjectMember).mockReturnValue({ mutate: mockAddMutate, isPending: false } as unknown as ReturnType<typeof useAddProjectMember>);
  vi.mocked(useRemoveProjectMember).mockReturnValue({ mutate: mockRemoveMutate } as unknown as ReturnType<typeof useRemoveProjectMember>);
  vi.mocked(useUpdateProjectMember).mockReturnValue({ mutate: vi.fn(), isPending: false } as unknown as ReturnType<typeof useUpdateProjectMember>);
  vi.mocked(useOrganizationMembers).mockReturnValue({ data: [] } as ReturnType<typeof useOrganizationMembers>);
  vi.mocked(useAssignUnattributedAuthor).mockReturnValue({ mutate: mockAssignMutate, isPending: false } as unknown as ReturnType<typeof useAssignUnattributedAuthor>);
}

describe("ProjectMembersTab", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    setupDefaultMocks();
  });

  describe("member view (isProjectOwner=false)", () => {
    it("shows Name, Email, Type columns but not token/cost columns", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={false}
          canManageMembers={false}
        />
      );

      expect(screen.getByText("Name")).toBeInTheDocument();
      expect(screen.getByText("Email")).toBeInTheDocument();
      expect(screen.getByText("Type")).toBeInTheDocument();
      expect(screen.queryByText("Tokens In / Out")).not.toBeInTheDocument();
      expect(screen.queryByText("Cost")).not.toBeInTheDocument();
    });

    it("renders all member rows", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={false}
          canManageMembers={false}
        />
      );

      expect(screen.getByText("Alice Johnson")).toBeInTheDocument();
      expect(screen.getByText("Bob Smith")).toBeInTheDocument();
    });
  });

  describe("owner view (isProjectOwner=true)", () => {
    beforeEach(() => {
      vi.mocked(useProjectMemberStats).mockReturnValue({ data: mockStats } as ReturnType<typeof useProjectMemberStats>);
    });

    it("shows stats columns: Name, Seat Type, Tokens In / Out, Events, Cost, Last Active", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.getByText("Name")).toBeInTheDocument();
      expect(screen.getByText("Seat Type")).toBeInTheDocument();
      expect(screen.getByText("Tokens In / Out")).toBeInTheDocument();
      expect(screen.getByText("Events")).toBeInTheDocument();
      expect(screen.getByText("Cost")).toBeInTheDocument();
      expect(screen.getByText("Last Active")).toBeInTheDocument();
      expect(screen.queryByText("CLI")).not.toBeInTheDocument();
    });

    it("shows combined tokens In / Out when stats are available", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      // Alice has inputTokens=1500 → "1.5K", outputTokens=3000 → "3.0K"
      expect(screen.getByText("1.5K / 3.0K")).toBeInTheDocument();
    });

    it("renders an Unattributed row when stats include a userId=null fold (AIX-861)", () => {
      vi.mocked(useProjectMemberStats).mockReturnValue({
        data: [
          ...mockStats,
          {
            userId: null,
            email: null,
            name: "Unattributed",
            role: null,
            eventCount: 7,
            inputTokens: 2000,
            outputTokens: 4000,
            costUsd: 1.23,
            lastEventAt: "2026-03-21T10:00:00Z",
            primaryTool: null,
          },
        ],
      } as unknown as ReturnType<typeof useProjectMemberStats>);

      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.getByText("Unattributed")).toBeInTheDocument();
      expect(screen.getByText("Could not match the user to the project's members")).toBeInTheDocument();
      // read-only without member-management rights
      expect(screen.queryByRole("button", { name: "Assign…" })).not.toBeInTheDocument();
      // folded usage is visible: 2.0K / 4.0K tokens, 7 events, $1.23
      expect(screen.getByText("2.0K / 4.0K")).toBeInTheDocument();
      expect(screen.getByText("$1.23")).toBeInTheDocument();
    });

    const unattributedWithAuthors = {
      userId: null, email: null, name: "Unattributed", role: null,
      eventCount: 5, inputTokens: 100, outputTokens: 200, costUsd: 0.1,
      lastEventAt: "2026-03-21T10:00:00Z", primaryTool: null,
      authors: [
        { userId: "user-9", email: "mobile@example.com", name: "Mobile Test Account", role: "viewer",
          assignable: true, eventCount: 4, inputTokens: 80, outputTokens: 160, costUsd: 0.08,
          lastEventAt: "2026-03-21T10:00:00Z", primaryTool: "claude_code" },
        { userId: "user-8", email: "gone@example.com", name: "Former Dev", role: null,
          assignable: false, eventCount: 1, inputTokens: 20, outputTokens: 40, costUsd: 0.02,
          lastEventAt: "2026-03-20T10:00:00Z", primaryTool: null },
      ],
    };

    it("lets a manager assign Unattributed events by adding the author as a member", async () => {
      const user = userEvent.setup();
      vi.mocked(useProjectMemberStats).mockReturnValue({
        data: [...mockStats, unattributedWithAuthors],
      } as unknown as ReturnType<typeof useProjectMemberStats>);

      render(
        <ProjectMembersTab projectId="proj-1" orgId="org-1" isProjectOwner={true} canManageMembers={true} />
      );

      await user.click(screen.getByRole("button", { name: "Assign…" }));

      expect(screen.getByText("Assign unattributed events")).toBeInTheDocument();
      expect(screen.getByText("Mobile Test Account")).toBeInTheDocument();
      expect(screen.getByText("Not in organization")).toBeInTheDocument();

      const addButtons = screen.getAllByRole("button", { name: "Add as member" });
      expect(addButtons).toHaveLength(1);
      await user.click(addButtons[0]);

      expect(mockAssignMutate).toHaveBeenCalledWith(
        expect.objectContaining({ userId: "user-9", role: "viewer" }),
        expect.any(Object)
      );
    });

    it("hides Assign and member controls when the viewer cannot manage members (US 41)", () => {
      vi.mocked(useProjectMemberStats).mockReturnValue({
        data: [...mockStats, unattributedWithAuthors],
      } as unknown as ReturnType<typeof useProjectMemberStats>);

      render(
        <ProjectMembersTab projectId="proj-1" orgId="org-1" isProjectOwner={true} canManageMembers={false} />
      );

      expect(screen.getByText("Unattributed")).toBeInTheDocument();
      expect(screen.queryByRole("button", { name: "Assign…" })).not.toBeInTheDocument();
      expect(screen.queryByText("Add Member")).not.toBeInTheDocument();
    });

    it("hides Assign when no author can be added to the project", () => {
      vi.mocked(useProjectMemberStats).mockReturnValue({
        data: [
          ...mockStats,
          { ...unattributedWithAuthors, authors: [unattributedWithAuthors.authors[1]] },
        ],
      } as unknown as ReturnType<typeof useProjectMemberStats>);

      render(
        <ProjectMembersTab projectId="proj-1" orgId="org-1" isProjectOwner={true} canManageMembers={true} />
      );

      expect(screen.getByText("Unattributed")).toBeInTheDocument();
      expect(screen.queryByRole("button", { name: "Assign…" })).not.toBeInTheDocument();
    });

    it("shows an org owner without a membership row under their own name", () => {
      vi.mocked(useProjectMemberStats).mockReturnValue({
        data: [
          ...mockStats,
          { userId: "user-7", email: "owner@example.com", name: "Olga Owner", role: "owner",
            eventCount: 3, inputTokens: 10, outputTokens: 20, costUsd: 0.5,
            lastEventAt: "2026-03-21T10:00:00Z", primaryTool: "cursor" },
        ],
      } as unknown as ReturnType<typeof useProjectMemberStats>);

      render(
        <ProjectMembersTab projectId="proj-1" orgId="org-1" isProjectOwner={true} canManageMembers={false} />
      );

      expect(screen.getByText("Olga Owner")).toBeInTheDocument();
      expect(screen.getByText("Org owner")).toBeInTheDocument();
      expect(screen.getByText("$0.50")).toBeInTheDocument();
    });

    it("does not render an Unattributed row when the fold has no usage", () => {
      vi.mocked(useProjectMemberStats).mockReturnValue({
        data: [
          ...mockStats,
          {
            userId: null, email: null, name: "Unattributed", role: null,
            eventCount: 0, inputTokens: 0, outputTokens: 0, costUsd: 0,
            lastEventAt: null, primaryTool: null,
          },
        ],
      } as unknown as ReturnType<typeof useProjectMemberStats>);

      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.queryByText("Unattributed")).not.toBeInTheDocument();
    });

    it("renders no CLI badge regardless of cliConnected", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.queryByText("Connected")).not.toBeInTheDocument();
      expect(screen.queryByText("Not set up")).not.toBeInTheDocument();
    });

    it("labels the stats period and project scope, defaulting to 30 days", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.getByText("Usage stats: Last 30 days · this project")).toBeInTheDocument();
    });

    it("re-queries stats for the selected range when a range button is clicked", async () => {
      const user = userEvent.setup();
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      await user.click(screen.getByRole("button", { name: "All time" }));

      expect(screen.getByText("Usage stats: All time · this project")).toBeInTheDocument();
      expect(useProjectMemberStats).toHaveBeenLastCalledWith("proj-1", "all", true);
    });

    it("shows search input", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.getByPlaceholderText("Search")).toBeInTheDocument();
    });

    it("filters members by name when searching", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      fireEvent.change(screen.getByPlaceholderText("Search"), {
        target: { value: "alice" },
      });

      expect(screen.getByText("Alice Johnson")).toBeInTheDocument();
      expect(screen.queryByText("Bob Smith")).not.toBeInTheDocument();
    });

    it("does not show Add Member button when canManageMembers=false", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      expect(screen.queryByText("Add Member")).not.toBeInTheDocument();
    });

    it("keeps projectId in member profile navigation", async () => {
      const user = userEvent.setup();

      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={false}
        />
      );

      await user.click(screen.getByText("Alice Johnson"));

      expect(mockNavigate).toHaveBeenCalledWith("/members/user-1?projectId=proj-1");
    });
  });

  describe("manager view (canManageMembers=true)", () => {
    beforeEach(() => {
      vi.mocked(useProjectMemberStats).mockReturnValue({ data: mockStats } as ReturnType<typeof useProjectMemberStats>);
    });

    it("shows Add Member button", () => {
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={true}
        />
      );

      expect(screen.getByText("Add Member")).toBeInTheDocument();
    });

    it("lists org members when API only provides user.id (not top-level userId)", async () => {
      const user = userEvent.setup();
      vi.mocked(useOrganizationMembers).mockReturnValue({
        data: [
          {
            id: "om-3",
            organization_id: "org-1",
            role: "member",
            user: {
              id: "user-ana",
              email: "edsger.dijkstra@example.com",
              name: "Edsger Dijkstra",
            },
            created_at: "2024-01-01T00:00:00Z",
            updated_at: "2024-01-01T00:00:00Z",
          },
        ],
      } as ReturnType<typeof useOrganizationMembers>);

      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={true}
        />
      );

      await user.click(screen.getByText("Add Member"));
      const [memberSelect] = screen.getAllByRole("combobox");
      await user.click(memberSelect);
      expect(await screen.findByRole("option", { name: "Edsger Dijkstra" })).toBeInTheDocument();
    });

    it("calls remove mutation when Remove from project is clicked", async () => {
      const user = userEvent.setup();
      render(
        <ProjectMembersTab
          projectId="proj-1"
          orgId="org-1"
          isProjectOwner={true}
          canManageMembers={true}
        />
      );

      // The action icon buttons have no accessible name — select by role "button" with aria-haspopup
      const actionTriggers = screen
        .getAllByRole("button")
        .filter((b) => b.getAttribute("aria-haspopup") === "menu");
      expect(actionTriggers.length).toBeGreaterThan(0);
      await user.click(actionTriggers[0]);

      const removeItem = await screen.findByText("Remove from project");
      await user.click(removeItem);

      expect(mockRemoveMutate).toHaveBeenCalledWith("m1", expect.objectContaining({ onError: expect.any(Function) }));
    });
  });
});
