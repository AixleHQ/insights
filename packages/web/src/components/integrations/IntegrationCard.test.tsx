import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { IntegrationCard, type IntegrationData, type ProviderInfo } from "./IntegrationCard";
import type { ConnectorHealthStats } from "@/lib/types";

const baseIntegration: IntegrationData = {
  id: "conn-1",
  provider: "anthropic",
  name: "Anthropic API",
  status: "connected",
};

const anthropicProvider: ProviderInfo = {
  id: "anthropic",
  name: "Anthropic API",
  description: "Direct Anthropic API integration",
  category: "ai",
  scope: "org",
  features: ["API key management", "Usage monitoring", "Cost tracking"],
  available: true,
};

vi.mock("@/hooks/useApi", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/hooks/useApi")>()),
  useMyToolAccounts: () => ({ data: [], isLoading: false, isError: false }),
  useCreateToolAccount: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useRegenerateIngestToken: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useProjects: () => ({ data: [] }),
}));

function withQueryClient({ children }: { children: React.ReactNode }) {
  return (
    <QueryClientProvider client={new QueryClient()}>
      <MemoryRouter>{children}</MemoryRouter>
    </QueryClientProvider>
  );
}

describe("IntegrationCard — connected integration", () => {
  describe("last_sync_at display", () => {
    it("shows last sync time when last_sync_at is present", () => {
      const integration: IntegrationData = {
        ...baseIntegration,
        last_sync_at: new Date(Date.now() - 5 * 60 * 1000).toISOString(), // 5 minutes ago
      };
      render(<IntegrationCard integration={integration} />);
      expect(screen.getByText(/last synced/i)).toBeInTheDocument();
    });

    it("does not show last sync row when last_sync_at is absent", () => {
      render(<IntegrationCard integration={baseIntegration} />);
      expect(screen.queryByText(/last synced/i)).not.toBeInTheDocument();
    });

    it("shows synced event metadata when present", () => {
      render(
        <IntegrationCard
          integration={{
            ...baseIntegration,
            metadata: { resources_count: 3, event_count: 27 },
            last_event_at: new Date(Date.now() - 60 * 60 * 1000).toISOString(),
          }}
        />
      );

      expect(screen.getByText(/27 synced events/i)).toBeInTheDocument();
      expect(screen.getByText(/3 resources/i)).toBeInTheDocument();
    });
  });

  describe("email_invoice connector card", () => {
    const emailInvoice: IntegrationData = {
      ...baseIntegration,
      provider: "email_invoice",
      name: "Email Invoices",
    };

    it("shows invoice counts instead of resources/synced events", () => {
      render(
        <IntegrationCard
          integration={{
            ...emailInvoice,
            invoiceCount: 12,
            invoiceCountThisMonth: 3,
            metadata: { resources_count: 0, event_count: 0 },
          }}
        />
      );

      expect(screen.getByText(/12 invoices received/i)).toBeInTheDocument();
      expect(screen.getByText(/\+3 this month/i)).toBeInTheDocument();
      expect(screen.queryByText(/resources/i)).not.toBeInTheDocument();
      expect(screen.queryByText(/synced events/i)).not.toBeInTheDocument();
    });

    it("uses singular label for a single invoice and omits the month suffix at zero", () => {
      render(
        <IntegrationCard
          integration={{ ...emailInvoice, invoiceCount: 1, invoiceCountThisMonth: 0 }}
        />
      );

      expect(screen.getByText("1 invoice received")).toBeInTheDocument();
      expect(screen.queryByText(/this month/i)).not.toBeInTheDocument();
    });

    it("shows 'Last received' from lastInvoiceReceivedAt instead of 'Last synced'", () => {
      render(
        <IntegrationCard
          integration={{
            ...emailInvoice,
            invoiceCount: 2,
            last_sync_at: new Date(Date.now() - 5 * 60 * 1000).toISOString(),
            lastInvoiceReceivedAt: new Date(Date.now() - 60 * 1000).toISOString(),
          }}
        />
      );

      expect(screen.getByText(/last received/i)).toBeInTheDocument();
      expect(screen.queryByText(/last synced/i)).not.toBeInTheDocument();
    });
  });

  describe("otel (push-based) connector", () => {
    const otelIntegration: IntegrationData = { ...baseIntegration, provider: "otel", name: "OpenTelemetry" };
    const stale = { status: "testing", stale: true, stuck: true } as unknown as ConnectorHealthStats;

    it("never shows Syncing…, even when the status is testing", () => {
      render(<IntegrationCard integration={{ ...otelIntegration, status: "testing" }} />);
      expect(screen.queryByText(/syncing/i)).not.toBeInTheDocument();
    });

    it("shows last event received instead of last synced", () => {
      render(
        <IntegrationCard
          integration={{ ...otelIntegration, last_event_at: new Date(Date.now() - 5 * 60 * 1000).toISOString() }}
        />
      );
      expect(screen.getByText(/last event received/i)).toBeInTheDocument();
      expect(screen.queryByText(/last synced/i)).not.toBeInTheDocument();
    });

    it("shows a waiting message when no event has arrived", () => {
      render(<IntegrationCard integration={otelIntegration} />);
      expect(screen.getByText(/waiting for first event/i)).toBeInTheDocument();
    });

    it("hides stale and stuck sync callouts", () => {
      render(<IntegrationCard integration={otelIntegration} healthStats={stale} />);
      expect(screen.queryByText(/sync stuck|sync is stale|never synced/i)).not.toBeInTheDocument();
    });

    it("labels the event count without 'synced'", () => {
      render(
        <IntegrationCard integration={{ ...otelIntegration, metadata: { resources_count: 0, event_count: 12 } }} />
      );
      expect(screen.getByText(/12 events/i)).toBeInTheDocument();
      expect(screen.queryByText(/synced events/i)).not.toBeInTheDocument();
    });
  });

  describe("status badge", () => {
    it("shows Connected badge for connected status", () => {
      render(<IntegrationCard integration={{ ...baseIntegration, status: "connected" }} />);
      expect(screen.getByText("Connected")).toBeInTheDocument();
    });

    it("shows Error badge for error status", () => {
      render(<IntegrationCard integration={{ ...baseIntegration, status: "error" }} />);
      expect(screen.getByText("Error")).toBeInTheDocument();
    });

    it("shows Disconnected badge for disconnected status", () => {
      render(<IntegrationCard integration={{ ...baseIntegration, status: "disconnected" }} />);
      expect(screen.getByText("Disconnected")).toBeInTheDocument();
    });

    it("shows Testing… badge when isTesting is true", () => {
      render(<IntegrationCard integration={baseIntegration} isTesting />);
      expect(screen.getByText("Testing…")).toBeInTheDocument();
    });

    it("shows Syncing… badge for testing status outside explicit test flow", () => {
      render(<IntegrationCard integration={{ ...baseIntegration, status: "testing" }} />);
      expect(screen.getByText("Syncing…")).toBeInTheDocument();
      expect(screen.queryByText("Testing…")).not.toBeInTheDocument();
    });

    it("does not show Connected badge while testing", () => {
      render(<IntegrationCard integration={baseIntegration} isTesting />);
      expect(screen.queryByText("Connected")).not.toBeInTheDocument();
    });
  });

  describe("seat count display", () => {
    it("shows seat count for a Cursor connector without an active-users suffix", () => {
      render(
        <IntegrationCard
          integration={{ ...baseIntegration, provider: "cursor", seatCount: 12 }}
        />
      );
      expect(screen.getByText("12 seats")).toBeInTheDocument();
      expect(screen.queryByText(/active/)).not.toBeInTheDocument();
    });

    it("shows seat count with active-users suffix for a Copilot connector", () => {
      render(
        <IntegrationCard
          integration={{
            ...baseIntegration,
            provider: "github_copilot",
            copilotConnector: true,
            seatCount: 20,
            activeUsersCount: 8,
          }}
        />
      );
      expect(screen.getByText("20 seats · 8 active")).toBeInTheDocument();
    });

    it("does not show seat count row when seatCount is absent", () => {
      render(<IntegrationCard integration={baseIntegration} />);
      expect(screen.queryByText(/seats/)).not.toBeInTheDocument();
    });
  });

  describe("error panel", () => {
    it("shows collapsed error panel when sync_error is present", () => {
      const integration: IntegrationData = {
        ...baseIntegration,
        status: "error",
        sync_error: "API key expired",
      };
      render(<IntegrationCard integration={integration} />);
      expect(screen.getByText(/last error/i)).toBeInTheDocument();
    });

    it("does not show error panel when sync_error is absent", () => {
      render(<IntegrationCard integration={baseIntegration} />);
      expect(screen.queryByText(/last error/i)).not.toBeInTheDocument();
    });

    it("expands to show error message when header is clicked", async () => {
      const user = userEvent.setup();
      const integration: IntegrationData = {
        ...baseIntegration,
        status: "error",
        sync_error: "API key expired — please rotate",
      };
      render(<IntegrationCard integration={integration} />);

      await user.click(screen.getByRole("button", { name: /last error/i }));

      expect(screen.getByText("API key expired — please rotate")).toBeInTheDocument();
    });

    it("collapses error message when clicked again", async () => {
      const user = userEvent.setup();
      const integration: IntegrationData = {
        ...baseIntegration,
        status: "error",
        sync_error: "Connection refused",
      };
      render(<IntegrationCard integration={integration} />);

      const toggle = screen.getByRole("button", { name: /last error/i });
      await user.click(toggle); // expand
      expect(screen.getByText("Connection refused")).toBeInTheDocument();

      await user.click(toggle); // collapse
      expect(screen.queryByText("Connection refused")).not.toBeInTheDocument();
    });
  });

  describe("stale / stuck callouts", () => {
    const health = (over: Partial<ConnectorHealthStats>): ConnectorHealthStats => ({
      id: "conn-1",
      connector_type: "anthropic",
      status: "connected",
      last_sync_at: null,
      last_error: null,
      stale: false,
      stuck: false,
      success_rate_7d: null,
      avg_sync_duration_ms_7d: null,
      ...over,
    });

    it("shows a stuck callout when healthStats.stuck is true", () => {
      render(
        <IntegrationCard
          integration={{ ...baseIntegration, status: "testing" }}
          healthStats={health({ status: "testing", stuck: true })}
        />
      );
      expect(screen.getByText(/sync stuck/i)).toBeInTheDocument();
    });

    it("shows a stale callout with last-synced age when last_sync_at is present", () => {
      const lastSync = new Date(Date.now() - 10 * 60 * 60 * 1000).toISOString();
      render(
        <IntegrationCard
          integration={{ ...baseIntegration, last_sync_at: lastSync }}
          healthStats={health({ stale: true, last_sync_at: lastSync })}
        />
      );
      expect(screen.getByText(/sync is stale/i)).toBeInTheDocument();
    });

    it("shows 'Never synced' when stale and last_sync_at is null", () => {
      render(
        <IntegrationCard
          integration={baseIntegration}
          healthStats={health({ stale: true, last_sync_at: null })}
        />
      );
      expect(screen.getByText(/never synced/i)).toBeInTheDocument();
    });

    it("shows no callout when neither stale nor stuck", () => {
      render(
        <IntegrationCard
          integration={baseIntegration}
          healthStats={health({})}
        />
      );
      expect(screen.queryByText(/sync stuck/i)).not.toBeInTheDocument();
      expect(screen.queryByText(/sync is stale/i)).not.toBeInTheDocument();
    });

    it("flags a wedged sync when status is testing and last_sync_at is hours old without a backend flag", () => {
      const lastSync = new Date(Date.now() - 4 * 60 * 60 * 1000).toISOString(); // 4h ago
      render(
        <IntegrationCard
          integration={{ ...baseIntegration, status: "testing", last_sync_at: lastSync }}
          healthStats={health({ status: "testing", last_sync_at: lastSync })}
        />
      );
      expect(screen.getByText(/sync looks stuck/i)).toBeInTheDocument();
    });

    it("does not flag a wedged sync for a recently started sync", () => {
      const lastSync = new Date(Date.now() - 2 * 60 * 1000).toISOString(); // 2 min ago
      render(
        <IntegrationCard
          integration={{ ...baseIntegration, status: "testing", last_sync_at: lastSync }}
          healthStats={health({ status: "testing", last_sync_at: lastSync })}
        />
      );
      expect(screen.queryByText(/sync looks stuck/i)).not.toBeInTheDocument();
    });

    it("defers to the backend stuck flag instead of showing the wedged hint", () => {
      const lastSync = new Date(Date.now() - 4 * 60 * 60 * 1000).toISOString();
      render(
        <IntegrationCard
          integration={{ ...baseIntegration, status: "testing", last_sync_at: lastSync }}
          healthStats={health({ status: "testing", stuck: true, last_sync_at: lastSync })}
        />
      );
      expect(screen.getByText(/sync stuck/i)).toBeInTheDocument();
      expect(screen.queryByText(/sync looks stuck/i)).not.toBeInTheDocument();
    });
  });

  describe("test connection menu item", () => {
    it("shows Test connection when onTest is provided", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={baseIntegration} onTest={vi.fn()} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));

      expect(screen.getByRole("menuitem", { name: /test connection/i })).toBeInTheDocument();
    });

    it("does not show Test connection when onTest is not provided", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={baseIntegration} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));

      expect(screen.queryByRole("menuitem", { name: /test connection/i })).not.toBeInTheDocument();
    });

    it("calls onTest with integration id when clicked", async () => {
      const user = userEvent.setup();
      const onTest = vi.fn();
      render(<IntegrationCard integration={baseIntegration} onTest={onTest} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /test connection/i }));

      expect(onTest).toHaveBeenCalledWith("conn-1");
    });

    it("disables Test connection when isTesting is true", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={baseIntegration} onTest={vi.fn()} isTesting />);

      await user.click(screen.getByRole("button", { name: /actions/i }));

      expect(screen.getByRole("menuitem", { name: /test connection/i })).toHaveAttribute(
        "aria-disabled",
        "true"
      );
    });
  });

  describe("disconnect menu item", () => {
    it("calls onDisconnect with integration id", async () => {
      const user = userEvent.setup();
      const onDisconnect = vi.fn();
      render(<IntegrationCard integration={baseIntegration} onDisconnect={onDisconnect} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /disconnect/i }));

      expect(onDisconnect).toHaveBeenCalledWith("conn-1");
    });
  });

  describe("otel rejected ingest (AIX-840)", () => {
    const otelIntegration: IntegrationData = { ...baseIntegration, provider: "otel", name: "OpenTelemetry" };
    const minutesAgo = (m: number) => new Date(Date.now() - m * 60 * 1000).toISOString();

    it("warns when a client keeps sending a rotated token", () => {
      render(
        <IntegrationCard
          integration={{
            ...otelIntegration,
            rejection: { lastRejectedAt: minutesAgo(2), count: 1200, reason: "rotated_token" },
          }}
        />
      );

      expect(screen.getByRole("alert")).toHaveTextContent(/rotated token/i);
      expect(screen.getByRole("alert")).toHaveTextContent(/1,200 rejected requests/);
      expect(screen.getByRole("alert")).toHaveTextContent(/copy the current token/i);
    });

    it("hides the warning once an event was accepted after the last rejection", () => {
      render(
        <IntegrationCard
          integration={{
            ...otelIntegration,
            last_sync_at: minutesAgo(1),
            rejection: { lastRejectedAt: minutesAgo(10), count: 3, reason: "rotated_token" },
          }}
        />
      );

      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    });

    it("shows nothing when there is no rejection", () => {
      render(<IntegrationCard integration={otelIntegration} />);
      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    });
  });

  describe("otel setup instructions menu item", () => {
    const otelIntegration: IntegrationData = { ...baseIntegration, provider: "otel", name: "OpenTelemetry (OTLP)" };

    it("shows Setup instructions for the otel connector", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={otelIntegration} />, { wrapper: MemoryRouter });

      await user.click(screen.getByRole("button", { name: /actions/i }));

      expect(screen.getByRole("menuitem", { name: /setup instructions/i })).toBeInTheDocument();
    });

    it("does not show Setup instructions for a non-otel connector", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={baseIntegration} />, { wrapper: MemoryRouter });

      await user.click(screen.getByRole("button", { name: /actions/i }));

      expect(screen.queryByRole("menuitem", { name: /setup instructions/i })).not.toBeInTheDocument();
    });

    it("opens the instructions dialog with Claude Code and Cursor tabs on click", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={otelIntegration} />, { wrapper: withQueryClient });

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /setup instructions/i }));

      expect(screen.getByRole("dialog", { name: /set up otlp telemetry/i })).toBeInTheDocument();
      expect(screen.getByRole("tab", { name: /claude code/i })).toBeInTheDocument();
      expect(screen.getByRole("tab", { name: /cursor/i })).toBeInTheDocument();
    });

    it("does not derive an organization-token usage line from the rejection counter", () => {
      const rejection = { lastRejectedAt: new Date().toISOString(), count: 5, reason: "rotated_token" as const };
      render(<IntegrationCard integration={{ ...otelIntegration, rejection }} onCopyToken={vi.fn()} />, {
        wrapper: withQueryClient,
      });

      expect(screen.queryByText(/still uses? the organization token/i)).not.toBeInTheDocument();
    });
  });

  describe("copy token menu item", () => {
    const otelIntegration: IntegrationData = { ...baseIntegration, provider: "otel", name: "OpenTelemetry (OTLP)" };

    it("shows Copy token only when a handler is provided, and calls it with the connector id", async () => {
      const user = userEvent.setup();
      const onCopyToken = vi.fn();
      const { unmount } = render(<IntegrationCard integration={otelIntegration} />, { wrapper: MemoryRouter });

      await user.click(screen.getByRole("button", { name: /actions/i }));
      expect(screen.queryByRole("menuitem", { name: /copy token/i })).not.toBeInTheDocument();
      unmount();

      render(<IntegrationCard integration={otelIntegration} onCopyToken={onCopyToken} />, { wrapper: MemoryRouter });
      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /copy token/i }));

      expect(onCopyToken).toHaveBeenCalledWith("conn-1");
    });
  });

  describe("rename menu item", () => {
    it("shows Rename when onRename is provided", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={baseIntegration} onRename={vi.fn()} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      expect(screen.getByRole("menuitem", { name: /rename/i })).toBeInTheDocument();
    });

    it("does not show Rename when onRename is not provided", async () => {
      const user = userEvent.setup();
      render(<IntegrationCard integration={baseIntegration} onDisconnect={vi.fn()} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      expect(screen.queryByRole("menuitem", { name: /rename/i })).not.toBeInTheDocument();
    });

    it("opens dialog pre-filled with current label on Rename click", async () => {
      const user = userEvent.setup();
      const integration: IntegrationData = { ...baseIntegration, label: "My label" };
      render(<IntegrationCard integration={integration} onRename={vi.fn()} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /rename/i }));

      expect(screen.getByRole("dialog", { name: /rename/i })).toBeInTheDocument();
      expect(screen.getByLabelText(/label/i)).toHaveValue("My label");
    });

    it("calls onRename with connector id and new label on Save", async () => {
      const user = userEvent.setup();
      const onRename = vi.fn();
      render(<IntegrationCard integration={baseIntegration} onRename={onRename} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /rename/i }));

      await user.clear(screen.getByLabelText(/label/i));
      await user.type(screen.getByLabelText(/label/i), "New name");
      await user.click(screen.getByRole("button", { name: /save/i }));

      expect(onRename).toHaveBeenCalledWith("conn-1", "New name");
    });

    it("keeps dialog open and shows error when rename fails", async () => {
      const user = userEvent.setup();
      const onRename = vi.fn().mockRejectedValueOnce(new Error("Rename failed"));
      render(<IntegrationCard integration={baseIntegration} onRename={onRename} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /rename/i }));
      await user.click(screen.getByRole("button", { name: /save/i }));

      expect(await screen.findByText("Rename failed")).toBeInTheDocument();
      expect(screen.getByRole("dialog", { name: /rename/i })).toBeInTheDocument();
    });

    it("closes dialog on Cancel without calling onRename", async () => {
      const user = userEvent.setup();
      const onRename = vi.fn();
      render(<IntegrationCard integration={baseIntegration} onRename={onRename} />);

      await user.click(screen.getByRole("button", { name: /actions/i }));
      await user.click(screen.getByRole("menuitem", { name: /rename/i }));
      await user.click(screen.getByRole("button", { name: /cancel/i }));

      expect(onRename).not.toHaveBeenCalled();
      expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    });
  });
});

