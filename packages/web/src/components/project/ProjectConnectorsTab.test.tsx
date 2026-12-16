import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { BrowserRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { ProjectConnectorsTab } from "./ProjectConnectorsTab";
import { ApiError } from "@/lib/api";
import type { ProjectConnector } from "@/lib/types";

const mockProjectConnectors = vi.fn();
const mockConnectWithApiKey = vi.fn();
const mockConnectWithSlack = vi.fn();
const mockDeleteConnector = vi.fn();
const mockOrgProviderSettings = vi.fn();
const mockCreateToolAccount = vi.fn();
const mockCurrentUser = vi.fn();
const mockCopyTextFromPromise = vi.fn();
const mockToastSuccess = vi.fn();
const mockToastError = vi.fn();

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "test-org-id", name: "Test Org", slug: "test-org" },
    isLoading: false,
  }),
}));

vi.mock("@/lib/clipboard", () => ({
  copyTextFromPromise: (fn: () => Promise<string>) => mockCopyTextFromPromise(fn),
}));

vi.mock("sonner", () => ({
  toast: { success: (m: string) => mockToastSuccess(m), error: (m: string) => mockToastError(m) },
}));

vi.mock("@/hooks/useApi", () => ({
  useProjectConnectors: () => mockProjectConnectors(),
  useProjectConnectWithApiKey: () => ({ mutateAsync: mockConnectWithApiKey }),
  useProjectConnectWithSlack: () => ({ mutateAsync: mockConnectWithSlack }),
  useProjectDeleteConnector: () => ({ mutateAsync: mockDeleteConnector }),
  useProjectTestConnector: () => ({ mutateAsync: vi.fn() }),
  useProjectUpdateConnector: () => ({ mutateAsync: vi.fn() }),
  useConnectWithApiKey: () => ({ mutateAsync: vi.fn() }),
  useOrgProviderSettings: () => mockOrgProviderSettings(),
  useCurrentUser: () => ({ data: mockCurrentUser() }),
  useProjects: () => ({ data: [] }),
  useMyToolAccounts: () => ({ data: [], isLoading: false, isError: false }),
  useCreateToolAccount: () => ({ mutateAsync: mockCreateToolAccount, isPending: false }),
  useRegenerateIngestToken: () => ({ mutateAsync: vi.fn(), isPending: false }),
}));

const PROJECT_ID = "test-project-id";
const ORG_ID = "test-org-id";

const connectedAnthropicConnector: ProjectConnector = {
  id: "connector-1",
  project_id: PROJECT_ID,
  connectorType: "anthropic",
  isActive: true,
  status: "connected",
  externalAccountName: null,
  lastSyncAt: null,
  lastError: null,
};

function renderComponent(props: { readOnly?: boolean; hideOtelSetup?: boolean } = {}) {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={queryClient}>
      <BrowserRouter>
        <ProjectConnectorsTab
          projectId={PROJECT_ID}
          orgId={ORG_ID}
          readOnly={props.readOnly}
          hideOtelSetup={props.hideOtelSetup}
        />
      </BrowserRouter>
    </QueryClientProvider>
  );
}

