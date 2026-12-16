import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import { PersonalProjectsSection } from "./PersonalProjectsSection";

const mockUseMemberStats = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useMemberStats: (...args: unknown[]) => mockUseMemberStats(...args),
}));

describe("PersonalProjectsSection", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("loads member-scoped projects (memberships + event projects), not the org catalog", () => {
    mockUseMemberStats.mockReturnValue({
      data: {
        projects: [
          { id: "p1", name: "Aixle Insights", slug: "aixle" },
          { id: "p2", name: "Test Project", slug: "test", from_events: true },
        ],
      },
      isLoading: false,
      isError: false,
    });

    render(<PersonalProjectsSection orgId="org-1" userId="user-1" />);

    expect(mockUseMemberStats).toHaveBeenCalledWith("org-1", "user-1", "all");
    expect(screen.getByText("Aixle Insights")).toBeInTheDocument();
    expect(screen.getByText("Test Project")).toBeInTheDocument();
    expect(screen.getByText("2 projects")).toBeInTheDocument();
    expect(screen.queryByText("Unrelated Org Project")).not.toBeInTheDocument();
  });

  it("shows an empty state when the member has no projects", () => {
    mockUseMemberStats.mockReturnValue({ data: { projects: [] }, isLoading: false, isError: false });
    render(<PersonalProjectsSection orgId="org-1" userId="user-1" />);
    expect(screen.getByText("No projects yet.")).toBeInTheDocument();
  });
});
