import { useMemo } from "react";
import { Link } from "react-router-dom";
import { AlertTriangle, CheckCircle2, HelpCircle, MinusCircle, XCircle, type LucideIcon } from "lucide-react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { AppRoutes } from "@/lib/routes";
import { formatDistanceToNow, humanizeToolName, cn } from "@/lib/utils";
import { formatCost, formatPercentage } from "@/lib/formatters";
import type {
  BillingProviderSlice,
  Connector,
  ConnectorProvider,
  ConnectorStatus,
  SourceHealth,
  SourceHealthState,
} from "@/lib/types";
import type { CoverageByConnector } from "@/hooks/useApi";
import { TierChip, type Tier } from "./tierChip";

// Which connector providers CAN feed a billing/usage number (eligibility map). The actual tier
// shown per row is derived from real spend in `by_provider` — an eligible connector with no
// billed row reads "no data yet", not a live invoice. Pure SCM/PM connectors are filtered out.
const SOURCE_TIER: Partial<Record<ConnectorProvider, { tier: Tier; label: string }>> = {
  anthropic: { tier: "invoice", label: "Billing" },
  openai: { tier: "invoice", label: "Billing" },
  openrouter: { tier: "invoice", label: "Billing" },
  gemini: { tier: "invoice", label: "Billing" },
  github_copilot: { tier: "fixed", label: "Billing" },
};

// Connector errors can arrive as a raw HTTP body, including a full HTML challenge page (e.g. a
// 403 from OpenRouter). Never render that verbatim: strip markup, keep any "HTTP <code>" prefix,
// collapse to a short sentence, cap length.
function cleanErrorDetail(raw: string): string {
  const looksLikeHtml = /<!doctype|<html|<head|<body|<script|<style/i.test(raw);

  if (looksLikeHtml) {
    const code = raw.match(/HTTP\s+(\d{3})/i)?.[1];
    if (code === "403") return "HTTP 403 · vendor blocked the request";
    if (code === "429") return "HTTP 429 · rate limited by vendor";
    if (code === "401") return "HTTP 401 · credentials rejected";
    if (code) return `HTTP ${code} · vendor returned an error page`;
    return "Vendor returned an error page";
  }

  // Non-HTML: keep the message, but strip any stray tags, collapse whitespace, cap length.
  const text = raw.replace(/<[^>]*>/g, " ").replace(/\s+/g, " ").trim();
  if (text.length === 0) return "Error";
  return text.length > 120 ? `${text.slice(0, 117)}…` : text;
}

// Row status glyph from the real connector state. `attention` drives the header count: an error
// (revoked key / breakage) or a mid-sync/testing state needs a look; a live or deliberately
// disconnected source (⊘) does not — spec §2.4: ⊘ "unused" is NOT a problem.
function statusIcon(
  status: ConnectorStatus,
  hasError: boolean,
): { Icon: LucideIcon; className: string; label: string; attention: boolean } {
  if (hasError || status === "error")
    return { Icon: XCircle, className: "text-chart-status-error", label: "Error", attention: true };
  if (status === "testing")
    return { Icon: AlertTriangle, className: "text-chart-status-warning", label: "Waiting for data", attention: true };
  if (status === "connected")
    return { Icon: CheckCircle2, className: "text-chart-status-success", label: "Live", attention: false };
  // disconnected (and any other non-error terminal state) → unused, not an alert.
  return { Icon: MinusCircle, className: "text-chart-status-inactive", label: "Not in use", attention: false };
}

type StatusView = { Icon: LucideIcon; className: string; label: string; attention: boolean };

const HEALTH_VIEW: Record<SourceHealthState, StatusView> = {
  key_revoked: { Icon: XCircle, className: "text-destructive", label: "Key revoked at vendor", attention: true },
  error: { Icon: XCircle, className: "text-destructive", label: "Error", attention: true },
  data_pending: { Icon: AlertTriangle, className: "text-warning", label: "Data pending", attention: true },
  no_usage_detected: { Icon: AlertTriangle, className: "text-warning", label: "No usage detected", attention: true },
  healthy: { Icon: CheckCircle2, className: "text-success", label: "Live", attention: false },
};

