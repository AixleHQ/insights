import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, fireEvent, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { OrganizationWelcomeGate } from "./OrganizationWelcomeGate";

const mockAcknowledgeAllPendingWelcomes = vi.fn().mockResolvedValue(undefined);
const mockAcknowledgeWelcome = vi.fn().mockResolvedValue(undefined);

const h = vi.hoisted(() => ({
  org: {
    pendingWelcomeOrg: null as { id: string; name: string } | null,
    isInitialized: true,
    isLoading: false,
    pendingViewerWelcomeOrgIds: [] as string[],
  },
}));

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    ...h.org,
    acknowledgeWelcome: mockAcknowledgeWelcome,
    acknowledgeAllPendingWelcomes: mockAcknowledgeAllPendingWelcomes,
  }),
}));

function renderGate(path = "/") {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="*" element={<OrganizationWelcomeGate />} />
      </Routes>
    </MemoryRouter>
  );
}

describe("OrganizationWelcomeGate", () => {
  beforeEach(() => {
    mockAcknowledgeAllPendingWelcomes.mockClear();
    mockAcknowledgeWelcome.mockReset();
    mockAcknowledgeWelcome.mockResolvedValue(undefined);
    mockAcknowledgeAllPendingWelcomes.mockResolvedValue(undefined);
    h.org = { pendingWelcomeOrg: null, pendingViewerWelcomeOrgIds: [], isInitialized: true, isLoading: false };
  });

  it("renders nothing when there is no pending welcome org", () => {
    renderGate("/");
    expect(screen.queryByText("You're connected")).not.toBeInTheDocument();
  });

  it("renders nothing while org context isn't initialized yet", () => {
    h.org = { pendingWelcomeOrg: { id: "org-1", name: "Acme" }, pendingViewerWelcomeOrgIds: [], isInitialized: false, isLoading: false };
    renderGate("/");
    expect(screen.queryByText("You're connected")).not.toBeInTheDocument();
  });

  it("shows the welcome card for an unwelcomed organization", () => {
    h.org = { pendingWelcomeOrg: { id: "org-1", name: "Acme" }, pendingViewerWelcomeOrgIds: [], isInitialized: true, isLoading: false };
    renderGate("/");
    expect(screen.getByText("You're connected")).toBeInTheDocument();
    expect(screen.getByText("Acme")).toBeInTheDocument();
  });

  // Header is sticky z-50; overlay must be z-[60]. jsdom does not paint, so assert the class.
  it("stacks the overlay above the sticky z-50 page header", () => {
    h.org = {
      pendingWelcomeOrg: { id: "org-1", name: "Acme" },
      isInitialized: true,
      isLoading: false,
      pendingViewerWelcomeOrgIds: [],
    };
    renderGate("/");
    const overlay = screen.getByText("You're connected").closest(".fixed");
    expect(overlay).toHaveClass("z-[60]");
  });

  it("is suppressed on /invitations/:token since that page owns its own copy", () => {
    h.org = { pendingWelcomeOrg: { id: "org-1", name: "Acme" }, pendingViewerWelcomeOrgIds: [], isInitialized: true, isLoading: false };
    renderGate("/invitations/tok-123");
    expect(screen.queryByText("You're connected")).not.toBeInTheDocument();
  });

  it("acknowledges all pending welcomes when the user continues", () => {
    h.org = { pendingWelcomeOrg: { id: "org-1", name: "Acme" }, pendingViewerWelcomeOrgIds: [], isInitialized: true, isLoading: false };
    renderGate("/");
    fireEvent.click(screen.getByText("Continue to dashboard"));
    expect(mockAcknowledgeAllPendingWelcomes).toHaveBeenCalledTimes(1);
  });

  it("dismisses the overlay even when acknowledging fails, instead of getting stuck", async () => {
    mockAcknowledgeAllPendingWelcomes.mockRejectedValueOnce(new Error("Not found"));
    const consoleErrorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    h.org = { pendingWelcomeOrg: { id: "org-1", name: "Acme" }, pendingViewerWelcomeOrgIds: [], isInitialized: true, isLoading: false };
    renderGate("/");
    expect(screen.getByText("You're connected")).toBeInTheDocument();

    fireEvent.click(screen.getByText("Continue to dashboard"));

    await waitFor(() => expect(screen.queryByText("You're connected")).not.toBeInTheDocument());
    consoleErrorSpy.mockRestore();
  });

  describe("viewer memberships", () => {
    it("shows no card and silently acknowledges a viewer-only pending org", async () => {
      h.org = { pendingWelcomeOrg: null, pendingViewerWelcomeOrgIds: ["org-v"], isInitialized: true, isLoading: false };
      renderGate("/");
      expect(screen.queryByText("You're connected")).not.toBeInTheDocument();
      expect(screen.queryByText(/npx -y @aixle\/insights/)).not.toBeInTheDocument();
      await waitFor(() => expect(mockAcknowledgeWelcome).toHaveBeenCalledTimes(1));
      expect(mockAcknowledgeWelcome).toHaveBeenCalledWith("org-v");
    });

    it("shows the card for the non-viewer org and acks the viewer org per-org, not in bulk", async () => {
      h.org = {
        pendingWelcomeOrg: { id: "org-b", name: "Beta" },
        pendingViewerWelcomeOrgIds: ["org-a"],
        isInitialized: true,
        isLoading: false,
      };
      renderGate("/");
      expect(screen.getByText("You're connected")).toBeInTheDocument();
      expect(screen.getByText("Beta")).toBeInTheDocument();
      await waitFor(() => expect(mockAcknowledgeWelcome).toHaveBeenCalledWith("org-a"));
      expect(mockAcknowledgeWelcome).not.toHaveBeenCalledWith("org-b");
      expect(mockAcknowledgeAllPendingWelcomes).not.toHaveBeenCalled();
    });

    it("makes one attempt per org id when the acknowledge fails, and logs the error", async () => {
      mockAcknowledgeWelcome.mockRejectedValue(new Error("boom"));
      const consoleErrorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      h.org = { pendingWelcomeOrg: null, pendingViewerWelcomeOrgIds: ["org-v"], isInitialized: true, isLoading: false };
      const { rerender } = renderGate("/");
      await waitFor(() => expect(consoleErrorSpy).toHaveBeenCalled());
      h.org = { ...h.org, pendingViewerWelcomeOrgIds: ["org-v"] };
      rerender(
        <MemoryRouter initialEntries={["/"]}>
          <Routes>
            <Route path="*" element={<OrganizationWelcomeGate />} />
          </Routes>
        </MemoryRouter>
      );
      expect(screen.queryByText("You're connected")).not.toBeInTheDocument();
      expect(mockAcknowledgeWelcome).toHaveBeenCalledTimes(1);
      consoleErrorSpy.mockRestore();
    });

    it("waits for the org context to initialize before acknowledging", () => {
      h.org = { pendingWelcomeOrg: null, pendingViewerWelcomeOrgIds: ["org-v"], isInitialized: false, isLoading: false };
      renderGate("/");
      expect(mockAcknowledgeWelcome).not.toHaveBeenCalled();
    });
  });
});
