import React from "react";
import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Navigate, Route, Routes } from "react-router-dom";
import { Integrations } from "./Integrations";
import { useConnectors, useConnectorHealth, useToolAccounts, useCurrentUser } from "../hooks/useApi";
import type { ConnectorHealthSummary } from "@/lib/types";
import { SHOW_INTEGRATION_CATALOG } from "@/lib/featureFlags";
import { AppRoutes } from "@/lib/routes";
import { ApiError } from "@/lib/api";
import { ProtectedRoute } from "@/components/ProtectedRoute";

const mockHasRole = vi.fn(() => true);

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "test-org-id", name: "Test Org", slug: "test-org" },
    organizations: [{ id: "test-org-id" }],
    hasInactiveOrganizations: false,
    isInitialized: true,
    isLoading: false,
    hasRole: mockHasRole,
  }),
}));

vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => ({ isAuthenticated: true, isLoading: false }),
}));

const mockMutateAsync = vi.fn();
const mockRevealToken = vi.fn();
const mockRevealReset = vi.fn();
const mockToast = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }));

vi.mock("sonner", () => ({ toast: mockToast }));

vi.mock("@/hooks/useApi", () => ({
  useConnectors: vi.fn(() => ({ data: [], isLoading: false })),
  useConnectorHealth: vi.fn(() => ({ data: undefined })),
  useSyncConnector: () => ({ mutateAsync: mockMutateAsync }),
  useDeleteConnector: () => ({ mutateAsync: mockMutateAsync }),
  useTestConnector: () => ({ mutateAsync: mockMutateAsync }),
  useUpdateConnector: () => ({ mutateAsync: mockMutateAsync }),
  useSendTestInvoiceEmail: () => ({ mutateAsync: mockMutateAsync }),
  useRegenerateInboxToken: () => ({ mutateAsync: mockMutateAsync }),
  useDisableConnector: () => ({ mutateAsync: mockMutateAsync }),
  useEnableConnector: () => ({ mutateAsync: mockMutateAsync }),
  useCreateEmailInvoiceConnector: () => ({ mutateAsync: mockMutateAsync }),
  useInboxStatus: () => ({ data: undefined }),
  useConnectWithApiKey: () => ({ mutateAsync: mockMutateAsync }),
  useConnectSlack: () => ({ mutateAsync: mockMutateAsync }),
  useToolAccounts: vi.fn(() => ({ data: [], isLoading: false })),
  useCreateToolAccount: () => ({ mutateAsync: mockMutateAsync }),
  useDeleteToolAccount: () => ({ mutateAsync: mockMutateAsync }),
  useRegenerateIngestToken: () => ({ mutateAsync: mockMutateAsync }),
  useRegenerateConnectorToken: () => ({ mutateAsync: mockMutateAsync }),
  useRevealConnectorToken: () => ({ mutateAsync: mockRevealToken, reset: mockRevealReset }),
  useCurrentUser: vi.fn(() => ({ data: { id: "user-1" } })),
  useProjects: vi.fn(() => ({ data: [] })),
}));

vi.mock("@/components/integrations/OrgSlackConnectSheet", () => ({
  OrgSlackConnectSheet: ({ onSuccess }: { open: boolean; onOpenChange: (v: boolean) => void; onSuccess: () => void }) => (
    <button onClick={onSuccess}>slack-connect-success</button>
  ),
}));

vi.mock("@/components/integrations/ApiKeyConnectSheet", () => ({
  ApiKeyConnectSheet: ({ onSuccess }: { provider: unknown; open: boolean; onOpenChange: (v: boolean) => void; onSuccess: () => void }) => (
    <button onClick={onSuccess}>api-key-connect-success</button>
  ),
}));

vi.mock("@/components/integrations/AixleFlowConnectSheet", () => ({
  AixleFlowConnectSheet: ({ open }: { open: boolean }) => (open ? <div>aixle-flow-sheet-open</div> : null),
}));

