import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { Breadcrumbs } from "./Breadcrumbs";

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: { id: "org-1" }, isLoading: false }),
}));

const mockUseMember = vi.fn();
const mockUseMemberStats = vi.fn();
vi.mock("@/hooks/useApi", () => ({
  useMember: (...args: unknown[]) => mockUseMember(...args),
  useMemberStats: (...args: unknown[]) => mockUseMemberStats(...args),
}));

const MEMBER_ID = "11111111-1111-4111-8111-111111111111";

function renderAt(path: string) {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Breadcrumbs />
    </MemoryRouter>
  );
}

describe("Breadcrumbs", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockUseMember.mockReturnValue({ data: undefined });
    mockUseMemberStats.mockReturnValue({ isSuccess: true });
  });

  it("shows the member name on the member profile route", () => {
    mockUseMember.mockReturnValue({
      data: { user: { name: "Barbara Liskov", email: "barbara@example.com" } },
    });
    renderAt(`/members/${MEMBER_ID}`);
    expect(screen.getByRole("link", { name: "Members" })).toHaveAttribute("href", "/members");
    expect(screen.getByText("Barbara Liskov")).toBeInTheDocument();
    expect(screen.queryByText("Dashboard")).not.toBeInTheDocument();
    expect(screen.queryByText("Detail")).not.toBeInTheDocument();
    expect(mockUseMember).toHaveBeenCalledWith("org-1", MEMBER_ID);
  });

  it("does not reveal the member name when the profile is forbidden", () => {
    mockUseMember.mockReturnValue({
      data: { user: { name: "Barbara Liskov", email: "barbara@example.com" } },
    });
    mockUseMemberStats.mockReturnValue({ isSuccess: false });
    renderAt(`/members/${MEMBER_ID}`);
    expect(screen.queryByText("Barbara Liskov")).not.toBeInTheDocument();
    expect(screen.getByText("Detail")).toBeInTheDocument();
  });

  it("shows only Members on the members list route", () => {
    renderAt("/members");
    expect(screen.getByText("Members")).toBeInTheDocument();
    expect(screen.queryByText("Dashboard")).not.toBeInTheDocument();
  });

  it("falls back to Detail while the member name is loading", () => {
    renderAt(`/members/${MEMBER_ID}`);
    expect(screen.getByText("Detail")).toBeInTheDocument();
  });

  it("keeps Detail for other resource ids", () => {
    renderAt(`/projects/${MEMBER_ID}`);
    expect(screen.getByRole("link", { name: "Projects" })).toHaveAttribute("href", "/projects");
    expect(screen.getByText("Detail")).toBeInTheDocument();
    expect(screen.queryByText("Dashboard")).not.toBeInTheDocument();
    expect(mockUseMember).toHaveBeenCalledWith("org-1", "");
  });
});
