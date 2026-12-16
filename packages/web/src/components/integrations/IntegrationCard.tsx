import { useState } from "react";
import {
  MoreHorizontal,
  RefreshCw,
  CheckCircle2,
  AlertCircle,
  Clock,
  Unplug,
  FlaskConical,
  ChevronDown,
  KeyRound,
  Zap,
  Pencil,
  Building2,
  FolderKanban,
  User,
  Copy,
  Check,
  Power,
  PowerOff,
  Inbox,
  BookOpen,
  type LucideIcon,
} from "lucide-react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from "@/components/ui/dialog";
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
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { cn, formatDistanceToNow } from "@/lib/utils";
import { ProviderLogo } from "@/components/icons";
import type { ConnectorStatus, ConnectorHealthStats, ConnectorRejection } from "@/lib/types";
import { formatPercentage, formatSyncDuration } from "@/lib/formatters";
import { supportsSync, type IntegrationScope, type IntegrationProvider, type ProviderInfo } from "@/lib/providers";
import { ConnectorRejectionPanel } from "./ConnectorRejectionPanel";
import { OtelSetupInstructionsDialog } from "./OtelSetupInstructionsDialog";

export type { IntegrationScope, IntegrationProvider, ProviderInfo };

// A connector showing "Syncing…" whose last sync is older than this is treated as wedged.
// Comfortably above any real AI sync cadence (hourly) so a normal in-flight sync never trips it,
// and aligned with the backend's intent that a sync should not sit mid-flight for hours.
const SYNC_WEDGED_AFTER_MS = 3 * 60 * 60 * 1000;

function isOlderThan(timestamp: string | undefined, ms: number): boolean {
  if (!timestamp) return false;
  const parsed = Date.parse(timestamp);
  if (Number.isNaN(parsed)) return false;
  return Date.now() - parsed > ms;
}

export interface IntegrationData {
  id: string;
  provider: IntegrationProvider;
  name: string;
  status: ConnectorStatus;
  last_sync_at?: string;
  last_event_at?: string;
  sync_error?: string;
  rejection?: ConnectorRejection;
  label?: string | null;
  metadata?: {
    account_name?: string;
    resources_count?: number;
    event_count?: number;
  };
  // GitHub Copilot-specific fields (camelCase, from Alba serializer)
  copilotConnector?: boolean;
  seatCount?: number | null;
  activeUsersCount?: number | null;
  // Anthropic claude.ai seat rate (operator-entered)
  pricePerSeatUsd?: number | null;
  // OpenRouter-specific
  webhookActive?: boolean;
  webhookToken?: string;
  webhookSecretSet?: boolean;
  // Email-invoice-specific
  inboxAddress?: string;
  invoiceCount?: number;
  invoiceCountThisMonth?: number;
  lastInvoiceReceivedAt?: string;
  scope?: IntegrationScope;
}

interface IntegrationCardProps {
  integration?: IntegrationData;
  provider?: ProviderInfo;
  healthStats?: ConnectorHealthStats | null;
  onSync?: (id: string) => void;
  onTest?: (id: string) => void;
  onDisconnect?: (id: string) => void;
  onDisable?: (id: string) => void;
  onEnable?: (id: string) => void;
  onRename?: (id: string, newLabel: string) => Promise<void> | void;
  onRegenerateToken?: (id: string) => void;
  /** Copies the connector's ingest token; only handed to owners of the organization. */
  onCopyToken?: (id: string) => void | Promise<void>;
  onConnect?: (providerId: string) => void;
  onSetupWebhook?: (id: string) => void;
  onViewInvoices?: (id: string) => void;
  onSetSeatPrice?: (id: string) => void;
  otelOrgId?: string;
  /** Org viewers cannot send telemetry; the setup dialog shows no token action for them. */
  otelIsViewer?: boolean;
  isTesting?: boolean;
  className?: string;
}

const scopeConfig: Record<IntegrationScope, { label: string; Icon: LucideIcon }> = {
  org: { label: "Org", Icon: Building2 },
  project: { label: "Project", Icon: FolderKanban },
  persona: { label: "Personal", Icon: User },
};

