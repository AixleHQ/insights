import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, fireEvent } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import NoActiveOrganization from "./NoActiveOrganization";

const mockLogout = vi.fn();
vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => ({ logout: mockLogout }),
}));

function renderPage() {
  return render(
    <MemoryRouter>
      <NoActiveOrganization />
    </MemoryRouter>
  );
}

describe("NoActiveOrganization", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("renders title and invitation copy", () => {
    renderPage();
    expect(screen.getByText("No active organization")).toBeInTheDocument();
    expect(screen.getByText(/ask your admin for an invitation/i)).toBeInTheDocument();
  });

  it("offers no organization creation", () => {
    renderPage();
    expect(screen.queryByRole("button", { name: /create organization/i })).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/organization name/i)).not.toBeInTheDocument();
  });

  it("calls logout when Log out is clicked", () => {
    renderPage();
    fireEvent.click(screen.getByRole("button", { name: /log out/i }));
    expect(mockLogout).toHaveBeenCalledOnce();
  });
});