describe("IntegrationCard — available provider", () => {
  it("renders provider name and description", () => {
    render(<IntegrationCard provider={anthropicProvider} />);
    expect(screen.getByText("Anthropic API")).toBeInTheDocument();
    expect(screen.getByText("Direct Anthropic API integration")).toBeInTheDocument();
  });

  it("shows Connect button for available provider", () => {
    render(<IntegrationCard provider={anthropicProvider} />);
    expect(screen.getByRole("button", { name: /^connect$/i })).toBeEnabled();
  });

  it("shows Coming Soon button for unavailable provider", () => {
    render(<IntegrationCard provider={{ ...anthropicProvider, available: false }} />);
    expect(screen.getByRole("button", { name: /coming soon/i })).toBeDisabled();
  });

  it("calls onConnect with provider id when Connect is clicked", async () => {
    const user = userEvent.setup();
    const onConnect = vi.fn();
    render(<IntegrationCard provider={anthropicProvider} onConnect={onConnect} />);

    await user.click(screen.getByRole("button", { name: /^connect$/i }));

    expect(onConnect).toHaveBeenCalledWith("anthropic");
  });

  it("lists up to 3 features", () => {
    render(<IntegrationCard provider={anthropicProvider} />);
    expect(screen.getByText("API key management")).toBeInTheDocument();
    expect(screen.getByText("Usage monitoring")).toBeInTheDocument();
    expect(screen.getByText("Cost tracking")).toBeInTheDocument();
  });

  it("fills the grid cell so Connect buttons align across a row", () => {
    const { container } = render(<IntegrationCard provider={anthropicProvider} />);
    expect(container.firstElementChild).toHaveClass("h-full");
    expect(screen.getByRole("button", { name: /^connect$/i })).toHaveClass("mt-auto");
  });

  it("returns null when no provider or integration is given", () => {
    const { container } = render(<IntegrationCard />);
    expect(container.firstChild).toBeNull();
  });
});

