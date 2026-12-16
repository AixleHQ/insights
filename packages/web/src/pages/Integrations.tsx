import { useEffect, useMemo, useState } from "react";
import { useNavigate, useParams } from "react-router-dom";
import { toast } from "sonner";
import { useOrg } from "@/contexts/OrgContext";
import { ApiError } from "@/lib/api";
import { copyTextFromPromise } from "@/lib/clipboard";
import {
  useConnectors,
  useConnectorHealth,
  useSyncConnector,
  useDeleteConnector,
  useTestConnector,
  useUpdateConnector,
  useSendTestInvoiceEmail,
  useRegenerateInboxToken,
  useDisableConnector,
  useEnableConnector,
  useRegenerateConnectorToken,
  useRevealConnectorToken,
  useCurrentUser,
} from "@/hooks/useApi";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Button } from "@/components/ui/button";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import {
  IntegrationCard,
  IntegrationSkeleton,
  type IntegrationProvider,
  type ProviderInfo,
} from "@/components/integrations";
import type { ConnectorStatus } from "@/lib/types";
import type { IntegrationData, IntegrationScope } from "@/components/integrations";
import { ApiKeyConnectSheet } from "@/components/integrations/ApiKeyConnectSheet";
import { OrgSlackConnectSheet } from "@/components/integrations/OrgSlackConnectSheet";
import { OpenrouterWebhookSheet } from "@/components/integrations/OpenrouterWebhookSheet";
import { EmailInvoiceConnectSheet } from "@/components/integrations/EmailInvoiceConnectSheet";
import { AixleFlowConnectSheet } from "@/components/integrations/AixleFlowConnectSheet";
import { AixleFlowConnectionsPanel } from "@/components/integrations/AixleFlowConnectionsPanel";
import { EmailInvoicesSheet } from "@/components/integrations/EmailInvoicesSheet";
import { AnthropicSeatPriceSheet } from "@/components/integrations/AnthropicSeatPriceSheet";
import { availableProviders, categoryLabels, supportsSync } from "@/lib/providers";
import { AppRoutes } from "@/lib/routes";
import { SHOW_INTEGRATION_CATALOG } from "@/lib/featureFlags";

const AI_PROVIDERS = new Set(["anthropic", "openai", "openrouter", "gemini", "cursor"]);
const SLACK_PROVIDERS = new Set(["slack"]);
const EMAIL_INVOICE_PROVIDERS = new Set(["email_invoice"]);
const AIXLE_FLOW_PROVIDER = "aixle_flow";