function ScopeBadge({ scope }: { scope: IntegrationScope }) {
  const { label, Icon } = scopeConfig[scope];
  return (
    <Badge variant="secondary" className="gap-1 text-xs font-normal">
      <Icon className="size-3" />
      {label}
    </Badge>
  );
}

const statusConfig = {
  connected: {
    label: "Connected",
    icon: CheckCircle2,
    color: "text-success",
    bg: "bg-success/10",
  },
  testing: {
    label: "Testing",
    icon: RefreshCw,
    color: "text-primary",
    bg: "bg-primary/10",
  },
  error: {
    label: "Error",
    icon: AlertCircle,
    color: "text-destructive",
    bg: "bg-destructive/10",
  },
  disconnected: {
    label: "Disconnected",
    icon: Unplug,
    color: "text-muted-foreground",
    bg: "bg-muted",
  },
};

function InboxAddress({ address }: { address: string }) {
  const [copied, setCopied] = useState(false);

  const handleCopy = async () => {
    await navigator.clipboard.writeText(address);
    setCopied(true);
    setTimeout(() => setCopied(false), 2000);
  };

  return (
    <div className="space-y-1">
      <span className="text-xs text-muted-foreground">Forwarding address</span>
      <div className="flex items-stretch overflow-hidden rounded-md border bg-muted font-mono text-xs">
        <code className="flex-1 break-all px-2 py-1.5 leading-relaxed">{address}</code>
        <button
          type="button"
          onClick={handleCopy}
          className="shrink-0 border-l px-2 text-muted-foreground transition-colors hover:bg-accent hover:text-foreground"
          aria-label="Copy forwarding address"
        >
          {copied ? <Check className="size-3.5 text-success" /> : <Copy className="size-3.5" />}
        </button>
      </div>
    </div>
  );
}

function ErrorPanel({ error }: { error: string }) {
  const [expanded, setExpanded] = useState(false);

  return (
    <div className="rounded-md border border-destructive/20 bg-destructive/5 text-xs">
      <button
        type="button"
        className="flex w-full items-center gap-2 px-3 py-2 text-destructive"
        onClick={() => setExpanded((prev) => !prev)}
        aria-expanded={expanded}
      >
        <AlertCircle className="size-3 shrink-0" />
        <span className="flex-1 truncate text-left font-medium">Last error</span>
        <ChevronDown
          className={cn("size-3 shrink-0 transition-transform duration-150", expanded && "rotate-180")}
        />
      </button>
      {expanded && (
        <div className="border-t border-destructive/20 px-3 py-2">
          <p className="break-all font-mono text-destructive/80">{error}</p>
        </div>
      )}
    </div>
  );
}

