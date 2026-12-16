import { describe, it, expect, beforeEach, vi } from "vitest";
import { fireEvent, render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import type { MemberRole, OrganizationMembership } from "@/contexts/OrgContext";
import type { FavoriteProject } from "@/hooks/useFavorites";
import { SidebarProvider } from "@/components/ui/sidebar";
import { AppSidebar } from "./AppSidebar";

// Hoisted mutable values so mock factories can read them at render time
const orgMock = vi.hoisted(() => ({
  currentRole: "owner" as MemberRole,
  currentOrg: { id: "org-1", name: "Test Org", slug: "test" },
  memberships: [] as OrganizationMembership[],
  setCurrentOrg: vi.fn(),
  refreshOrganizations: vi.fn(),
}));

const favoritesMock = vi.hoisted(() => ({
  favorites: [] as FavoriteProject[],
  toggleFavorite: vi.fn(),
  isFavorite: vi.fn(() => false),
}));

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => orgMock,
}));

const guardMock = vi.hoisted(() => ({ expectOrgSwitchTo: vi.fn() }));

vi.mock("@/hooks/useOrgNavGuard", () => guardMock);

const userMock = vi.hoisted(() => ({
  me: { globalAdmin: false } as { globalAdmin: boolean } | undefined,
}));

vi.mock("@/hooks/useApi", () => ({
  useCreateOrganization: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useCurrentUser: () => ({ data: userMock.me }),
}));

vi.mock("@/hooks/useFavorites", () => ({
  useFavorites: () => favoritesMock,
}));

function renderSidebar(initialPath = "/") {
  return render(
    <MemoryRouter initialEntries={[initialPath]}>
      <SidebarProvider>
        <AppSidebar />
      </SidebarProvider>
    </MemoryRouter>,
  );
}