describe("ProjectConnectorsTab", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockConnectWithApiKey.mockResolvedValue({});
    mockConnectWithSlack.mockResolvedValue({});
    mockDeleteConnector.mockResolvedValue({});
    mockOrgProviderSettings.mockReturnValue({ enabledMap: {}, isLoading: false, isError: false });
    mockCurrentUser.mockReturnValue({ id: "test-user-id" });
    mockCreateToolAccount.mockResolvedValue({ data: { ingestToken: `aixle_${"b".repeat(64)}` } });
    mockCopyTextFromPromise.mockImplementation(async (fn: () => Promise<string>) => {
      await fn();
    });
  });

  describe("Loading state", () => {
    it("shows skeleton loaders while fetching", () => {
      mockProjectConnectors.mockReturnValue({ data: undefined, isLoading: true });
      renderComponent();
      expect(screen.getByText("Currently Connected")).toBeInTheDocument();
    });
  });

  describe("Currently Connected section", () => {
    it("hides the connected section when no connectors are connected", () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      renderComponent();
      expect(screen.queryByText("Currently Connected")).not.toBeInTheDocument();
    });

    it("shows Currently Connected label and provider name when connected", () => {
      mockProjectConnectors.mockReturnValue({ data: [connectedAnthropicConnector], isLoading: false });
      renderComponent();
      expect(screen.getByText("Currently Connected")).toBeInTheDocument();
      expect(screen.getByText("Anthropic API")).toBeInTheDocument();
    });

    it("shows features as dot-separated text on connected card", () => {
      mockProjectConnectors.mockReturnValue({ data: [connectedAnthropicConnector], isLoading: false });
      renderComponent();
      expect(screen.getByText(/Usage monitoring/)).toBeInTheDocument();
    });
  });

  describe("Failed to connect section (#165)", () => {
    const failedAnthropic: ProjectConnector = {
      ...connectedAnthropicConnector,
      id: "failed-1",
      isActive: false,
      status: "error",
      lastError: "Invalid API key",
    };
    const failedSlack: ProjectConnector = {
      ...connectedAnthropicConnector,
      id: "failed-slack",
      connectorType: "slack",
      isActive: false,
      status: "error",
      lastError: "Slack webhook error (HTTP 404)",
    };

    it("lists an error connector under Failed to connect with its message, not Currently Connected", () => {
      mockProjectConnectors.mockReturnValue({ data: [failedAnthropic], isLoading: false });
      renderComponent();
      expect(screen.queryByText("Currently Connected")).not.toBeInTheDocument();
      expect(screen.getByText("Failed to connect")).toBeInTheDocument();
      expect(screen.getByText("Not connected")).toBeInTheDocument();
      expect(screen.getByText("Invalid API key")).toBeInTheDocument();
    });

    it("falls back to a generic message when lastError is blank", () => {
      mockProjectConnectors.mockReturnValue({ data: [{ ...failedAnthropic, lastError: null }], isLoading: false });
      renderComponent();
      expect(screen.getByText("Connection failed")).toBeInTheDocument();
    });

    it("renders healthy and failed connectors in separate blocks", () => {
      mockProjectConnectors.mockReturnValue({
        data: [connectedAnthropicConnector, { ...failedAnthropic, connectorType: "openai" }],
        isLoading: false,
      });
      renderComponent();
      expect(screen.getByText("Currently Connected")).toBeInTheDocument();
      expect(screen.getAllByTestId("failed-connector-card")).toHaveLength(1);
    });

    it("does not show the all-connected empty state when only failed rows exist", () => {
      mockProjectConnectors.mockReturnValue({ data: [failedAnthropic], isLoading: false });
      renderComponent();
      expect(screen.queryByText("All providers are connected")).not.toBeInTheDocument();
    });

    it("hides Retry and actions but keeps the message for read-only users", () => {
      mockProjectConnectors.mockReturnValue({ data: [failedAnthropic], isLoading: false });
      renderComponent({ readOnly: true });
      expect(screen.getByText("Invalid API key")).toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /retry/i })).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /actions/i })).not.toBeInTheDocument();
    });

    it("opens the API key sheet on Retry", async () => {
      mockProjectConnectors.mockReturnValue({ data: [failedAnthropic], isLoading: false });
      const user = userEvent.setup();
      renderComponent();
      await user.click(screen.getByRole("button", { name: /retry/i }));
      expect(await screen.findByRole("dialog")).toBeInTheDocument();
    });

    it("removes a failed connector after confirming", async () => {
      mockProjectConnectors.mockReturnValue({ data: [failedAnthropic], isLoading: false });
      const user = userEvent.setup();
      renderComponent();
      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /disconnect/i }));
      expect(screen.getByText("Remove failed connection?")).toBeInTheDocument();
      await user.click(screen.getByRole("button", { name: /^remove$/i }));
      await waitFor(() => {
        expect(mockDeleteConnector).toHaveBeenCalledWith({ projectId: PROJECT_ID, connectorId: "failed-1" });
      });
    });

    it("offers Remove only (no Retry) for a failed Slack connector", async () => {
      mockProjectConnectors.mockReturnValue({ data: [failedSlack], isLoading: false });
      const user = userEvent.setup();
      renderComponent();
      expect(screen.queryByRole("button", { name: /retry/i })).not.toBeInTheDocument();
      expect(screen.getByText(/Add the webhook again with Connect/)).toBeInTheDocument();
      await user.click(screen.getByRole("button", { name: /actions/i }));
      expect(screen.getByRole("menuitem", { name: /remove/i })).toBeInTheDocument();
    });
  });

  describe("Available providers section", () => {
    it("shows all provider names when none are connected", () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      renderComponent();
      expect(screen.getByText("Anthropic API")).toBeInTheDocument();
      expect(screen.getByText("OpenAI")).toBeInTheDocument();
      expect(screen.getByText("OpenRouter")).toBeInTheDocument();
      expect(screen.getByText("Gemini")).toBeInTheDocument();
      expect(screen.getByText("Slack")).toBeInTheDocument();
    });

    it("hides a provider that is disabled in the org catalog", () => {
      mockOrgProviderSettings.mockReturnValue({
        enabledMap: { anthropic: false },
        isLoading: false,
        isError: false,
      });
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      renderComponent();
      expect(screen.queryByText("Anthropic API")).not.toBeInTheDocument();
      expect(screen.getByText("OpenAI")).toBeInTheDocument();
    });

    it("shows all providers when catalog settings are loading (fail-open)", () => {
      mockOrgProviderSettings.mockReturnValue({ enabledMap: {}, isLoading: true, isError: false });
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      renderComponent();
      expect(screen.getByText("Anthropic API")).toBeInTheDocument();
    });

    it("hides available section when all single-instance providers are connected and Slack is disabled", () => {
      mockOrgProviderSettings.mockReturnValue({
        enabledMap: { slack: false },
        isLoading: false,
        isError: false,
      });
      const allConnected: ProjectConnector[] = [
        { ...connectedAnthropicConnector, id: "1", connectorType: "anthropic" },
        { ...connectedAnthropicConnector, id: "2", connectorType: "openai" },
        { ...connectedAnthropicConnector, id: "3", connectorType: "openrouter" },
        { ...connectedAnthropicConnector, id: "4", connectorType: "gemini" },
        { ...connectedAnthropicConnector, id: "5", connectorType: "slack" },
      ];
      mockProjectConnectors.mockReturnValue({ data: allConnected, isLoading: false });
      renderComponent();
      // All providers connected — no Connect buttons visible
      expect(screen.queryByRole("button", { name: /^connect$/i })).not.toBeInTheDocument();
    });

    it("keeps Slack available when one Slack connector is already connected", () => {
      const slackConnector: ProjectConnector = {
        id: "conn-slack-1",
        connectorType: "slack",
        isActive: true,
        status: "connected",
        scope: "project",
        label: "#general",
        externalAccountName: "#general",
      };
      mockProjectConnectors.mockReturnValue({ data: [slackConnector], isLoading: false });
      renderComponent();
      // Slack appears in available section (multi-instance)
      expect(screen.getByTestId("provider-card-slack")).toBeInTheDocument();
    });

    it("shows category filter pills", () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      renderComponent();
      expect(screen.getByRole("button", { name: "All" })).toBeInTheDocument();
    });

    it("excludes already-connected single-instance provider from available", () => {
      mockProjectConnectors.mockReturnValue({ data: [connectedAnthropicConnector], isLoading: false });
      renderComponent();
      // Anthropic is connected, so provider-card-anthropic should not be in available
      expect(screen.queryByTestId("provider-card-anthropic")).not.toBeInTheDocument();
    });
  });

  describe("Connect flow", () => {
    it("opens the API key sheet when clicking Connect on an available provider", async () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      const connectButtons = screen.getAllByRole("button", { name: /^connect$/i });
      await user.click(connectButtons[0]);

      expect(screen.getByLabelText("API Key")).toBeInTheDocument();
    });

    it("calls useProjectConnectWithApiKey with projectId and connectorType on submit", async () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      const connectButtons = screen.getAllByRole("button", { name: /^connect$/i });
      await user.click(connectButtons[0]);

      await user.type(screen.getByLabelText("API Key"), "sk-ant-test-key");
      await user.click(screen.getByRole("button", { name: /^connect$/i }));

      await waitFor(() => {
        expect(mockConnectWithApiKey).toHaveBeenCalledWith(
          expect.objectContaining({ projectId: PROJECT_ID, apiKey: "sk-ant-test-key" })
        );
      });
    });

    it("opens SlackConnectSheet when connecting Slack", async () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      const slackCard = screen.getByTestId("provider-card-slack");
      await user.click(within(slackCard).getByRole("button", { name: /^connect$/i }));

      expect(screen.getByLabelText(/webhook url/i)).toBeInTheDocument();
      expect(screen.getByLabelText(/channel label/i)).toBeInTheDocument();
    });

    it("calls useProjectConnectWithSlack with projectId, webhookUrl, channelLabel on submit", async () => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      const slackCard = screen.getByTestId("provider-card-slack");
      await user.click(within(slackCard).getByRole("button", { name: /^connect$/i }));

      await user.type(screen.getByLabelText(/webhook url/i), "https://hooks.slack.com/services/T00/B00/xxx");
      await user.type(screen.getByLabelText(/channel label/i), "#alerts");
      await user.click(screen.getByRole("button", { name: /^connect$/i }));

      await waitFor(() => {
        expect(mockConnectWithSlack).toHaveBeenCalledWith({
          projectId: PROJECT_ID,
          webhookUrl: "https://hooks.slack.com/services/T00/B00/xxx",
          channelLabel: "#alerts",
        });
      });
    });

    it("shows inline error when Slack webhook URL is invalid", async () => {
      mockConnectWithSlack.mockRejectedValue(
        new ApiError("Validation error", 422, {
          errors: { access_token: ["Invalid Slack webhook URL format"] },
        })
      );
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      const slackCard = screen.getByTestId("provider-card-slack");
      await user.click(within(slackCard).getByRole("button", { name: /^connect$/i }));

      await user.type(screen.getByLabelText(/webhook url/i), "not-a-valid-url");
      await user.click(screen.getByRole("button", { name: /^connect$/i }));

      await waitFor(() => {
        expect(screen.getByText("Invalid Slack webhook URL format")).toBeInTheDocument();
      });
    });

    it("shows inline error when API key is invalid", async () => {
      mockConnectWithApiKey.mockRejectedValue(
        new ApiError("Validation error", 422, {
          errors: { access_token: ["Invalid API key"] },
        })
      );
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      const connectButtons = screen.getAllByRole("button", { name: /^connect$/i });
      await user.click(connectButtons[0]);

      await user.type(screen.getByLabelText("API Key"), "bad-key");
      await user.click(screen.getByRole("button", { name: /^connect$/i }));

      await waitFor(() => {
        expect(screen.getByText("Invalid API key")).toBeInTheDocument();
      });
    });
  });

  describe("Disconnect flow", () => {
    it("calls deleteConnector with projectId and connectorId on confirm", async () => {
      mockProjectConnectors.mockReturnValue({ data: [connectedAnthropicConnector], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /disconnect/i }));
      await user.click(screen.getByRole("button", { name: /^disconnect$/i }));

      await waitFor(() => {
        expect(mockDeleteConnector).toHaveBeenCalledWith({
          projectId: PROJECT_ID,
          connectorId: connectedAnthropicConnector.id,
        });
      });
    });

    it("does not call deleteConnector when confirm is cancelled", async () => {
      mockProjectConnectors.mockReturnValue({ data: [connectedAnthropicConnector], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /disconnect/i }));
      await user.click(screen.getByRole("button", { name: /cancel/i }));

      expect(mockDeleteConnector).not.toHaveBeenCalled();
    });

    it("shows inline error alert when disconnect mutation fails", async () => {
      mockDeleteConnector.mockRejectedValue(new Error("Network error"));
      mockProjectConnectors.mockReturnValue({ data: [connectedAnthropicConnector], isLoading: false });
      const user = userEvent.setup();
      renderComponent();

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /disconnect/i }));
      await user.click(screen.getByRole("button", { name: /^disconnect$/i }));

      await waitFor(() => {
        expect(screen.getByText("Failed to disconnect. Please try again.")).toBeInTheDocument();
      });
    });
  });

  describe("OpenTelemetry setup instructions (AIX-854)", () => {
    beforeEach(() => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
    });

    it("exposes a Setup instructions entry point for owners", () => {
      renderComponent();
      expect(screen.getByRole("button", { name: /setup instructions/i })).toBeInTheDocument();
    });

    it("exposes the same entry point to members in read-only mode", () => {
      renderComponent({ readOnly: true });
      expect(screen.getByRole("button", { name: /setup instructions/i })).toBeInTheDocument();
    });

    it("opens the OTLP dialog pre-filled with the current project id", async () => {
      const user = userEvent.setup();
      renderComponent({ readOnly: true });

      await user.click(screen.getByRole("button", { name: /setup instructions/i }));

      expect(screen.getByText("Set up OTLP telemetry")).toBeInTheDocument();
      expect(screen.getByLabelText(".claude/aixle-project-id contents")).toHaveTextContent(PROJECT_ID);
    });

    it("hides the Setup instructions entry point for viewers (org + project)", () => {
      renderComponent({ hideOtelSetup: true });
      expect(screen.queryByText("OpenTelemetry (OTLP)")).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /setup instructions/i })).not.toBeInTheDocument();
    });

    it("shows the OTLP tile and Setup instructions to a member regardless of the org connector (FLOW-222)", () => {
      renderComponent();
      expect(screen.getByText("OpenTelemetry (OTLP)")).toBeInTheDocument();
      expect(screen.getByRole("button", { name: /setup instructions/i })).toBeInTheDocument();
    });

    it("hides the OTLP tile for viewers (FLOW-222)", () => {
      renderComponent({ hideOtelSetup: true });
      expect(screen.queryByText("OpenTelemetry (OTLP)")).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /setup instructions/i })).not.toBeInTheDocument();
    });
  });

  describe("OTLP personal token (FLOW-222)", () => {
    beforeEach(() => {
      mockProjectConnectors.mockReturnValue({ data: [], isLoading: false });
    });

    it("lets a contributor create their own token in the project dialog, shown once", async () => {
      const user = userEvent.setup();
      renderComponent();

      await user.click(screen.getByRole("button", { name: /setup instructions/i }));
      await user.click(screen.getByRole("button", { name: "Create my token" }));

      expect(mockCreateToolAccount).toHaveBeenCalledWith({ orgId: ORG_ID, toolName: "otel" });
      expect(await screen.findByLabelText("Personal OTEL token")).toHaveTextContent(`aixle_${"b".repeat(64)}`);
      // No org-token reveal path and no user id anywhere.
      expect(screen.queryByRole("button", { name: "Copy token" })).toBeNull();
      expect(screen.queryByLabelText("User ID")).toBeNull();
    });
  });
});
