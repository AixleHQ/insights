import React from "react";
import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, act } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { IntegrationSetup } from "./IntegrationSetup";

// --- Mock dependencies ---

const mockCreateConnector = vi.fn();
const mockUpdateConnector = vi.fn();
const mockConnectCredentialless = vi.fn();

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Test Org", slug: "test-org" },
    hasRole: () => false,
    isLoading: false,
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useCreateConnector: () => ({ mutateAsync: mockCreateConnector }),
  useUpdateConnector: () => ({ mutateAsync: mockUpdateConnector }),
  useConnectCredentialless: () => ({ mutateAsync: mockConnectCredentialless }),
  useCurrentUser: () => ({ data: { id: "user-1" } }),
  useMyToolAccounts: () => ({ data: [], isLoading: false, isError: false }),
  useCreateToolAccount: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useRegenerateIngestToken: () => ({ mutateAsync: vi.fn(), isPending: false }),
}));

vi.mock("@/components/icons", () => ({
  ProviderLogo: () => <div data-testid="provider-logo" />,
}));

// --- Test setup ---

function renderSetup(provider = "github") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[`/integrations/setup/${provider}`]}>
        <Routes>
          <Route path="/integrations/setup/:provider" element={<IntegrationSetup />} />
          <Route path="/integrations" element={<div>Integrations page</div>} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>
  );
}

/** Advance component to the configure step by simulating the OAuth callback message. */
async function advanceToConfigureStep(connectorId = "conn-42") {
  // Overview → Authorize
  await userEvent.click(screen.getByRole("button", { name: /continue/i }));
  // Simulate OAuth callback message — component listens with window.addEventListener
  await act(async () => {
    mockCreateConnector.mockResolvedValueOnce({
      data: {
        id: connectorId,
        connectorType: "github",
        isActive: true,
        status: "connected",
        scope: "project",
        syncRepositories: true,
        syncPullRequests: true,
      },
    });
    window.dispatchEvent(
      new MessageEvent("message", {
        origin: window.location.origin,
        data: { type: "integration_oauth_callback", code: "oauth-code-abc" },
      })
    );
  });
}

// --- Tests ---