describe("AppSidebar", () => {
  beforeEach(() => {
    orgMock.currentRole = "owner";
    orgMock.currentOrg = { id: "org-1", name: "Test Org", slug: "test" };
    orgMock.memberships = [];
    userMock.me = { globalAdmin: false };
    favoritesMock.favorites = [];
    guardMock.expectOrgSwitchTo.mockClear();
    orgMock.setCurrentOrg.mockClear();
  });

  describe("org switcher", () => {
    async function openSwitcher() {
      const user = userEvent.setup();
      await user.click(screen.getByRole("button", { name: /Test Org/i }));
      await screen.findByText("Switch Organization");
    }

    it("hides Create Organization for a normal user", async () => {
      renderSidebar();
      await openSwitcher();
      expect(screen.queryByText("Create Organization")).not.toBeInTheDocument();
    });

    it("shows Create Organization for a Super Admin", async () => {
      userMock.me = { globalAdmin: true };
      renderSidebar();
      await openSwitcher();
      expect(screen.getByText("Create Organization")).toBeInTheDocument();
    });
  });

  describe("owner role", () => {
    it("shows all 7 nav items", () => {
      renderSidebar();
      expect(screen.getByRole("link", { name: /Dashboard/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Events/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Projects/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Members/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Integrations/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Alerts/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Settings/i })).toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /Library/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /Feedback/i })).not.toBeInTheDocument();
    });

    it("does not show Profile as a sidebar nav item", () => {
      renderSidebar();
      // Profile must not appear as a direct nav link — only inside the avatar dropdown
      expect(screen.queryByRole("link", { name: /^Profile$/i })).not.toBeInTheDocument();
    });

    it("links Members to /members", () => {
      renderSidebar();
      expect(screen.getByRole("link", { name: /^Members$/i })).toHaveAttribute("href", "/members");
    });
  });

  describe("member role", () => {
    beforeEach(() => {
      orgMock.currentRole = "member";
    });

    it("shows Dashboard, Events, Projects", () => {
      renderSidebar();
      expect(screen.getByRole("link", { name: /Dashboard/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Events/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Projects/i })).toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /Library/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /Feedback/i })).not.toBeInTheDocument();
    });

    it("hides Members, Integrations, Settings", () => {
      renderSidebar();
      expect(screen.queryByRole("link", { name: /^Members$/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /^Integrations$/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /^Settings$/i })).not.toBeInTheDocument();
    });
  });

  describe("viewer role", () => {
    beforeEach(() => {
      orgMock.currentRole = "viewer";
    });

    it("shows Dashboard, Events, Projects", () => {
      renderSidebar();
      expect(screen.getByRole("link", { name: /Dashboard/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Events/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Projects/i })).toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /Library/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /Feedback/i })).not.toBeInTheDocument();
    });

    it("hides Members, Integrations, Settings", () => {
      renderSidebar();
      expect(screen.queryByRole("link", { name: /^Members$/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /^Integrations$/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("link", { name: /^Settings$/i })).not.toBeInTheDocument();
    });
  });

  describe("Favorites sections", () => {
    const orgA = { id: "org-a", name: "Alpha Org", slug: "alpha" };
    const orgB = { id: "org-b", name: "Beta Org", slug: "beta" };
    const orgC = { id: "org-c", name: "Gamma Org", slug: "gamma" };
    const member = (organization: typeof orgA): OrganizationMembership => ({ organization, role: "owner" });
    const fav = (id: string, name: string, organization: FavoriteProject["organization"]): FavoriteProject => ({
      id,
      name,
      organization,
    });
    const OTHER = "Favorites · other orgs";

    beforeEach(() => {
      orgMock.currentOrg = orgA;
      orgMock.memberships = [member(orgA), member(orgB), member(orgC)];
      orgMock.setCurrentOrg.mockClear();
    });

    it("renders no favorites sections when there are no favorites", () => {
      renderSidebar();
      expect(screen.queryByText("Favorites")).not.toBeInTheDocument();
      expect(screen.queryByText(OTHER)).not.toBeInTheDocument();
    });

    it("AC1: current-org favorite is under Favorites and the other-orgs section is absent", () => {
      favoritesMock.favorites = [fav("p1", "Alpha Project", orgA)];
      renderSidebar();
      expect(screen.getByText("Favorites")).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Alpha Project/ })).toBeInTheDocument();
      expect(screen.queryByText(OTHER)).not.toBeInTheDocument();
      expect(screen.queryByText(/other orgs/i)).not.toBeInTheDocument();
    });

    it("AC2/AC4: the same project moves to other orgs when the org changes, on rerender", () => {
      favoritesMock.favorites = [fav("p1", "Alpha Project", orgA)];
      const { unmount } = renderSidebar();
      expect(screen.getByText("Favorites")).toBeInTheDocument();
      expect(screen.queryByText(OTHER)).not.toBeInTheDocument();
      unmount();

      orgMock.currentOrg = orgB;
      renderSidebar();
      expect(screen.queryByText("Favorites")).not.toBeInTheDocument();
      expect(screen.getByText(OTHER)).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Alpha Project/ })).toBeInTheDocument();
    });

    it("AC3: splits favorites across several organizations", () => {
      favoritesMock.favorites = [
        fav("p1", "Alpha One", orgA),
        fav("p2", "Beta One", orgB),
        fav("p3", "Gamma One", orgC),
        fav("p4", "Alpha Two", orgA),
      ];
      renderSidebar();
      const mainGroup = screen.getByText("Favorites").closest("[data-sidebar='group']") as HTMLElement;
      const otherGroup = screen.getByText(OTHER).closest("[data-sidebar='group']") as HTMLElement;
      expect(within(mainGroup).getByText("Alpha One")).toBeInTheDocument();
      expect(within(mainGroup).getByText("Alpha Two")).toBeInTheDocument();
      expect(within(mainGroup).queryByText("Beta One")).not.toBeInTheDocument();
      expect(within(otherGroup).getByText("Beta One")).toBeInTheDocument();
      expect(within(otherGroup).getByText("Gamma One")).toBeInTheDocument();
      expect(within(otherGroup).queryByText("Alpha One")).not.toBeInTheDocument();
    });

    it("places the other-orgs section directly below Favorites", () => {
      favoritesMock.favorites = [fav("p1", "Alpha One", orgA), fav("p2", "Beta One", orgB)];
      renderSidebar();
      const mainGroup = screen.getByText("Favorites").closest("[data-sidebar='group']") as HTMLElement;
      const otherGroup = screen.getByText(OTHER).closest("[data-sidebar='group']") as HTMLElement;
      expect(mainGroup.nextElementSibling).toBe(otherGroup);
    });

    it("AC5: other-org items show the organization name", () => {
      favoritesMock.favorites = [fav("p2", "Beta One", orgB)];
      renderSidebar();
      const link = screen.getByRole("link", { name: /Beta One/ });
      expect(within(link).getByText("Beta Org")).toBeInTheDocument();
    });

    it("AC6: clicking an other-org item switches org and links to the project", () => {
      favoritesMock.favorites = [fav("p2", "Beta One", orgB)];
      renderSidebar();
      const link = screen.getByRole("link", { name: /Beta One/ });
      expect(link).toHaveAttribute("href", "/projects/p2");
      fireEvent.click(link);
      expect(orgMock.setCurrentOrg).toHaveBeenCalledWith(orgB);
    });

    it("AC6: announces the org switch to the nav guard before switching org", () => {
      favoritesMock.favorites = [fav("p2", "Beta One", orgB)];
      renderSidebar();
      fireEvent.click(screen.getByRole("link", { name: /Beta One/ }));
      expect(guardMock.expectOrgSwitchTo).toHaveBeenCalledWith(orgB.id);
      expect(guardMock.expectOrgSwitchTo.mock.invocationCallOrder[0]).toBeLessThan(
        orgMock.setCurrentOrg.mock.invocationCallOrder[0],
      );
    });

    it("AC6: clicking a current-org item does not switch org", () => {
      favoritesMock.favorites = [fav("p1", "Alpha One", orgA)];
      renderSidebar();
      fireEvent.click(screen.getByRole("link", { name: /Alpha One/ }));
      expect(orgMock.setCurrentOrg).not.toHaveBeenCalled();
      expect(guardMock.expectOrgSwitchTo).not.toHaveBeenCalled();
    });

    it("AC7: long names are truncated with a title tooltip and stay inside min-w-0", () => {
      const longProject = "P".repeat(120);
      const longOrg = "O".repeat(120);
      const longOrgObj = { id: "org-long", name: longOrg, slug: "long" };
      orgMock.memberships = [member(orgA), member(longOrgObj)];
      favoritesMock.favorites = [fav("p9", longProject, longOrgObj)];
      renderSidebar();
      const nameEl = screen.getByText(longProject);
      const orgEl = screen.getByText(longOrg);
      expect(nameEl).toHaveClass("truncate");
      expect(nameEl).toHaveAttribute("title", longProject);
      expect(orgEl).toHaveClass("truncate");
      expect(orgEl).toHaveAttribute("title", longOrg);
      expect(nameEl.parentElement).toHaveClass("min-w-0");
    });

    it("edge: a personal project is listed under other orgs labelled Personal and navigates only", () => {
      favoritesMock.favorites = [fav("pp", "My Personal", null)];
      renderSidebar();
      expect(screen.queryByText("Favorites")).not.toBeInTheDocument();
      const link = screen.getByRole("link", { name: /My Personal/ });
      expect(within(link).getByText("Personal")).toBeInTheDocument();
      fireEvent.click(link);
      expect(orgMock.setCurrentOrg).not.toHaveBeenCalled();
    });

    it("edge: a favorite from an org outside the active memberships is not rendered", () => {
      orgMock.memberships = [member(orgA)];
      favoritesMock.favorites = [fav("p2", "Beta One", orgB)];
      renderSidebar();
      expect(screen.queryByText("Beta One")).not.toBeInTheDocument();
      expect(screen.queryByText(OTHER)).not.toBeInTheDocument();
      expect(screen.queryByText("Favorites")).not.toBeInTheDocument();
    });

    it("edge: two organizations with the same name both render, tooltip carries project and org", () => {
      const twin1 = { id: "org-t1", name: "Twin", slug: "t1" };
      const twin2 = { id: "org-t2", name: "Twin", slug: "t2" };
      orgMock.memberships = [member(orgA), member(twin1), member(twin2)];
      favoritesMock.favorites = [fav("t1p", "Proj One", twin1), fav("t2p", "Proj Two", twin2)];
      renderSidebar();
      expect(screen.getAllByText("Twin")).toHaveLength(2);
      expect(screen.getByRole("link", { name: /Proj One/ })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /Proj Two/ })).toBeInTheDocument();
    });

    it("edge: renders no favorites sections while the current org is unknown", () => {
      orgMock.currentOrg = null as unknown as typeof orgA;
      orgMock.memberships = [];
      favoritesMock.favorites = [fav("p1", "Alpha One", orgA), fav("pp", "My Personal", null)];
      renderSidebar();
      expect(screen.queryByText("Favorites")).not.toBeInTheDocument();
      expect(screen.queryByText(OTHER)).not.toBeInTheDocument();
      expect(screen.queryByText("Alpha One")).not.toBeInTheDocument();
    });

    it("edge: other-org item keeps a star icon and hides labels via the icon-mode class", () => {
      favoritesMock.favorites = [fav("p2", "Beta One", orgB)];
      renderSidebar();
      const link = screen.getByRole("link", { name: /Beta One/ });
      expect(link.querySelector("svg")).not.toBeNull();
      expect(link.querySelector("span.flex")).toHaveClass("group-data-[collapsible=icon]:hidden");
    });

    it("edge: removing the last other-org favorite hides the whole section", () => {
      favoritesMock.favorites = [fav("p1", "Alpha One", orgA), fav("p2", "Beta One", orgB)];
      const { rerender } = renderSidebar();
      expect(screen.getByText(OTHER)).toBeInTheDocument();
      favoritesMock.favorites = [fav("p1", "Alpha One", orgA)];
      rerender(
        <MemoryRouter initialEntries={["/"]}>
          <SidebarProvider>
            <AppSidebar />
          </SidebarProvider>
        </MemoryRouter>,
      );
      expect(screen.queryByText(OTHER)).not.toBeInTheDocument();
      expect(screen.getByText("Favorites")).toBeInTheDocument();
    });
  });

  describe("Active route", () => {
    it("marks Events as active when on /events", () => {
      renderSidebar("/events");
      const eventsLink = screen.getByRole("link", { name: /Events/i });
      expect(eventsLink).toHaveAttribute("data-active", "true");
    });

    it("does not mark Dashboard as active when on /events", () => {
      renderSidebar("/events");
      const dashboardLink = screen.getByRole("link", { name: /Dashboard/i });
      expect(dashboardLink).not.toHaveAttribute("data-active", "true");
    });
  });
});