export function Integrations() {
  const { currentOrg, hasRole } = useOrg();
  const navigate = useNavigate();
  const { status } = useParams<{ status: string }>();

  const isOwner = hasRole(["owner"]);

  const { data: connectorsData, isLoading: connectorsLoading } = useConnectors(
    currentOrg?.id || "",
  );
  const isAnyConnectorSyncing = useMemo(
    () => (connectorsData ?? []).some((c) => c.status === "testing" && supportsSync((c.connectorType ?? "github") as IntegrationProvider)),
    [connectorsData],
  );
  const { data: healthData } = useConnectorHealth(currentOrg?.id || "", {
    enabled: isOwner,
    refetchInterval: isAnyConnectorSyncing ? 3_000 : false,
  });
  const isLoading = connectorsLoading;

  const healthStatsById = useMemo(() => {
    const map = new Map(
      (healthData?.connectors ?? []).map((s) => [s.id, s])
    );
    return map;
  }, [healthData]);
  const syncConnector = useSyncConnector();
  const deleteConnector = useDeleteConnector();
  const testConnector = useTestConnector();
  const updateConnector = useUpdateConnector();
  const sendTestInvoiceEmail = useSendTestInvoiceEmail();
  const regenerateInboxToken = useRegenerateInboxToken();
  const disableConnector = useDisableConnector();
  const enableConnector = useEnableConnector();
  const regenerateConnectorToken = useRegenerateConnectorToken();
  const revealConnectorToken = useRevealConnectorToken();
  const { data: currentUser } = useCurrentUser();
  const canCopyOtelToken = isOwner || Boolean(currentUser?.globalAdmin ?? currentUser?.super_admin);

  // Aixle Flow is visible to org owners and super admins only — no read-only variant for anyone else.
  const canSeeAixleFlow = isOwner || Boolean(currentUser?.globalAdmin ?? currentUser?.super_admin);
  const [aixleFlowSheetOpen, setAixleFlowSheetOpen] = useState(false);
  // Switching to an org where the user cannot see Flow closes the sheet (no stale open state on switch back).
  useEffect(() => {
    if (!canSeeAixleFlow) setAixleFlowSheetOpen(false);
  }, [canSeeAixleFlow]);

  const activeTab = status === "available" ? "available" : "connected";
  const [scopeFilter, setScopeFilter] = useState<IntegrationScope | "all">("all");
  const [sheetOpen, setSheetOpen] = useState(false);
  const [connectingProvider, setConnectingProvider] =
    useState<ProviderInfo | null>(null);
  const [slackSheetOpen, setSlackSheetOpen] = useState(false);
  const [emailInvoiceSheetOpen, setEmailInvoiceSheetOpen] = useState(false);
  const [invoicesSheetOpen, setInvoicesSheetOpen] = useState(false);
  const [testingConnectorId, setTestingConnectorId] = useState<string | null>(null);
  const [disconnectingConnectorId, setDisconnectingConnectorId] = useState<string | null>(null);
  const [regeneratingConnectorId, setRegeneratingConnectorId] = useState<string | null>(null);
  const [webhookSheetOpen, setWebhookSheetOpen] = useState(false);
  const [webhookSheetData, setWebhookSheetData] = useState<{
    connectorId: string;
    webhookActive: boolean;
    webhookToken?: string;
    webhookSecretSet?: boolean;
  } | null>(null);
  const [seatPriceSheetOpen, setSeatPriceSheetOpen] = useState(false);
  const [seatPriceSheetData, setSeatPriceSheetData] = useState<{
    connectorId: string;
    seatCount?: number | null;
    activeUsers?: number | null;
    pricePerSeatUsd?: number | null;
  } | null>(null);

  const handleConnectSuccess = () => navigate(AppRoutes.integrations.connected);

  // Transform API response to component format
  const integrations = useMemo(() => {
    // aixle_flow connectors render in AixleFlowConnectionsPanel, never as generic cards.
    return (connectorsData ?? []).filter((c) => c.connectorType !== AIXLE_FLOW_PROVIDER).map((c) => {
      const connectorType = c.connectorType ?? "github";
      const providerInfo = availableProviders.find((p) => p.id === connectorType);

      return {
        id: c.id,
        provider: connectorType as IntegrationProvider,
        name: c.externalAccountName || c.externalAccountId || providerInfo?.name || connectorType,
        status: c.status as ConnectorStatus,
        label: c.label,
        last_sync_at: c.lastSyncAt ?? undefined,
        last_event_at: c.lastEventAt ?? undefined,
        sync_error: c.lastError ?? undefined,
        rejection: c.rejection ?? undefined,
        metadata: {
          account_name: c.externalAccountName || c.externalAccountId || "",
          resources_count: c.repositoryCount ?? 0,
          event_count: c.syncedEventCount ?? 0,
        },
        copilotConnector: c.copilotConnector,
        seatCount: c.seatCount,
        activeUsersCount: c.activeUsersCount,
        pricePerSeatUsd: connectorType === "anthropic" ? c.pricePerSeatUsd : undefined,
        webhookActive: connectorType === "openrouter" ? (c.webhookActive ?? false) : undefined,
        webhookToken: connectorType === "openrouter" ? c.webhookToken : undefined,
        webhookSecretSet: connectorType === "openrouter" ? (c.webhookSecretSet ?? false) : undefined,
        inboxAddress: connectorType === "email_invoice" ? c.inboxAddress ?? undefined : undefined,
        invoiceCount: connectorType === "email_invoice" ? c.invoiceCount ?? undefined : undefined,
        invoiceCountThisMonth:
          connectorType === "email_invoice" ? c.invoiceCountThisMonth ?? undefined : undefined,
        lastInvoiceReceivedAt:
          connectorType === "email_invoice" ? c.lastInvoiceReceivedAt ?? undefined : undefined,
        scope: c.scope as IntegrationScope,
      };
    });
  }, [connectorsData]);

  const handleConnect = (providerId: string) => {
    if (AI_PROVIDERS.has(providerId)) {
      const provider = availableProviders.find((p) => p.id === providerId) ?? null;
      setConnectingProvider(provider);
      setSheetOpen(true);
    } else if (SLACK_PROVIDERS.has(providerId)) {
      setSlackSheetOpen(true);
    } else if (providerId === AIXLE_FLOW_PROVIDER) {
      setAixleFlowSheetOpen(true);
    } else if (EMAIL_INVOICE_PROVIDERS.has(providerId)) {
      setEmailInvoiceSheetOpen(true);
    } else {
      navigate(AppRoutes.integrations.setup(providerId));
    }
  };

  const handleSync = async (id: string) => {
    if (!currentOrg) return;
    try {
      await syncConnector.mutateAsync({
        orgId: currentOrg.id,
        connectorId: id,
      });
    } catch (error) {
      console.error("Failed to sync integration:", error);
    }
  };

  const handleDisconnect = (id: string) => {
    setDisconnectingConnectorId(id);
  };

  const handleDisconnectConfirm = async () => {
    if (!currentOrg || !disconnectingConnectorId) return;
    try {
      await deleteConnector.mutateAsync({ orgId: currentOrg.id, connectorId: disconnectingConnectorId });
    } catch (error) {
      console.error("Failed to disconnect integration:", error);
    } finally {
      setDisconnectingConnectorId(null);
    }
  };

  const handleRename = async (id: string, newLabel: string) => {
    if (!currentOrg) return;
    await updateConnector.mutateAsync({
      orgId: currentOrg.id,
      connectorId: id,
      data: { label: newLabel },
    });
  };

  const handleTest = async (id: string) => {
    if (!currentOrg) return;
    const integration = integrations.find((i) => i.id === id);
    setTestingConnectorId(id);
    try {
      if (integration?.provider === "email_invoice") {
        await sendTestInvoiceEmail.mutateAsync({
          orgId: currentOrg.id,
          connectorId: id,
        });
      } else {
        await testConnector.mutateAsync({
          orgId: currentOrg.id,
          connectorId: id,
        });
      }
    } catch (error) {
      console.error("Failed to test connector:", error);
    } finally {
      setTestingConnectorId(null);
    }
  };

  const handleRegenerateToken = async (id: string) => {
    if (!currentOrg) return;
    try {
      await regenerateInboxToken.mutateAsync({
        orgId: currentOrg.id,
        connectorId: id,
      });
    } catch (error) {
      console.error("Failed to regenerate inbox token:", error);
    }
  };

  const handleDisable = async (id: string) => {
    if (!currentOrg) return;
    try {
      await disableConnector.mutateAsync({ orgId: currentOrg.id, connectorId: id });
    } catch (error) {
      console.error("Failed to disable connector:", error);
    }
  };

  const handleEnable = async (id: string) => {
    if (!currentOrg) return;
    try {
      await enableConnector.mutateAsync({ orgId: currentOrg.id, connectorId: id });
    } catch (error) {
      console.error("Failed to enable connector:", error);
    }
  };

  const handleRegenerateOtelToken = (id: string) => {
    setRegeneratingConnectorId(id);
  };

  const handleRegenerateOtelTokenConfirm = async () => {
    if (!currentOrg || !regeneratingConnectorId) return;
    const connectorId = regeneratingConnectorId;
    setRegeneratingConnectorId(null);
    try {
      // The organization token is transitional: the new value is copied rather than shown in the
      // setup dialog, which now only deals with personal tokens.
      await copyTextFromPromise(async () => {
        const response = await regenerateConnectorToken.mutateAsync({
          orgId: currentOrg.id,
          connectorId,
        });
        return response.data.ingestToken ?? "";
      });
      toast.success("New organization token copied. The previous one stopped working.");
    } catch (error) {
      console.error("Failed to regenerate ingest token:", error);
      toast.error("Couldn't regenerate the token");
    }
  };

  const handleCopyOtelToken = async (id: string) => {
    if (!currentOrg) return;
    try {
      await copyTextFromPromise(async () => {
        const response = await revealConnectorToken.mutateAsync({
          orgId: currentOrg.id,
          connectorId: id,
        });
        return response.data.ingestToken;
      });
      toast.success("Token copied");
    } catch (error) {
      const notRetrievable =
        error instanceof ApiError &&
        (error.data as { code?: string } | null)?.code === "token_not_retrievable";
      toast.error(
        notRetrievable
          ? "This token can't be read back. Regenerate it to get a new one."
          : "Couldn't copy the token"
      );
    } finally {
      revealConnectorToken.reset();
    }
  };

  const handleSetupWebhook = (id: string) => {
    const integration = integrations.find((i: IntegrationData) => i.id === id);
    if (!integration) return;
    setWebhookSheetData({
      connectorId: id,
      webhookActive: integration.webhookActive ?? false,
      webhookToken: integration.webhookToken,
      webhookSecretSet: integration.webhookSecretSet,
    });
    setWebhookSheetOpen(true);
  };

  const handleSetSeatPrice = (id: string) => {
    const integration = integrations.find((i) => i.id === id);
    if (!integration) return;
    setSeatPriceSheetData({
      connectorId: id,
      seatCount: integration.seatCount,
      activeUsers: integration.activeUsersCount,
      pricePerSeatUsd: integration.pricePerSeatUsd,
    });
    setSeatPriceSheetOpen(true);
  };

  // Filtered integrations by scope
  const filteredIntegrations = scopeFilter === "all"
    ? integrations
    : integrations.filter((i: IntegrationData) => i.scope === scopeFilter);

  // Scope counts for filter pills
  const scopeCounts = useMemo(() => ({
    org: integrations.filter((i: IntegrationData) => i.scope === "org").length,
    project: integrations.filter((i: IntegrationData) => i.scope === "project").length,
    persona: integrations.filter((i: IntegrationData) => i.scope === "persona").length,
  }), [integrations]);

  // Get providers that are already connected
  const connectedProviders = new Set(integrations.map((c: IntegrationData) => c.provider));

  // Multi-instance providers (github, gitlab, etc.) always appear in Available.
  // Single-instance providers are hidden once connected.
  const unconnectedProviders = availableProviders.filter(
    (p) =>
      (p.id !== AIXLE_FLOW_PROVIDER || canSeeAixleFlow) &&
      (p.multiInstance || !connectedProviders.has(p.id)),
  );

  // Group unconnected providers by category
  const providersByCategory = useMemo(() => {
    const grouped: Record<ProviderInfo["category"], ProviderInfo[]> = {
      code: [],
      project: [],
      ai: [],
      design: [],
      billing: [],
      communication: [],
    };
    unconnectedProviders.forEach((p) => {
      grouped[p.category].push(p);
    });
    return grouped;
  }, [unconnectedProviders]);

  return (
    <div className="space-y-6">
      <div className="flex items-start justify-between">
        <div>
          <h1 className="type-h2">Integrations</h1>
          <p className="text-sm text-muted-foreground">
            Connect external services to sync repositories, track AI usage, and
            more
          </p>
        </div>
        <div className="flex items-center gap-2">
          {isOwner && currentOrg && (
            <Button
              variant="outline"
              size="sm"
              onClick={() => navigate(AppRoutes.settings.webhookDeliveries(currentOrg.id))}
            >
              Webhook deliveries
            </Button>
          )}
          {isOwner && SHOW_INTEGRATION_CATALOG && (
            <Button variant="outline" size="sm" onClick={() => navigate(AppRoutes.integrations.manage)}>
              Manage Catalog
            </Button>
          )}
        </div>
      </div>

      <Tabs
        value={activeTab}
        onValueChange={(value) => navigate(AppRoutes.integrations.byStatus(value))}
        className="space-y-4"
      >
        <TabsList>
          <TabsTrigger value="connected">
            Connected ({filteredIntegrations.length})
          </TabsTrigger>
          <TabsTrigger value="available">
            Available ({unconnectedProviders.length})
          </TabsTrigger>
        </TabsList>

        <TabsContent value="connected" className="space-y-4">
          {isOwner && healthData?.summary && healthData.summary.total > 0 && (() => {
            const s = healthData.summary;
            const allHealthy =
              s.error === 0 && s.stale === 0 && s.stuck === 0 && s.testing === 0;
            const segments = [
              { count: s.error, label: "failing", className: "text-destructive" },
              { count: s.stale, label: "stale", className: "text-warning" },
              { count: s.stuck, label: "stuck", className: "text-warning" },
              { count: s.testing - s.stuck, label: "syncing", className: "text-muted-foreground" },
              { count: s.healthy, label: "healthy", className: "text-success" },
            ].filter((seg) => seg.count > 0);
            return (
              <div className="flex items-center gap-2 rounded-md border px-3 py-2 text-sm">
                <span className="text-muted-foreground">Connector health:</span>
                {allHealthy ? (
                  <span className="font-medium text-success">
                    All {s.total} connectors healthy
                  </span>
                ) : (
                  <span className="font-medium">
                    {segments.map((seg, i) => (
                      <span key={seg.label} className={seg.className}>
                        {i > 0 && <span className="text-muted-foreground"> · </span>}
                        {seg.count} {seg.label}
                      </span>
                    ))}
                  </span>
                )}
                {s.disconnected > 0 && (
                  <span className="text-muted-foreground">
                    · {s.disconnected} disconnected
                  </span>
                )}
              </div>
            );
          })()}
          {!isLoading && integrations.length > 0 && (
            <div className="flex flex-wrap gap-2">
              {(["all", "org", "project", "persona"] as const).map((s) => {
                const label = s === "all" ? "All" : s === "org" ? "Org" : s === "project" ? "Project" : "Personal";
                const count = s === "all" ? integrations.length : scopeCounts[s];
                return (
                  <button
                    key={s}
                    type="button"
                    onClick={() => setScopeFilter(s)}
                    className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1 text-caption font-medium transition-colors ${
                      scopeFilter === s
                        ? "border-primary bg-primary text-primary-foreground"
                        : "border-border bg-background text-muted-foreground hover:border-primary/50 hover:text-foreground"
                    }`}
                  >
                    {label}
                    <span className={`rounded-full px-1.5 py-0.5 text-[10px] leading-none ${
                      scopeFilter === s ? "bg-primary-foreground/20 text-primary-foreground" : "bg-muted"
                    }`}>
                      {count}
                    </span>
                  </button>
                );
              })}
            </div>
          )}
          {canSeeAixleFlow && (
            <AixleFlowConnectionsPanel onConnect={() => setAixleFlowSheetOpen(true)} />
          )}
          {isLoading ? (
            <div className="grid gap-4 md:grid-cols-2 lg:grid-cols-3">
              {Array.from({ length: 3 }).map((_, i) => (
                <IntegrationSkeleton key={i} />
              ))}
            </div>
          ) : integrations.length === 0 ? (
            <div className="flex flex-col items-center justify-center rounded-lg border border-dashed py-12">
              <p className="text-muted-foreground">
                No integrations configured
              </p>
              <p className="mt-1 text-sm text-muted-foreground">
                Connect a service to get started
              </p>
            </div>
          ) : filteredIntegrations.length === 0 ? (
            <div className="flex flex-col items-center justify-center rounded-lg border border-dashed py-8">
              <p className="text-muted-foreground text-sm">
                No integrations in this scope
              </p>
            </div>
          ) : (
            <div className="grid gap-4 md:grid-cols-2 lg:grid-cols-3">
              {filteredIntegrations.map((integration: IntegrationData) => (
                <IntegrationCard
                  key={integration.id}
                  integration={integration}
                  healthStats={healthStatsById.get(integration.id) ?? null}
                  onSync={integration.provider === "slack" || integration.provider === "email_invoice" || !supportsSync(integration.provider) ? undefined : handleSync}
                  onTest={integration.provider === "email_invoice" || !supportsSync(integration.provider) ? undefined : handleTest}
                  onDisconnect={handleDisconnect}
                  onDisable={integration.provider === "email_invoice" ? handleDisable : undefined}
                  onEnable={integration.provider === "email_invoice" ? handleEnable : undefined}
                  onRename={handleRename}
                  onViewInvoices={integration.provider === "email_invoice" ? () => setInvoicesSheetOpen(true) : undefined}
                  onSetupWebhook={integration.provider === "openrouter" ? handleSetupWebhook : undefined}
                  onRegenerateToken={
                    integration.provider === "email_invoice"
                      ? handleRegenerateToken
                      : integration.provider === "otel"
                        ? handleRegenerateOtelToken
                        : undefined
                  }
                  onCopyToken={
                    integration.provider === "otel" && canCopyOtelToken ? handleCopyOtelToken : undefined
                  }
                  onSetSeatPrice={integration.provider === "anthropic" ? handleSetSeatPrice : undefined}
                  otelOrgId={currentOrg?.id}
                  otelIsViewer={hasRole("viewer")}
                  isTesting={testingConnectorId === integration.id}
                />
              ))}
            </div>
          )}
        </TabsContent>

        <TabsContent value="available" className="space-y-8">
          {Object.entries(providersByCategory).map(([category, providers]) => {
            if (providers.length === 0) return null;
            return (
              <div key={category} className="space-y-4">
                <h2 className="type-h4">
                  {categoryLabels[category as ProviderInfo["category"]]}
                </h2>
                <div className="grid gap-4 md:grid-cols-2 lg:grid-cols-3">
                  {providers.map((provider) => (
                    <IntegrationCard
                      key={provider.id}
                      provider={provider}
                      onConnect={handleConnect}
                    />
                  ))}
                </div>
              </div>
            );
          })}
        </TabsContent>
      </Tabs>

      <ApiKeyConnectSheet
        provider={connectingProvider}
        open={sheetOpen}
        onOpenChange={setSheetOpen}
        onSuccess={handleConnectSuccess}
      />

      <OrgSlackConnectSheet
        open={slackSheetOpen}
        onOpenChange={setSlackSheetOpen}
        onSuccess={handleConnectSuccess}
      />

      <EmailInvoiceConnectSheet
        open={emailInvoiceSheetOpen}
        onOpenChange={setEmailInvoiceSheetOpen}
        onSuccess={handleConnectSuccess}
      />

      {canSeeAixleFlow && (
        <AixleFlowConnectSheet open={aixleFlowSheetOpen} onOpenChange={setAixleFlowSheetOpen} />
      )}

      <EmailInvoicesSheet
        open={invoicesSheetOpen}
        onOpenChange={setInvoicesSheetOpen}
        orgId={currentOrg?.id || ""}
      />

      {webhookSheetData && (
        <OpenrouterWebhookSheet
          open={webhookSheetOpen}
          onOpenChange={setWebhookSheetOpen}
          connectorId={webhookSheetData.connectorId}
          webhookActive={webhookSheetData.webhookActive}
          webhookToken={webhookSheetData.webhookToken}
          webhookSecretSet={webhookSheetData.webhookSecretSet}
        />
      )}

      {seatPriceSheetData && (
        <AnthropicSeatPriceSheet
          open={seatPriceSheetOpen}
          onOpenChange={setSeatPriceSheetOpen}
          connectorId={seatPriceSheetData.connectorId}
          seatCount={seatPriceSheetData.seatCount}
          activeUsers={seatPriceSheetData.activeUsers}
          pricePerSeatUsd={seatPriceSheetData.pricePerSeatUsd}
        />
      )}

      <AlertDialog
        open={regeneratingConnectorId !== null}
        onOpenChange={(open) => { if (!open) setRegeneratingConnectorId(null); }}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Regenerate the ingest token?</AlertDialogTitle>
            <AlertDialogDescription>
              This issues a new organization ingest token and invalidates the current one
              immediately. Everyone who sends telemetry with the old token (Claude Code, Cursor,
              Codex, Gemini CLI) will stop being able to send it until they switch to the new
              one. You will see the new token once it is issued.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction onClick={handleRegenerateOtelTokenConfirm}>
              Regenerate token
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>

      <AlertDialog
        open={disconnectingConnectorId !== null}
        onOpenChange={(open) => { if (!open) setDisconnectingConnectorId(null); }}
      >
        <AlertDialogContent>
          {(() => {
            const disconnecting = integrations.find((i) => i.id === disconnectingConnectorId);
            const isEmailInvoice = disconnecting?.provider === "email_invoice";
            return (
              <>
                <AlertDialogHeader>
                  <AlertDialogTitle>
                    {isEmailInvoice ? "Delete this connector permanently?" : "Disconnect integration?"}
                  </AlertDialogTitle>
                  <AlertDialogDescription>
                    {isEmailInvoice ? (
                      <>
                        This removes the connector and its forwarding address for good.
                        The address stops accepting mail and cannot be restored, and every
                        invoice received through it is deleted. If you only want to pause
                        it, use Disable instead — that keeps the address and history.
                      </>
                    ) : (
                      <>This will remove the integration from your organization. You can reconnect it at any time.</>
                    )}
                  </AlertDialogDescription>
                </AlertDialogHeader>
                <AlertDialogFooter>
                  <AlertDialogCancel>Cancel</AlertDialogCancel>
                  <AlertDialogAction onClick={handleDisconnectConfirm}>
                    {isEmailInvoice ? "Delete permanently" : "Disconnect"}
                  </AlertDialogAction>
                </AlertDialogFooter>
              </>
            );
          })()}
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}