// Written from the server-side definitions in Billing::SourceHealth.
const STATE_DEFINITIONS: { label: string; text: string }[] = [
  { label: "Data pending", text: "Connected, but no data has synced yet." },
  { label: "Key revoked at vendor", text: "The vendor rejected the API key. Replace it in Integrations." },
  { label: "No usage detected", text: "Synced successfully, but no usage events fall in the selected date range." },
  { label: "Synced N min ago", text: "When the connector last completed a data sync." },
  { label: "Last event N min ago", text: "When the most recent usage event from this source occurred." },
];

// Disconnected connectors are deliberately unused: never a warning, whatever the server says.
function healthView(status: ConnectorStatus, health: SourceHealth | undefined, hasError: boolean): StatusView {
  if (status === "disconnected" || !health) return statusIcon(status, hasError);
  return HEALTH_VIEW[health.state];
}

// What the source actually contributed this period, read from provider-truth billing rows:
// - invoice: carries a real billed_cost (a vendor invoice line) → the source of real cost.
// - runtime: only a token-based estimate so far (no invoice line yet).
// - fixed:   a seat/subscription plan (flat cost, not per-token).
// - null:    connected, but no billing row for this provider in the period.
function realSpend(
  slice: BillingProviderSlice | undefined,
  eligible: { tier: Tier; label: string }
): { tier: Tier; label: string; detail: string } | null {
  if (!slice) return null;
  const billed = slice.billed_cost_usd ?? 0;
  const usage = slice.usage_cost_usd ?? 0;
  const isSeat = slice.billing_models?.includes("seat");

  if (isSeat) {
    // An invoice replaces the connector's seat figure (US 24): name which one is counted.
    const source = slice.fixed_cost_source ? ` · from ${slice.fixed_cost_source}` : "";
    return { tier: "fixed", label: "Billing", detail: `${formatCost(slice.cost_usd)} · seat plan${source}` };
  }
  if (billed > 0) {
    return { tier: "invoice", label: "Billing", detail: `${formatCost(billed)} billed` };
  }
  if (usage > 0) {
    return { tier: "runtime", label: "Runtime", detail: `${formatCost(usage)} estimated · no invoice yet` };
  }
  return { tier: eligible.tier, label: eligible.label, detail: "No spend this period" };
}

// Detail line for a server-derived state; null means "use the legacy detail".
function derivedDetail(
  derived: SourceHealth | undefined,
  status: ConnectorStatus,
  spendDetail: string | undefined,
): string | null {
  if (!derived || status === "disconnected") return null;
  const synced = derived.last_sync_at ? `Synced ${formatDistanceToNow(derived.last_sync_at)}` : null;
  switch (derived.state) {
    case "data_pending":
      return "Waiting for the first sync";
    case "no_usage_detected":
      return [synced, "no usage in this period"].filter(Boolean).join(" · ");
    case "healthy": {
      const event = derived.last_event_at ? `last event ${formatDistanceToNow(derived.last_event_at)}` : null;
      return [spendDetail, synced, event].filter(Boolean).join(" · ") || null;
    }
    default:
      return null;
  }
}

type SourcesCardProps = {
  connectors: Connector[];
  providers?: BillingProviderSlice[];
  coverage?: CoverageByConnector[];
  // Server-derived health rows (billing/health `sources`). Absent while loading, for roles the
  // endpoint refuses (403), or on an older API: rows then fall back to the four-state rendering.
  health?: SourceHealth[];
  isLoading?: boolean;
};