describe("IntegrationSetup — configure step (step 3)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockUpdateConnector.mockResolvedValue({ data: { id: "conn-42" } });
    mockConnectCredentialless.mockResolvedValue({ data: { id: "conn-otel" } });
  });

  it("renders Sync Options for github (source-control)", async () => {
    renderSetup("github");
    await advanceToConfigureStep();

    expect(screen.getByText("Sync Repositories")).toBeInTheDocument();
    expect(screen.getByText("Sync Pull Requests / MRs")).toBeInTheDocument();
    expect(screen.queryByText("Enable Webhooks")).not.toBeInTheDocument();
    expect(screen.queryByText("Link to Project")).not.toBeInTheDocument();
  });

  it("does NOT render Sync Options for non-source-control providers (jira)", async () => {
    renderSetup("jira");
    // Jira goes through OAuth too
    await act(async () => {
      mockCreateConnector.mockResolvedValueOnce({
        data: { id: "conn-jira", connectorType: "jira", isActive: true, status: "connected", scope: "org" },
      });
    });
    // Click through to configure
    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await act(async () => {
      window.dispatchEvent(
        new MessageEvent("message", {
          origin: window.location.origin,
          data: { type: "integration_oauth_callback", code: "code" },
        })
      );
    });

    expect(screen.queryByText("Sync Repositories")).not.toBeInTheDocument();
    expect(screen.queryByText("Link to Project")).not.toBeInTheDocument();
  });

  it("does NOT show Connection Name field", async () => {
    renderSetup("github");
    await advanceToConfigureStep();

    expect(screen.queryByLabelText(/connection name/i)).not.toBeInTheDocument();
  });

  it("clicking Connect calls updateConnector with mapped payload", async () => {
    renderSetup("github");
    await advanceToConfigureStep("conn-42");

    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(mockUpdateConnector).toHaveBeenCalledWith({
      orgId: "org-1",
      connectorId: "conn-42",
      data: {
        config: {
          sync_repositories: true,
          sync_pull_requests: true,
        },
      },
    });
  });

  it("advances to complete only when updateConnector succeeds", async () => {
    renderSetup("github");
    await advanceToConfigureStep();

    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(screen.getByText("Connection Successful!")).toBeInTheDocument();
  });

  it("stays on configure and shows error when updateConnector fails", async () => {
    mockUpdateConnector.mockRejectedValueOnce(new Error("Network error"));

    renderSetup("github");
    await advanceToConfigureStep();

    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(screen.getByText(/failed to complete setup/i)).toBeInTheDocument();
    expect(screen.queryByText("Connection Successful!")).not.toBeInTheDocument();
  });

  it("shows an error and stays on configure when source-control connector id is missing", async () => {
    renderSetup("github");
    await advanceToConfigureStep("");

    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(screen.getByText(/missing connector identifier/i)).toBeInTheDocument();
    expect(mockUpdateConnector).not.toHaveBeenCalled();
    expect(screen.queryByText("Connection Successful!")).not.toBeInTheDocument();
  });

  it("disables Connect button and shows hint when both sync options are off", async () => {
    renderSetup("github");
    await advanceToConfigureStep();

    // Turn off both toggles
    const [reposSwitch, prsSwitch] = screen.getAllByRole("switch");
    await userEvent.click(reposSwitch);
    await userEvent.click(prsSwitch);

    expect(screen.getByRole("button", { name: /connect/i })).toBeDisabled();
    expect(screen.getByText(/enable at least one sync option/i)).toBeInTheDocument();
  });

  it("does NOT call updateConnector for non-source-control providers", async () => {
    renderSetup("jira");

    await act(async () => {
      mockCreateConnector.mockResolvedValueOnce({
        data: { id: "conn-jira", connectorType: "jira", isActive: true, status: "connected", scope: "org" },
      });
    });

    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await act(async () => {
      window.dispatchEvent(
        new MessageEvent("message", {
          origin: window.location.origin,
          data: { type: "integration_oauth_callback", code: "code" },
        })
      );
    });

    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(mockUpdateConnector).not.toHaveBeenCalled();
    expect(screen.getByText("Connection Successful!")).toBeInTheDocument();
  });
});

describe("IntegrationSetup — credentialless provider (otel)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockConnectCredentialless.mockResolvedValue({ data: { id: "conn-otel" } });
  });

  it("skips OAuth and calls connectCredentialless (not createConnector/updateConnector) on Connect", async () => {
    renderSetup("otel");

    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /continue/i }));

    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(mockConnectCredentialless).toHaveBeenCalledWith({
      orgId: "org-1",
      connectorType: "otel",
    });
    expect(mockCreateConnector).not.toHaveBeenCalled();
    expect(mockUpdateConnector).not.toHaveBeenCalled();
    expect(screen.getByText("Connection Successful!")).toBeInTheDocument();
  });

  it("reveals the org ingest token once, on the completion screen (AIX-788)", async () => {
    mockConnectCredentialless.mockResolvedValueOnce({
      data: { id: "conn-otel", ingestToken: "aixle_otel_abc123" },
    });
    renderSetup("otel");

    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(screen.getByLabelText("Organization ingest token")).toHaveTextContent(
      "aixle_otel_abc123",
    );
    expect(screen.getByText(/can copy it again later with copy token/i)).toBeInTheDocument();
  });

  it("falls back to the generic completion copy when no token came back", async () => {
    renderSetup("otel");

    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(screen.queryByLabelText("Organization ingest token")).not.toBeInTheDocument();
    expect(screen.getByText(/Initial sync will begin shortly/i)).toBeInTheDocument();
  });

  it("stays on configure and shows an error when connectCredentialless fails", async () => {
    mockConnectCredentialless.mockRejectedValueOnce(new Error("Forbidden"));
    renderSetup("otel");

    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /continue/i }));
    await userEvent.click(screen.getByRole("button", { name: /connect/i }));

    expect(screen.getByText(/failed to complete setup/i)).toBeInTheDocument();
    expect(screen.queryByText("Connection Successful!")).not.toBeInTheDocument();
  });
});