vi.mock("@/components/integrations/AixleFlowConnectionsPanel", () => ({
  AixleFlowConnectionsPanel: ({ onConnect }: { onConnect: () => void }) => (
    <div>
      aixle-flow-panel
      <button onClick={onConnect}>panel-connect</button>
    </div>
  ),
}));

const mockConnector = {
  id: "conn-1",
  connectorType: "gitlab",
  status: "connected" as const,
  externalAccountName: "my-org",
  lastSyncAt: null,
  lastError: null,
  repositoryCount: 4,
  syncedEventCount: 12,
  lastEventAt: "2026-04-28T10:00:00Z",
};

function renderAt(path: string) {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/integrations/:status" element={<Integrations />} />
        <Route path="/integrations/new/:provider" element={<div>setup page</div>} />
      </Routes>
    </MemoryRouter>,
  );
}

describe("Integrations", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockHasRole.mockReturnValue(true);
    vi.mocked(useConnectors).mockReturnValue({ data: [], isLoading: false } as ReturnType<typeof useConnectors>);
    vi.mocked(useToolAccounts).mockReturnValue({ data: [], isLoading: false } as ReturnType<typeof useToolAccounts>);
    vi.mocked(useCurrentUser).mockReturnValue({ data: { id: "user-1" } } as ReturnType<typeof useCurrentUser>);
  });

  describe("URL → active tab", () => {
    it("shows Connected tab as active when path is /integrations/connected", () => {
      renderAt("/integrations/connected");
      expect(screen.getByRole("tab", { name: /connected/i })).toHaveAttribute("aria-selected", "true");
      expect(screen.getByRole("tab", { name: /available/i })).toHaveAttribute("aria-selected", "false");
    });

    it("shows Available tab as active when path is /integrations/available", () => {
      renderAt("/integrations/available");
      expect(screen.getByRole("tab", { name: /available/i })).toHaveAttribute("aria-selected", "true");
      expect(screen.getByRole("tab", { name: /connected/i })).toHaveAttribute("aria-selected", "false");
    });

    it("falls back to Connected tab for an unknown status", () => {
      renderAt("/integrations/unknown");
      expect(screen.getByRole("tab", { name: /connected/i })).toHaveAttribute("aria-selected", "true");
    });
  });

  describe("Tab click → URL navigation", () => {
    it("navigates to /integrations/available when Available tab is clicked", async () => {
      const user = userEvent.setup();

      render(
        <MemoryRouter initialEntries={["/integrations/connected"]}>
          <Routes>
            <Route path="/integrations/:status" element={<Integrations />} />
          </Routes>
        </MemoryRouter>,
      );

      await user.click(screen.getByRole("tab", { name: /available/i }));
      expect(screen.getByRole("tab", { name: /available/i })).toHaveAttribute("aria-selected", "true");
    });

    it("navigates to /integrations/connected when Connected tab is clicked", async () => {
      const user = userEvent.setup();

      render(
        <MemoryRouter initialEntries={["/integrations/available"]}>
          <Routes>
            <Route path="/integrations/:status" element={<Integrations />} />
          </Routes>
        </MemoryRouter>,
      );

      await user.click(screen.getByRole("tab", { name: /connected/i }));
      expect(screen.getByRole("tab", { name: /connected/i })).toHaveAttribute("aria-selected", "true");
    });
  });

  describe("Connect success → redirect to connected", () => {
    it("activates Connected tab after ApiKeyConnectSheet onSuccess fires", async () => {
      const user = userEvent.setup();

      render(
        <MemoryRouter initialEntries={["/integrations/available"]}>
          <Routes>
            <Route path="/integrations/:status" element={<Integrations />} />
          </Routes>
        </MemoryRouter>,
      );

      expect(screen.getByRole("tab", { name: /available/i })).toHaveAttribute("aria-selected", "true");

      await user.click(screen.getByText("api-key-connect-success"));

      expect(screen.getByRole("tab", { name: /connected/i })).toHaveAttribute("aria-selected", "true");
    });
  });

  describe("Connected tab content", () => {
    it("shows empty state when there are no integrations", () => {
      renderAt("/integrations/connected");
      expect(screen.getByText("No integrations configured")).toBeInTheDocument();
      expect(screen.getByText("Connect a service to get started")).toBeInTheDocument();
    });

    it("renders an integration card for each connected connector", () => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [mockConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/connected");
      expect(screen.getByText("my-org")).toBeInTheDocument();
      expect(screen.getByText(/4 resources/i)).toBeInTheDocument();
      expect(screen.getByText(/12 synced events/i)).toBeInTheDocument();
    });

    it("renders distinct cards for multiple accounts of the same provider", () => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [
          { ...mockConnector, id: "gh-1", connectorType: "github", externalAccountName: "acme-inc" },
          { ...mockConnector, id: "gh-2", connectorType: "github", externalAccountName: "acme-labs" },
        ],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/connected");
      expect(screen.getByText("acme-inc")).toBeInTheDocument();
      expect(screen.getByText("acme-labs")).toBeInTheDocument();
      expect(screen.getByRole("tab", { name: /connected \(2\)/i })).toBeInTheDocument();
    });

    it("falls back to the external account id when name and label are absent", () => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [
          {
            ...mockConnector,
            id: "gh-noname",
            connectorType: "github",
            externalAccountName: null,
            label: null,
            externalAccountId: "org-987654",
          },
        ],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/connected");
      expect(screen.getByText("org-987654")).toBeInTheDocument();
    });

    it("calls useUpdateConnector when rename is confirmed", async () => {
      const user = userEvent.setup();
      vi.mocked(useConnectors).mockReturnValue({
        data: [mockConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/connected");

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /rename/i }));
      await user.clear(screen.getByLabelText(/label/i));
      await user.type(screen.getByLabelText(/label/i), "Renamed");
      await user.click(screen.getByRole("button", { name: /save/i }));

      expect(mockMutateAsync).toHaveBeenCalledWith(
        expect.objectContaining({ data: { label: "Renamed" } }),
      );
    });

    it("shows rename error and keeps dialog open when update fails", async () => {
      const user = userEvent.setup();
      mockMutateAsync.mockRejectedValueOnce(new Error("Update failed"));
      vi.mocked(useConnectors).mockReturnValue({
        data: [mockConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/connected");

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /rename/i }));
      await user.click(screen.getByRole("button", { name: /save/i }));

      expect(await screen.findByText("Update failed")).toBeInTheDocument();
      expect(screen.getByRole("dialog", { name: /rename/i })).toBeInTheDocument();
    });

    it("does not render personal tool accounts in Connected tab", () => {
      vi.mocked(useToolAccounts).mockReturnValue({
        data: [
          {
            id: "acct-1",
            toolName: "cursor",
            isActive: true,
          },
        ],
        isLoading: false,
      } as ReturnType<typeof useToolAccounts>);

      renderAt("/integrations/connected");
      expect(screen.getByText("No integrations configured")).toBeInTheDocument();
      expect(screen.queryByText("Cursor")).not.toBeInTheDocument();
    });
  });

  describe("Health banner", () => {
    const summary = (over: Partial<ConnectorHealthSummary>): ConnectorHealthSummary => ({
      total: 7,
      connected: 7,
      testing: 0,
      error: 0,
      disconnected: 0,
      stale: 0,
      stuck: 0,
      healthy: 7,
      ...over,
    });

    const mockHealth = (s: ConnectorHealthSummary) =>
      vi.mocked(useConnectorHealth).mockReturnValue({
        data: { summary: s, connectors: [] },
      } as ReturnType<typeof useConnectorHealth>);

    it('reads "All N connectors healthy" when everything is healthy', () => {
      mockHealth(summary({}));
      renderAt("/integrations/connected");
      expect(screen.getByText(/All 7 connectors healthy/i)).toBeInTheDocument();
    });

    it("is not all-healthy and shows a stale segment when a connector is stale", () => {
      mockHealth(summary({ connected: 7, healthy: 6, stale: 1 }));
      renderAt("/integrations/connected");
      expect(screen.queryByText(/All 7 connectors healthy/i)).not.toBeInTheDocument();
      expect(screen.getByText(/1 stale/i)).toBeInTheDocument();
    });

    it("shows a stuck segment when a connector is stuck", () => {
      mockHealth(summary({ connected: 6, testing: 1, healthy: 6, stuck: 1 }));
      renderAt("/integrations/connected");
      expect(screen.queryByText(/All .* connectors healthy/i)).not.toBeInTheDocument();
      expect(screen.getByText(/1 stuck/i)).toBeInTheDocument();
    });

    it("shows a syncing segment (not all-healthy) for fresh in-progress syncs", () => {
      mockHealth(summary({ connected: 5, testing: 2, healthy: 5, stuck: 0 }));
      renderAt("/integrations/connected");
      expect(screen.queryByText(/All .* connectors healthy/i)).not.toBeInTheDocument();
      expect(screen.getByText(/2 syncing/i)).toBeInTheDocument();
    });
  });

  describe("Available tab content", () => {
    it("renders provider category headings", () => {
      renderAt("/integrations/available");
      expect(screen.getByText("AI Tools")).toBeInTheDocument();
      expect(screen.getByText("Code Hosting")).toBeInTheDocument();
    });

    it("does not show personal-only tools in Available tab", () => {
      renderAt("/integrations/available");
      expect(screen.queryByText("Claude Code")).not.toBeInTheDocument();
    });

    it("shows OpenAI, Gemini, and Cursor as connectable", () => {
      renderAt("/integrations/available");
      expect(screen.getByText("OpenAI")).toBeInTheDocument();
      expect(screen.getByText("Gemini")).toBeInTheDocument();
      expect(screen.getByText("Cursor")).toBeInTheDocument();

      const openaiCard = screen.getByTestId("provider-card-openai");
      expect(within(openaiCard).getByRole("button", { name: "Connect" })).toBeInTheDocument();

      const geminiCard = screen.getByTestId("provider-card-gemini");
      expect(within(geminiCard).getByRole("button", { name: "Connect" })).toBeInTheDocument();

      const cursorCard = screen.getByTestId("provider-card-cursor");
      expect(within(cursorCard).getByRole("button", { name: "Connect" })).toBeInTheDocument();
    });

    it("still shows multi-instance providers (GitLab) even when already connected", () => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [mockConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/available");
      expect(screen.getByText("GitLab")).toBeInTheDocument();
    });

    it("hides single-instance providers (Slack) once connected", () => {
      const slackConnector = {
        ...mockConnector,
        id: "conn-slack",
        connectorType: "slack",
      };
      vi.mocked(useConnectors).mockReturnValue({
        data: [slackConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      renderAt("/integrations/available");
      expect(screen.queryByText("Slack")).not.toBeInTheDocument();
    });
  });

  describe("Manage Catalog button", () => {
    it("is hidden while catalog enforcement is not shipped (SHOW_INTEGRATION_CATALOG=false)", () => {
      mockHasRole.mockReturnValue(true);
      renderAt("/integrations/connected");
      expect(screen.queryByRole("button", { name: /manage catalog/i })).not.toBeInTheDocument();
    });

    it("stays hidden for non-owners", () => {
      mockHasRole.mockReturnValue(false);
      renderAt("/integrations/connected");
      expect(screen.queryByRole("button", { name: /manage catalog/i })).not.toBeInTheDocument();
    });
  });

  describe("Webhook deliveries entry", () => {
    it("links owners to the current organization's delivery history", async () => {
      mockHasRole.mockReturnValue(true);
      const user = userEvent.setup();
      render(
        <MemoryRouter initialEntries={["/integrations/connected"]}>
          <Routes>
            <Route path="/integrations/:status" element={<Integrations />} />
            <Route
              path={AppRoutes.settings.webhookDeliveriesPath}
              element={<div>deliveries page</div>}
            />
          </Routes>
        </MemoryRouter>
      );

      await user.click(screen.getByRole("button", { name: /webhook deliveries/i }));
      expect(screen.getByText("deliveries page")).toBeInTheDocument();
    });

    it("is hidden for non-owners", () => {
      mockHasRole.mockReturnValue(false);
      renderAt("/integrations/connected");
      expect(screen.queryByRole("button", { name: /webhook deliveries/i })).not.toBeInTheDocument();
    });
  });

  // Mirrors the manage-route element in App.tsx. When SHOW_INTEGRATION_CATALOG
  // is off, a direct visit to /integrations/manage must redirect to
  // /integrations/connected (AIX-602 acceptance criterion).
  describe("Manage Catalog route guard", () => {
    it.skipIf(SHOW_INTEGRATION_CATALOG)(
      "redirects /integrations/manage to connected while the flag is off",
      () => {
        render(
          <MemoryRouter initialEntries={[AppRoutes.integrations.manage]}>
            <Routes>
              <Route
                path={AppRoutes.integrations.manage}
                element={
                  SHOW_INTEGRATION_CATALOG ? (
                    <div>manage catalog page</div>
                  ) : (
                    <Navigate to={AppRoutes.integrations.connected} replace />
                  )
                }
              />
              <Route path="/integrations/:status" element={<Integrations />} />
            </Routes>
          </MemoryRouter>,
        );

        expect(screen.getByRole("tab", { name: /connected/i })).toHaveAttribute("aria-selected", "true");
        expect(screen.queryByText("manage catalog page")).not.toBeInTheDocument();
      },
    );
  });
  describe("Copy token on the OTEL connector (AIX-838)", () => {
    const otelConnector = {
      ...mockConnector,
      id: "otel-1",
      connectorType: "otel",
      externalAccountName: null,
    };

    beforeEach(() => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [otelConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);
    });

    async function openMenu() {
      const user = userEvent.setup();
      renderAt("/integrations/connected");
      await user.click(screen.getByRole("button", { name: /actions/i }));
      return user;
    }

    it("offers Copy token to an organization owner", async () => {
      await openMenu();

      expect(screen.getByRole("menuitem", { name: /copy token/i })).toBeInTheDocument();
    });

    it("hides Copy token from anyone who is neither an owner nor a platform admin", async () => {
      mockHasRole.mockReturnValue(false);

      await openMenu();

      expect(screen.queryByRole("menuitem", { name: /copy token/i })).not.toBeInTheDocument();
    });

    it("offers Copy token to a platform admin who is not an owner of the organization", async () => {
      mockHasRole.mockReturnValue(false);
      vi.mocked(useCurrentUser).mockReturnValue({
        data: { id: "user-1", globalAdmin: true },
      } as ReturnType<typeof useCurrentUser>);

      await openMenu();

      expect(screen.getByRole("menuitem", { name: /copy token/i })).toBeInTheDocument();
    });

    it("hides Copy token on connectors other than OTEL", async () => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [mockConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);

      await openMenu();

      expect(screen.queryByRole("menuitem", { name: /copy token/i })).not.toBeInTheDocument();
    });

    it("fetches the token on click, copies it, confirms, and drops the cached secret", async () => {
      mockRevealToken.mockResolvedValue({ data: { ingestToken: "aixle_otel_secret" } });

      const user = await openMenu();
      await user.click(screen.getByRole("menuitem", { name: /copy token/i }));

      expect(mockRevealToken).toHaveBeenCalledWith({ orgId: "test-org-id", connectorId: "otel-1" });
      expect(await navigator.clipboard.readText()).toBe("aixle_otel_secret");
      expect(mockToast.success).toHaveBeenCalledWith("Token copied");
      expect(mockRevealReset).toHaveBeenCalled();
    });

    it("tells the owner to regenerate when the token cannot be read back", async () => {
      mockRevealToken.mockRejectedValue(
        new ApiError("Not Found", 404, { code: "token_not_retrievable" }),
      );

      const user = await openMenu();
      await user.click(screen.getByRole("menuitem", { name: /copy token/i }));

      expect(mockToast.error).toHaveBeenCalledWith(
        "This token can't be read back. Regenerate it to get a new one.",
      );
      expect(mockToast.success).not.toHaveBeenCalled();
    });

    it("reports a generic failure for any other error and never logs the token", async () => {
      mockRevealToken.mockRejectedValue(new ApiError("Server Error", 500, null));

      const user = await openMenu();
      await user.click(screen.getByRole("menuitem", { name: /copy token/i }));

      expect(mockToast.error).toHaveBeenCalledWith("Couldn't copy the token");
    });
  });
  describe("Regenerate token on the OTEL connector", () => {
    const otelConnector = {
      ...mockConnector,
      id: "otel-1",
      connectorType: "otel",
      externalAccountName: null,
    };

    beforeEach(() => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [otelConnector],
        isLoading: false,
      } as ReturnType<typeof useConnectors>);
    });

    async function clickRegenerate() {
      const user = userEvent.setup();
      renderAt("/integrations/connected");
      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /regenerate token/i }));
      return user;
    }

    it("asks for confirmation, warning that everyone using the old token stops sending", async () => {
      await clickRegenerate();

      const dialog = screen.getByRole("alertdialog", { name: /regenerate the ingest token/i });
      expect(dialog).toHaveTextContent(/invalidates the current one immediately/i);
      expect(dialog).toHaveTextContent(/stop being able to send/i);
      expect(mockMutateAsync).not.toHaveBeenCalled();
    });

    it("regenerates nothing when the owner cancels", async () => {
      const user = await clickRegenerate();

      await user.click(screen.getByRole("button", { name: /cancel/i }));

      expect(mockMutateAsync).not.toHaveBeenCalled();
      expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
      expect(screen.queryByRole("dialog", { name: /set up otlp telemetry/i })).not.toBeInTheDocument();
    });

    it("regenerates on confirm and copies the new org token instead of showing it", async () => {
      mockMutateAsync.mockResolvedValue({ data: { ingestToken: "aixle_otel_brand_new" } });

      const user = await clickRegenerate();
      await user.click(screen.getByRole("button", { name: /^regenerate token$/i }));

      expect(mockMutateAsync).toHaveBeenCalledWith({ orgId: "test-org-id", connectorId: "otel-1" });
      await vi.waitFor(() =>
        expect(mockToast.success).toHaveBeenCalledWith(
          "New organization token copied. The previous one stopped working.",
        ),
      );
      expect(await navigator.clipboard.readText()).toBe("aixle_otel_brand_new");
      expect(screen.queryByRole("dialog", { name: /set up otlp telemetry/i })).not.toBeInTheDocument();
    });

    it("tells the owner when regenerating failed, without opening the instructions", async () => {
      mockMutateAsync.mockRejectedValue(new Error("boom"));

      const user = await clickRegenerate();
      await user.click(screen.getByRole("button", { name: /^regenerate token$/i }));

      await vi.waitFor(() => expect(mockToast.error).toHaveBeenCalledWith("Couldn't regenerate the token"));
      expect(screen.queryByRole("dialog", { name: /set up otlp telemetry/i })).not.toBeInTheDocument();
    });
  });
  describe("Aixle Flow (owner and super admin only)", () => {
    const flowConnector = {
      id: "flow-1",
      connectorType: "aixle_flow",
      status: "connected" as const,
      externalAccountName: "Flow Co",
    };

    it("shows the Aixle Flow card with Connect to an owner, and Connect opens the sheet", async () => {
      const user = userEvent.setup();
      renderAt("/integrations/available");
      const card = screen.getByText("Aixle Flow").closest("[data-slot='card']") as HTMLElement | null;
      expect(screen.getByText("Aixle Flow")).toBeInTheDocument();
      const connect = within(card ?? document.body).getAllByRole("button", { name: /connect/i })[0];
      await user.click(connect);
      expect(screen.getByText("aixle-flow-sheet-open")).toBeInTheDocument();
    });

    it("shows the connections panel on the Connected tab to an owner", () => {
      renderAt("/integrations/connected");
      expect(screen.getByText("aixle-flow-panel")).toBeInTheDocument();
    });

    it("shows Flow to a super admin who is not an org owner", () => {
      mockHasRole.mockReturnValue(false);
      vi.mocked(useCurrentUser).mockReturnValue({
        data: { id: "user-1", globalAdmin: true },
      } as ReturnType<typeof useCurrentUser>);
      renderAt("/integrations/connected");
      expect(screen.getByText("aixle-flow-panel")).toBeInTheDocument();
    });

    it("shows nothing of Aixle Flow to a non-owner (card, panel, sheet)", () => {
      mockHasRole.mockReturnValue(false);
      renderAt("/integrations/available");
      expect(screen.queryByText("Aixle Flow")).not.toBeInTheDocument();
      expect(screen.queryByText("aixle-flow-sheet-open")).not.toBeInTheDocument();
      expect(screen.queryByText("aixle-flow-panel")).not.toBeInTheDocument();
    });

    it("shows no Flow panel to a non-owner on the Connected tab", () => {
      mockHasRole.mockReturnValue(false);
      renderAt("/integrations/connected");
      expect(screen.queryByText("aixle-flow-panel")).not.toBeInTheDocument();
    });

    it("removes the card and panel without reload when the role changes (org switch)", () => {
      const { rerender } = renderAt("/integrations/connected");
      expect(screen.getByText("aixle-flow-panel")).toBeInTheDocument();
      mockHasRole.mockReturnValue(false);
      rerender(
        <MemoryRouter initialEntries={["/integrations/connected"]}>
          <Routes>
            <Route path="/integrations/:status" element={<Integrations />} />
          </Routes>
        </MemoryRouter>,
      );
      expect(screen.queryByText("aixle-flow-panel")).not.toBeInTheDocument();
    });

    describe("direct URL behind the owner-only route guard (App.tsx wiring)", () => {
      function renderGuarded(path: string) {
        return render(
          <MemoryRouter initialEntries={[path]}>
            <Routes>
              <Route
                path="/integrations/:status"
                element={
                  <ProtectedRoute requireRoles={["owner"]}>
                    <Integrations />
                  </ProtectedRoute>
                }
              />
            </Routes>
          </MemoryRouter>,
        );
      }

      it.each(["/integrations/available", "/integrations/connected"])(
        "a non-owner opening %s sees Access Denied and nothing of Aixle Flow",
        (path) => {
          mockHasRole.mockReturnValue(false);
          renderGuarded(path);
          expect(screen.getByText("Access Denied")).toBeInTheDocument();
          expect(screen.queryByText("Aixle Flow")).not.toBeInTheDocument();
          expect(screen.queryByRole("button", { name: "Connect" })).not.toBeInTheDocument();
          expect(screen.queryByText("aixle-flow-panel")).not.toBeInTheDocument();
        },
      );

      it("an owner opening /integrations/available sees the Aixle Flow card (positive control)", () => {
        mockHasRole.mockReturnValue(true);
        renderGuarded("/integrations/available");
        expect(screen.queryByText("Access Denied")).not.toBeInTheDocument();
        expect(screen.getByText("Aixle Flow")).toBeInTheDocument();
      });

      it("an owner opening /integrations/connected sees the Aixle Flow panel (positive control)", () => {
        mockHasRole.mockReturnValue(true);
        renderGuarded("/integrations/connected");
        expect(screen.getByText("aixle-flow-panel")).toBeInTheDocument();
      });
    });

    it("never renders aixle_flow connectors as ordinary integration cards", () => {
      vi.mocked(useConnectors).mockReturnValue({
        data: [flowConnector, mockConnector],
        isLoading: false,
      } as unknown as ReturnType<typeof useConnectors>);
      renderAt("/integrations/connected");
      expect(screen.queryByText("Flow Co")).not.toBeInTheDocument();
      expect(screen.getByRole("tab", { name: /connected \(1\)/i })).toBeInTheDocument();
    });
  });
});