// "Sources" — where every number on the page comes from, and which give REAL cost data. Each
// row's tier + amount is derived from provider-truth billing rows (`by_provider`), so nothing is
// fabricated: invoiced reads "$X billed", estimate-only reads "Estimate", empty reads "No spend".
// Per-connector coverage % rides on each row when available (AIX-719).
export function SourcesCard({ connectors, providers = [], coverage = [], health, isLoading }: SourcesCardProps) {
  const spendByProvider = useMemo(
    () => new Map(providers.map((p) => [p.provider, p])),
    [providers]
  );
  const coverageByProvider = useMemo(
    () => new Map(coverage.filter((c) => c.provider != null).map((c) => [c.provider as string, c])),
    [coverage]
  );

  const healthByConnector = useMemo(() => new Map((health ?? []).map((h) => [h.connector_id, h])), [health]);

  const rows = useMemo(
    () =>
      connectors
        .map((c) => ({ c, provider: (c.connectorType ?? c.connector_type) as ConnectorProvider }))
        .filter(({ provider }) => SOURCE_TIER[provider] != null)
        .map(({ c, provider }) => {
          const eligible = SOURCE_TIER[provider]!;
          const spend = realSpend(spendByProvider.get(provider), eligible);
          const lastSync = c.lastSyncAt ?? c.last_sync_at;
          const hasError = Boolean(c.lastError ?? c.last_error);
          const derived = healthByConnector.get(c.id);
          const status = healthView(c.status, derived, hasError);
          const name = c.label || c.externalAccountName || c.external_account_name || humanizeToolName(provider);
          const cov = coverageByProvider.get(provider);
          const rawError = derived?.last_error ?? c.lastError ?? c.last_error;
          const isErrorState = derived && c.status !== "disconnected"
            ? derived.state === "error" || derived.state === "key_revoked"
            : hasError;
          const legacyDetail = spend
            ? spend.detail
            : lastSync
              ? `Synced ${formatDistanceToNow(lastSync)}`
              : "Not synced yet";
          const detail = isErrorState
            ? cleanErrorDetail(rawError ?? "Error")
            : (derivedDetail(derived, c.status, spend?.detail) ?? legacyDetail);
          const detailTitle = isErrorState ? (rawError ?? undefined) : undefined;
          return { c, name, status, detail, detailTitle, chip: spend ?? eligible, coverage: cov?.coverage_ratio ?? null };
        }),
    [connectors, spendByProvider, coverageByProvider, healthByConnector],
  );

  const attentionCount = rows.filter((r) => r.status.attention).length;

  return (
    <Card>
      <CardHeader className="flex flex-row items-start justify-between space-y-0">
        <div>
          <CardTitle className="type-h4">Sources</CardTitle>
          <CardDescription className="type-caption">
            {rows.length === 0
              ? "Where every spend number comes from, and which sources give real cost data"
              : attentionCount > 0
                ? `${attentionCount} of ${rows.length} sources need attention`
                : `All ${rows.length} sources healthy`}
          </CardDescription>
        </div>
        <div className="flex items-center gap-2">
          <Popover>
            <PopoverTrigger asChild>
              <Button variant="ghost" size="sm" aria-label="What do the source states mean?">
                <HelpCircle className="size-4" />
              </Button>
            </PopoverTrigger>
            <PopoverContent align="end" className="w-80">
              <dl className="space-y-2 type-caption">
                {STATE_DEFINITIONS.map((d) => (
                  <div key={d.label}>
                    <dt className="type-label text-foreground">{d.label}</dt>
                    <dd className="text-muted-foreground">{d.text}</dd>
                  </div>
                ))}
              </dl>
            </PopoverContent>
          </Popover>
          <Button asChild variant="outline" size="sm">
            <Link to={AppRoutes.integrations.root}>Manage in Integrations</Link>
          </Button>
        </div>
      </CardHeader>
      <CardContent>
        {isLoading ? (
          <p className="type-caption text-muted-foreground">Loading sources…</p>
        ) : rows.length === 0 ? (
          <p className="type-caption text-muted-foreground">
            No billing sources connected. Connect a vendor in Integrations to populate this page.
          </p>
        ) : (
          <ul className="divide-y divide-border">
            {rows.map(({ c, name, status, detail, detailTitle, chip, coverage }) => {
              const StatusIcon = status.Icon;
              return (
                <li key={c.id} className="flex flex-wrap items-center gap-x-3 gap-y-1 py-3">
                  <StatusIcon className={cn("size-4 shrink-0", status.className)} aria-hidden="true" />
                  <span
                    className="min-w-0 break-words type-label text-foreground sm:truncate"
                    title={name}
                  >
                    {name}
                  </span>
                  <span className={cn("shrink-0 type-caption font-medium", status.className)}>{status.label}</span>
                  <TierChip tier={chip.tier} className="shrink-0">
                    {chip.label}
                  </TierChip>
                  <span
                    className="ml-auto flex min-w-0 shrink items-center justify-end type-caption text-muted-foreground"
                    title={detailTitle ?? detail}
                  >
                    {coverage != null && (
                      <span className="mr-2 shrink-0 tabular-nums">{formatPercentage(coverage)} covered</span>
                    )}
                    <span className="break-words text-right sm:truncate">{detail}</span>
                  </span>
                </li>
              );
            })}
          </ul>
        )}
      </CardContent>
    </Card>
  );
}
