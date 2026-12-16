import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, fireEvent, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { Onboarding } from "./Onboarding";

const mockNavigate = vi.fn();
vi.mock("react-router-dom", async (importOriginal) => {
  const actual = await importOriginal<typeof import("react-router-dom")>();
  return { ...actual, useNavigate: () => mockNavigate };
});

const mockLogout = vi.fn();
vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => ({ logout: mockLogout }),
}));

const orgState = vi.hoisted(() => ({
  organizations: [] as unknown[],
  isInitialized: true,
  refreshOrganizations: vi.fn(),
}));
vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => orgState,
}));

const invitationState = vi.hoisted(() => ({
  data: [] as unknown[],
  mutateAsync: vi.fn(),
}));
vi.mock("@/hooks/useApi", () => ({
  useCheckPendingInvitations: () => ({
    data: invitationState.data,
    isLoading: false,
    refetch: vi.fn(),
  }),
  useAcceptInvitation: () => ({ mutateAsync: invitationState.mutateAsync }),
}));

function renderPage() {
  return render(
    <MemoryRouter>
      <Onboarding />
    </MemoryRouter>
  );
}

describe("Onboarding", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    orgState.organizations = [];
    orgState.isInitialized = true;
    invitationState.data = [];
  });

  it("shows the invitation copy and Log out with no invitations", () => {
    renderPage();
    expect(screen.getByText(/ask your admin for an invitation/i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /log out/i })).toBeInTheDocument();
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

  it("lists a pending invitation and accepts it", async () => {
    invitationState.data = [
      {
        id: "inv-1",
        token: "tok-1",
        expired: false,
        invitedByName: "Alice",
        organization: { name: "Acme" },
      },
    ];
    invitationState.mutateAsync.mockResolvedValue({ data: { organization: { id: "o1" } } });
    orgState.refreshOrganizations.mockResolvedValue(undefined);

    renderPage();
    expect(screen.getByText("Acme")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: /accept/i }));

    await waitFor(() => expect(invitationState.mutateAsync).toHaveBeenCalledWith("tok-1"));
    await waitFor(() => expect(mockNavigate).toHaveBeenCalledWith("/"));
  });

  it("redirects to the dashboard when the user already has organizations", async () => {
    orgState.organizations = [{ id: "o1" }];
    renderPage();
    await waitFor(() =>
      expect(mockNavigate).toHaveBeenCalledWith("/", { replace: true })
    );
  });
});