describe("IntegrationCard — label display", () => {
  it("renders label when present on connected integration", () => {
    const integration: IntegrationData = {
      ...baseIntegration,
      provider: "github",
      name: "GitHub",
      label: "Work account",
    };
    render(<IntegrationCard integration={integration} />);
    expect(screen.getByText(/Work account/)).toBeInTheDocument();
  });

  it("renders account_name when label is absent", () => {
    const integration: IntegrationData = {
      ...baseIntegration,
      provider: "github",
      name: "GitHub",
      metadata: { account_name: "my-org" },
    };
    render(<IntegrationCard integration={integration} />);
    expect(screen.getByText(/my-org/)).toBeInTheDocument();
  });

  it("prefers label over account_name when both are present", () => {
    const integration: IntegrationData = {
      ...baseIntegration,
      provider: "github",
      name: "GitHub",
      label: "Primary org",
      metadata: { account_name: "secondary-name" },
    };
    render(<IntegrationCard integration={integration} />);
    expect(screen.getByText(/Primary org/)).toBeInTheDocument();
    expect(screen.queryByText(/secondary-name/)).not.toBeInTheDocument();
  });

  it("falls back to account_name when label is whitespace-only", () => {
    const integration: IntegrationData = {
      ...baseIntegration,
      provider: "github",
      name: "GitHub",
      label: "   ",
      metadata: { account_name: "fallback-org" },
    };
    render(<IntegrationCard integration={integration} />);
    expect(screen.getByText(/fallback-org/)).toBeInTheDocument();
  });
});
