import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { PersonalOrganizationsSection } from "./PersonalOrganizationsSection";
import type { Organization } from "@/lib/types";

const mockUseUserOrganizationsPage = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useUserOrganizationsPage: (args: { page: number; perPage: number }) => mockUseUserOrganizationsPage(args),
}));

function orgs(start: number, n: number): Organization[] {
  return Array.from({ length: n }, (_, i) => ({
    id: `o${start + i}`,
    name: `Org ${start + i}`,
    userRole: "member",
  })) as Organization[];
}

function pageResult(data: Organization[], meta: { current_page: number; total_pages: number; total_count: number; per_page: number }) {
  return { data: { data, meta }, isLoading: false, isError: false };
}

describe("PersonalOrganizationsSection", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("renders role badge from camelCase userRole (API serializer)", () => {
    mockUseUserOrganizationsPage.mockReturnValue(
      pageResult(
        [{ id: "o1", name: "Dualboot Partners", userRole: "member" }] as Organization[],
        { current_page: 1, total_pages: 1, total_count: 1, per_page: 25 },
      ),
    );

    render(<PersonalOrganizationsSection />);

    expect(screen.getByText("Dualboot Partners")).toBeInTheDocument();
    expect(screen.getByText("Member")).toBeInTheDocument();
  });

  it("falls back to snake_case user_role", () => {
    mockUseUserOrganizationsPage.mockReturnValue(
      pageResult(
        [{ id: "o2", name: "Legacy Org", user_role: "owner" }] as Organization[],
        { current_page: 1, total_pages: 1, total_count: 1, per_page: 25 },
      ),
    );

    render(<PersonalOrganizationsSection />);

    expect(screen.getByText("Legacy Org")).toBeInTheDocument();
    expect(screen.getByText("Owner")).toBeInTheDocument();
  });

  it("first page shows rows, total count and a disabled Previous", () => {
    mockUseUserOrganizationsPage.mockReturnValue(
      pageResult(orgs(1, 25), { current_page: 1, total_pages: 3, total_count: 60, per_page: 25 }),
    );

    render(<PersonalOrganizationsSection />);

    expect(mockUseUserOrganizationsPage).toHaveBeenCalledWith({ page: 1, perPage: 25 });
    expect(screen.getByText("Showing 25 of 60 organizations")).toBeInTheDocument();
    expect(screen.getByText("Page 1 of 3")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Previous" })).toBeDisabled();
    expect(screen.getByRole("button", { name: "Next" })).toBeEnabled();
  });

  it("Next fetches page 2 and renders its rows", async () => {
    mockUseUserOrganizationsPage.mockImplementation(({ page }: { page: number }) =>
      page === 1
        ? pageResult(orgs(1, 25), { current_page: 1, total_pages: 3, total_count: 60, per_page: 25 })
        : pageResult(orgs(26, 25), { current_page: 2, total_pages: 3, total_count: 60, per_page: 25 }),
    );

    render(<PersonalOrganizationsSection />);
    await userEvent.click(screen.getByRole("button", { name: "Next" }));

    expect(mockUseUserOrganizationsPage).toHaveBeenLastCalledWith({ page: 2, perPage: 25 });
    expect(screen.getByText("Org 26")).toBeInTheDocument();
    expect(screen.queryByText("Org 1")).not.toBeInTheDocument();
    expect(screen.getByText("Page 2 of 3")).toBeInTheDocument();
  });

  it("single-page list shows the count and no Previous/Next/Page controls", () => {
    mockUseUserOrganizationsPage.mockReturnValue(
      pageResult(orgs(1, 3), { current_page: 1, total_pages: 1, total_count: 3, per_page: 25 }),
    );

    render(<PersonalOrganizationsSection />);

    expect(screen.getByText("Showing 3 of 3 organizations")).toBeInTheDocument();
    expect(screen.getByText("3 organizations")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Previous" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Next" })).not.toBeInTheDocument();
    expect(screen.queryByText(/^Page \d+ of/)).not.toBeInTheDocument();
  });

  it("exactly one full page (25 of 25) shows no pager", () => {
    mockUseUserOrganizationsPage.mockReturnValue(
      pageResult(orgs(1, 25), { current_page: 1, total_pages: 1, total_count: 25, per_page: 25 }),
    );

    render(<PersonalOrganizationsSection />);

    expect(screen.queryByRole("button", { name: "Next" })).not.toBeInTheDocument();
  });

  it("changing page size resets to page 1 and refetches with the new size", async () => {
    mockUseUserOrganizationsPage.mockImplementation(({ page }: { page: number }) =>
      pageResult(orgs(1, 25), { current_page: page, total_pages: 3, total_count: 60, per_page: 25 }),
    );

    render(<PersonalOrganizationsSection />);
    await userEvent.click(screen.getByRole("button", { name: "Next" }));
    expect(mockUseUserOrganizationsPage).toHaveBeenLastCalledWith({ page: 2, perPage: 25 });

    await userEvent.click(screen.getByRole("combobox", { name: "Organizations per page" }));
    await userEvent.click(await screen.findByRole("option", { name: "10 / page" }));

    expect(mockUseUserOrganizationsPage).toHaveBeenLastCalledWith({ page: 1, perPage: 10 });
  });

  it("clamps to the last valid page when the list shrinks under the current page", async () => {
    let totalPages = 3;
    mockUseUserOrganizationsPage.mockImplementation(({ page }: { page: number }) =>
      pageResult(page > totalPages ? [] : orgs(1, 25), {
        current_page: page,
        total_pages: totalPages,
        total_count: totalPages * 25,
        per_page: 25,
      }),
    );

    const { rerender } = render(<PersonalOrganizationsSection />);
    await userEvent.click(screen.getByRole("button", { name: "Next" }));
    await userEvent.click(screen.getByRole("button", { name: "Next" }));
    expect(screen.getByText("Page 3 of 3")).toBeInTheDocument();

    // The user leaves an organization: the last page disappears.
    totalPages = 2;
    rerender(<PersonalOrganizationsSection />);

    expect(await screen.findByText("Page 2 of 2")).toBeInTheDocument();
    expect(mockUseUserOrganizationsPage).toHaveBeenLastCalledWith({ page: 2, perPage: 25 });
  });

  it("shows the existing error text on failure and no controls", () => {
    mockUseUserOrganizationsPage.mockReturnValue({ data: undefined, isLoading: false, isError: true });

    render(<PersonalOrganizationsSection />);

    expect(screen.getByText("Could not load organizations.")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Next" })).not.toBeInTheDocument();
  });

  it("shows the empty state with no controls for zero organizations", () => {
    mockUseUserOrganizationsPage.mockReturnValue(
      pageResult([], { current_page: 1, total_pages: 0, total_count: 0, per_page: 25 }),
    );

    render(<PersonalOrganizationsSection />);

    expect(screen.getByText("No organizations yet.")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Next" })).not.toBeInTheDocument();
  });
});