export function IntegrationCard({
  integration,
  provider,
  healthStats,
  onSync,
  onTest,
  onDisconnect,
  onDisable,
  onEnable,
  onRename,
  onRegenerateToken,
  onCopyToken,
  onConnect,
  onSetupWebhook,
  onViewInvoices,
  onSetSeatPrice,
  otelOrgId,
  otelIsViewer,
  isTesting = false,
  className,
}: IntegrationCardProps) {
  const [renameOpen, setRenameOpen] = useState(false);
  const [renameValue, setRenameValue] = useState("");
  const [renameError, setRenameError] = useState<string | null>(null);
  const [isRenaming, setIsRenaming] = useState(false);
  const [regenerateOpen, setRegenerateOpen] = useState(false);
  const [disableOpen, setDisableOpen] = useState(false);
  const [otelInstructionsOpen, setOtelInstructionsOpen] = useState(false);
  // Display as available provider to connect
  if (provider && !integration) {
    return (
      <Card
        data-testid={`provider-card-${provider.id}`}
        className={cn(
          "group relative flex h-full flex-col overflow-hidden transition-all hover:shadow-md",
          !provider.available && "opacity-60",
          className
        )}
      >
        <CardHeader className="pb-3">
          <div className="flex min-w-0 items-start justify-between gap-2">
            <div className="flex min-w-0 items-center gap-3">
              <ProviderLogo provider={provider.id} size="md" showBackground />
              <div className="min-w-0">
                <CardTitle className="truncate text-base">{provider.name}</CardTitle>
                <CardDescription className="line-clamp-2 text-xs">
                  {provider.description}
                </CardDescription>
              </div>
            </div>
            <ScopeBadge scope={provider.scope} />
          </div>
        </CardHeader>
        <CardContent className="flex flex-1 flex-col space-y-4">
          <ul className="space-y-1 text-xs text-muted-foreground">
            {provider.features.slice(0, 3).map((feature) => (
              <li key={feature} className="flex items-center gap-2">
                <div className="size-1 rounded-full bg-muted-foreground" />
                {feature}
              </li>
            ))}
          </ul>
          <Button
            className="mt-auto w-full"
            disabled={!provider.available}
            onClick={() => onConnect?.(provider.id)}
          >
            {provider.available ? "Connect" : "Coming Soon"}
          </Button>
        </CardContent>
      </Card>
    );
  }

  // Display as connected integration
  if (!integration) return null;

  const effectiveStatus = (healthStats?.status ?? integration.status) as ConnectorStatus;
  const status = statusConfig[effectiveStatus];
  const StatusIcon = status.icon;
  // Push-based providers (e.g. OTEL): nothing is polled, so sync/stale/stuck concepts don't apply.
  const isPushOnly = !supportsSync(integration.provider);
  const isSyncing = effectiveStatus === "testing" && !isTesting && !isPushOnly;
  const statusLabel = isSyncing ? "Syncing…" : status.label;
  const effectiveSyncError = healthStats?.last_error ?? integration.sync_error;
  const normalizedLabel = integration.label?.trim();
  const otelLastEventAt = integration.last_event_at ?? integration.last_sync_at;
  // Hidden once an event was accepted after the last rejection, so a fixed client clears the warning.
  const activeRejection =
    isPushOnly &&
    integration.rejection &&
    (!otelLastEventAt || new Date(integration.rejection.lastRejectedAt) > new Date(otelLastEventAt))
      ? integration.rejection
      : undefined;
  const displayAccountLabel = normalizedLabel || integration.metadata?.account_name;

  // A connector that reads "Syncing…" but whose last successful sync is hours old is wedged,
  // not working: the backend only flags `stuck` once it recorded a health snapshot, so a sync
  // that bailed before writing one (nil provider payload) leaves the card stuck on "Syncing…"
  // with no signal. Surface that here from the data the card already has, unless the backend
  // already flagged stuck/stale.
  const syncWedged =
    isSyncing &&
    !healthStats?.stuck &&
    !healthStats?.stale &&
    isOlderThan(integration.last_sync_at, SYNC_WEDGED_AFTER_MS);

  const submitRename = async () => {
    if (!onRename) return;

    setRenameError(null);
    setIsRenaming(true);
    try {
      await onRename(integration.id, renameValue.trim());
      setRenameOpen(false);
    } catch (error) {
      setRenameError(error instanceof Error ? error.message : "Failed to rename connector.");
    } finally {
      setIsRenaming(false);
    }
  };

  return (
    <Card className={cn("group relative overflow-hidden transition-all hover:shadow-md", className)}>
      <CardHeader className="pb-3">
        <div className="flex min-w-0 items-start justify-between gap-2">
          <div className="flex min-w-0 items-center gap-3">
            <ProviderLogo provider={integration.provider} size="md" showBackground />
            <div className="min-w-0">
              <CardTitle className="truncate text-base">{integration.name}</CardTitle>
              <CardDescription className="truncate text-xs capitalize">
                {integration.provider.replace("-", " ")}
                {displayAccountLabel && ` · ${displayAccountLabel}`}
              </CardDescription>
              {integration.scope && (
                <div className="mt-1">
                  <ScopeBadge scope={integration.scope} />
                </div>
              )}
            </div>
          </div>
          <DropdownMenu>
            <DropdownMenuTrigger asChild>
              <Button
                variant="ghost"
                size="icon"
                className="size-8 opacity-0 transition-opacity group-hover:opacity-100"
              >
                <MoreHorizontal className="size-4" />
                <span className="sr-only">Actions</span>
              </Button>
            </DropdownMenuTrigger>
            <DropdownMenuContent align="end">
              {onViewInvoices && (
                <DropdownMenuItem onClick={() => onViewInvoices(integration.id)}>
                  <Inbox className="mr-2 size-4" />
                  View invoices
                </DropdownMenuItem>
              )}
              {onSync && (
                <DropdownMenuItem onClick={() => onSync(integration.id)}>
                  <RefreshCw className="mr-2 size-4" />
                  Sync now
                </DropdownMenuItem>
              )}
              {onTest && (
                <DropdownMenuItem
                  onClick={() => onTest(integration.id)}
                  disabled={isTesting}
                >
                  <FlaskConical className="mr-2 size-4" />
                  Test connection
                </DropdownMenuItem>
              )}
              {onCopyToken && (
                <DropdownMenuItem onClick={() => void onCopyToken(integration.id)}>
                  <Copy className="mr-2 size-4" />
                  Copy token
                </DropdownMenuItem>
              )}
              {onRegenerateToken && (
                <DropdownMenuItem
                  onClick={() =>
                    integration.provider === "email_invoice"
                      ? setRegenerateOpen(true)
                      : onRegenerateToken(integration.id)
                  }
                >
                  <KeyRound className="mr-2 size-4" />
                  Regenerate token
                </DropdownMenuItem>
              )}
              {onSetupWebhook && (
                <DropdownMenuItem onClick={() => onSetupWebhook(integration.id)}>
                  <Zap className="mr-2 size-4" />
                  Setup webhook
                </DropdownMenuItem>
              )}
              {integration.provider === "otel" && (
                <DropdownMenuItem onClick={() => setOtelInstructionsOpen(true)}>
                  <BookOpen className="mr-2 size-4" />
                  Setup instructions
                </DropdownMenuItem>
              )}
              {onSetSeatPrice && (
                <DropdownMenuItem onClick={() => onSetSeatPrice(integration.id)}>
                  <User className="mr-2 size-4" />
                  Set seat price
                </DropdownMenuItem>
              )}
              {onRename && (
                <DropdownMenuItem
                  onClick={() => {
                    setRenameValue(normalizedLabel ?? "");
                    setRenameError(null);
                    setRenameOpen(true);
                  }}
                >
                  <Pencil className="mr-2 size-4" />
                  Rename
                </DropdownMenuItem>
              )}
              {(onViewInvoices || onSync || onTest || onRegenerateToken || onCopyToken || onSetupWebhook || onSetSeatPrice || onRename || integration.provider === "otel") &&
                (onDisable || onEnable || onDisconnect) && <DropdownMenuSeparator />}
              {onEnable && effectiveStatus === "disconnected" && (
                <DropdownMenuItem onClick={() => onEnable(integration.id)}>
                  <Power className="mr-2 size-4" />
                  Enable
                </DropdownMenuItem>
              )}
              {onDisable && effectiveStatus !== "disconnected" && (
                <DropdownMenuItem onClick={() => setDisableOpen(true)}>
                  <PowerOff className="mr-2 size-4" />
                  Disable
                </DropdownMenuItem>
              )}
              <DropdownMenuItem
                className="text-destructive"
                onClick={() => onDisconnect?.(integration.id)}
              >
                <Unplug className="mr-2 size-4" />
                {onDisable || onEnable ? "Delete permanently" : "Disconnect"}
              </DropdownMenuItem>
            </DropdownMenuContent>
          </DropdownMenu>

          <Dialog open={renameOpen} onOpenChange={setRenameOpen}>
            <DialogContent aria-describedby={undefined}>
              <DialogHeader>
                <DialogTitle>Rename connector</DialogTitle>
              </DialogHeader>
              <div className="space-y-2 py-2">
                <Label htmlFor="rename-label">Label</Label>
                <Input
                  id="rename-label"
                  value={renameValue}
                  onChange={(e) => setRenameValue(e.target.value)}
                  placeholder="e.g. Work account, Team A"
                  onKeyDown={(e) => {
                    if (e.key === "Enter") {
                      void submitRename();
                    }
                  }}
                  autoFocus
                />
                {renameError && (
                  <p className="text-xs text-destructive">{renameError}</p>
                )}
              </div>
              <DialogFooter>
                <Button
                  variant="outline"
                  onClick={() => setRenameOpen(false)}
                  disabled={isRenaming}
                >
                  Cancel
                </Button>
                <Button
                  onClick={() => void submitRename()}
                  disabled={isRenaming}
                >
                  {isRenaming ? "Saving…" : "Save"}
                </Button>
              </DialogFooter>
            </DialogContent>
          </Dialog>

          <AlertDialog open={regenerateOpen} onOpenChange={setRegenerateOpen}>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>Regenerate forwarding address?</AlertDialogTitle>
                <AlertDialogDescription>
                  A new inbox address will be issued and the current one will stop
                  accepting mail immediately. Any invoice forwarded to the old address
                  after this will bounce. Update your forwarding rule right after.
                  Only do this if the address has been exposed or misused.
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Cancel</AlertDialogCancel>
                <AlertDialogAction
                  onClick={() => {
                    onRegenerateToken?.(integration.id);
                    setRegenerateOpen(false);
                  }}
                >
                  Regenerate
                </AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>

          <AlertDialog open={disableOpen} onOpenChange={setDisableOpen}>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>Disable this connector?</AlertDialogTitle>
                <AlertDialogDescription>
                  It will stop accepting new invoices right away. The forwarding
                  address and all invoices received so far are kept, so you can
                  re-enable it later and the same address keeps working. No history
                  is deleted.
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Cancel</AlertDialogCancel>
                <AlertDialogAction
                  onClick={() => {
                    onDisable?.(integration.id);
                    setDisableOpen(false);
                  }}
                >
                  Disable
                </AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>

          {integration.provider === "otel" && (
            <OtelSetupInstructionsDialog
              open={otelInstructionsOpen}
              onOpenChange={setOtelInstructionsOpen}
              orgId={otelOrgId}
              isViewer={otelIsViewer}
            />
          )}
        </div>
      </CardHeader>
      <CardContent className="space-y-3">
        <div className="flex items-center justify-between">
          <div className="flex flex-wrap items-center gap-2">
            {isTesting ? (
              <Badge variant="outline" className="gap-1 bg-primary/10">
                <RefreshCw className="size-3 animate-spin text-primary" />
                <span className="text-primary">Testing…</span>
              </Badge>
            ) : (
              <Badge variant="outline" className={cn("gap-1", status.bg)}>
                <StatusIcon
                  className={cn("size-3", status.color, effectiveStatus === "testing" && "animate-spin")}
                />
                <span className={status.color}>{statusLabel}</span>
              </Badge>
            )}
            {integration.webhookActive !== undefined && (
              integration.webhookActive ? (
                <Badge variant="outline" className="gap-1 bg-success/10">
                  <Zap className="size-3 text-success" />
                  <span className="text-success">Webhook active</span>
                </Badge>
              ) : (
                <Badge
                  variant="outline"
                  className="cursor-pointer gap-1 bg-muted transition-colors hover:bg-warning/10"
                  onClick={() => onSetupWebhook?.(integration.id)}
                  title="Click to set up webhook for per-request tracking"
                >
                  <Zap className="size-3 text-muted-foreground" />
                  <span className="text-muted-foreground">Webhook inactive</span>
                </Badge>
              )
            )}
          </div>
          {integration.provider !== "email_invoice" &&
            integration.metadata?.resources_count !== undefined && (
              <span className="text-xs text-muted-foreground">
                {integration.metadata.resources_count} resources
              </span>
            )}
        </div>

        {integration.inboxAddress && (
          <InboxAddress address={integration.inboxAddress} />
        )}

        {integration.provider === "email_invoice" &&
          integration.invoiceCount !== undefined && (
            <div className="truncate text-xs text-muted-foreground">
              {integration.invoiceCount === 1
                ? "1 invoice received"
                : `${integration.invoiceCount} invoices received`}
              {integration.invoiceCountThisMonth
                ? ` · +${integration.invoiceCountThisMonth} this month`
                : ""}
            </div>
          )}

        {integration.seatCount != null && (
          <div className="text-xs text-muted-foreground">
            {integration.seatCount} seats
            {integration.activeUsersCount != null && ` · ${integration.activeUsersCount} active`}
          </div>
        )}

        {integration.provider === "email_invoice" ? (
          integration.lastInvoiceReceivedAt && (
            <div className="flex items-center gap-1 text-xs text-muted-foreground">
              <Clock className="size-3" />
              Last received {formatDistanceToNow(integration.lastInvoiceReceivedAt)}
            </div>
          )
        ) : isPushOnly ? (
          <div className="flex items-center gap-1 text-xs text-muted-foreground">
            <Clock className="size-3" />
            {otelLastEventAt
              ? `Last event received ${formatDistanceToNow(otelLastEventAt)}`
              : "Waiting for first event"}
          </div>
        ) : (
          integration.last_sync_at && (
            <div className="flex items-center gap-1 text-xs text-muted-foreground">
              <Clock className="size-3" />
              Last synced {formatDistanceToNow(integration.last_sync_at)}
            </div>
          )
        )}

        {integration.provider !== "email_invoice" &&
          integration.metadata?.event_count !== undefined && (
            <div className="truncate text-xs text-muted-foreground">
              {integration.metadata.event_count} {isPushOnly ? "events" : "synced events"}
              {!isPushOnly && integration.last_event_at ? ` · latest activity ${formatDistanceToNow(integration.last_event_at)}` : ""}
            </div>
          )}

        {!isPushOnly && healthStats?.stuck && (
          <div className="flex items-center gap-1 text-xs font-medium text-warning">
            <AlertCircle className="size-3 shrink-0" />
            Sync stuck — started over an hour ago
          </div>
        )}

        {syncWedged && (
          <div className="flex items-center gap-1 text-xs font-medium text-warning">
            <AlertCircle className="size-3 shrink-0" />
            {integration.last_sync_at
              ? `Sync looks stuck — still syncing since ${formatDistanceToNow(integration.last_sync_at)}`
              : "Sync looks stuck"}
          </div>
        )}

        {!isPushOnly && healthStats?.stale && !healthStats.stuck && (
          <div className="flex items-center gap-1 text-xs font-medium text-warning">
            <AlertCircle className="size-3 shrink-0" />
            {integration.last_sync_at
              ? `Sync is stale — last synced ${formatDistanceToNow(integration.last_sync_at)}`
              : "Never synced"}
          </div>
        )}

        {activeRejection && <ConnectorRejectionPanel rejection={activeRejection} />}

        {effectiveSyncError && (
          <ErrorPanel error={effectiveSyncError} />
        )}

        {!isPushOnly && healthStats && (healthStats.success_rate_7d != null || healthStats.avg_sync_duration_ms_7d != null) && (
          <div className="flex items-center gap-3 rounded-md bg-muted/50 px-2.5 py-1.5 text-xs text-muted-foreground">
            {healthStats.success_rate_7d != null && (
              <span
                className={cn(
                  "font-medium",
                  healthStats.success_rate_7d >= 0.9 ? "text-success" :
                  healthStats.success_rate_7d >= 0.7 ? "text-warning" :
                  "text-destructive"
                )}
              >
                {formatPercentage(healthStats.success_rate_7d)} success
              </span>
            )}
            {healthStats.success_rate_7d != null && healthStats.avg_sync_duration_ms_7d != null && (
              <span className="text-muted-foreground/40">·</span>
            )}
            {healthStats.avg_sync_duration_ms_7d != null && (
              <span>avg {formatSyncDuration(healthStats.avg_sync_duration_ms_7d)}</span>
            )}
            <span className="ml-auto opacity-60">7d</span>
          </div>
        )}
      </CardContent>
    </Card>
  );
}
