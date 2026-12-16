import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { Badge } from "@/components/ui/badge";
import { formatCost, formatCostBasisBreakdown, formatCount, formatPercentage, formatTokens } from "@/lib/formatters";
import type {
  BillingHealth,
  BillingProviderSlice,
  BillingReconciliationRow,
  BillingSummary,
  BillingTokenTypeTotals,
  OverviewStats,
} from "@/lib/types";

// Which KPI tile is expanded. Accrued has no data yet and is intentionally not clickable.
export type BillingMetric = "billed" | "usage" | "coverage" | "events" | "risk";

const TITLES: Record<BillingMetric, { title: string; description: string }> = {
  billed: {
    title: "Billed by provider",
    description: "Vendor-invoiced cost per provider, and how it reconciles against the token estimate.",
  },
  usage: {
    title: "Metered usage",
    description: "Token-metered spend per provider, and the committed-pool vs on-demand-overage split.",
  },
  coverage: {
    title: "Coverage & unattributed spend",
    description: "How much spend has a per-person or per-project home, and why the rest does not.",
  },
  events: {
    title: "Events & tokens",
    description: "Total events this period and the token mix that drives cost.",
  },
  risk: {
    title: "Risk & health",
    description: "Secret and PII detection alerts, plus the daily billing health checks.",
  },
};

type BillingMetricDialogProps = {
  metric: BillingMetric | null;
  onOpenChange: (open: boolean) => void;
  summary: BillingSummary | undefined;
  overview: OverviewStats | undefined;
  providers: BillingProviderSlice[];
  health: BillingHealth | undefined;
};

// Drill-down for the Insights KPI tiles. Each metric renders a compact detail view built
// only from data already fetched for the page (summary / by_provider / overview / health) —
// no new endpoint, no fabricated figure.
export function BillingMetricDialog({
  metric,
  onOpenChange,
  summary,
  overview,
  providers,
  health,
}: BillingMetricDialogProps) {
  const meta = metric ? TITLES[metric] : null;

  return (
    <Dialog open={metric !== null} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-2xl">
        {meta && (
          <DialogHeader>
            <DialogTitle>{meta.title}</DialogTitle>
            <DialogDescription>{meta.description}</DialogDescription>
          </DialogHeader>
        )}
        <div className="max-h-[60vh] overflow-y-auto">
          {metric === "billed" && (
            <BilledDetail providers={providers} reconciliation={health?.reconciliation ?? []} />
          )}
          {metric === "usage" && <UsageDetail summary={summary} providers={providers} />}
          {metric === "coverage" && <CoverageDetail summary={summary} />}
          {metric === "events" && <EventsDetail overview={overview} summary={summary} />}
          {metric === "risk" && <RiskDetail overview={overview} health={health} />}
        </div>
      </DialogContent>
    </Dialog>
  );
}

function Empty({ children }: { children: string }) {
  return <p className="py-6 text-center type-caption text-muted-foreground">{children}</p>;
}

function BilledDetail({
  providers,
  reconciliation,
}: {
  providers: BillingProviderSlice[];
  reconciliation: BillingReconciliationRow[];
}) {
  const billed = providers.filter((p) => (p.billed_cost_usd ?? 0) > 0);

  return (
    <div className="space-y-6">
      <section className="space-y-2">
        <h3 className="type-label text-muted-foreground">Billed per provider</h3>
        {billed.length === 0 ? (
          <Empty>No invoiced provider spend this period.</Empty>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Provider</TableHead>
                <TableHead className="text-right">Line items</TableHead>
                <TableHead className="text-right">Billed</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {billed.map((p) => (
                <TableRow key={p.provider}>
                  <TableCell className="font-medium capitalize">{p.provider}</TableCell>
                  <TableCell className="text-right tabular-nums text-muted-foreground">
                    {formatCount(p.line_item_count)}
                  </TableCell>
                  <TableCell className="text-right tabular-nums">{formatCost(p.billed_cost_usd ?? 0)}</TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
      </section>

      <section className="space-y-2">
        <h3 className="type-label text-muted-foreground">Reconciliation vs estimate</h3>
        {reconciliation.length === 0 ? (
          <Empty>Nothing to reconcile this period.</Empty>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Provider</TableHead>
                <TableHead className="text-right">Billed</TableHead>
                <TableHead className="text-right">Derived</TableHead>
                <TableHead className="text-right">Variance</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {reconciliation.map((r) => (
                <TableRow key={r.provider}>
                  <TableCell className="font-medium capitalize">{r.provider}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatCost(r.billed_cost_usd)}</TableCell>
                  <TableCell className="text-right tabular-nums text-muted-foreground">
                    {formatCost(r.derived_cost_usd)}
                  </TableCell>
                  <TableCell className="text-right tabular-nums">
                    {formatCost(r.variance_usd)}
                    {r.variance_pct !== null && (
                      <span className="ml-1 type-caption text-muted-foreground">
                        ({formatPercentage(r.variance_pct / 100)})
                      </span>
                    )}
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
      </section>
    </div>
  );
}

function UsageDetail({
  summary,
  providers,
}: {
  summary: BillingSummary | undefined;
  providers: BillingProviderSlice[];
}) {
  const metered = providers.filter((p) => (p.usage_cost_usd ?? 0) > 0);
  const pool = summary?.pool_vs_overage?.pool_cost_usd ?? 0;
  const overage = summary?.pool_vs_overage?.overage_cost_usd ?? 0;
  const partnerUsd = summary?.partner_usage_cost_usd ?? 0;

  return (
    <div className="space-y-6">
      <section className="space-y-2">
        <h3 className="type-label text-muted-foreground">Metered spend per provider</h3>
        {metered.length === 0 ? (
          <Empty>No metered (token-based) spend this period.</Empty>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Provider</TableHead>
                <TableHead className="text-right">Tokens in / out</TableHead>
                <TableHead className="text-right">Usage</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {metered.map((p) => (
                <TableRow key={p.provider}>
                  <TableCell className="font-medium capitalize">
                    {p.provider === "aixle_flow" ? "Aixle Flow (estimate)" : p.provider}
                  </TableCell>
                  <TableCell className="text-right tabular-nums text-muted-foreground">
                    {formatTokens(p.tokens_in ?? 0)} / {formatTokens(p.tokens_out ?? 0)}
                  </TableCell>
                  <TableCell className="text-right tabular-nums">{formatCost(p.usage_cost_usd ?? 0)}</TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
        {/* AIX-831: this is a token-rate estimate for the selected window, from the billing
            store. The Projects screen shows a lifetime raw-event cost from a different source,
            so the two numbers are not expected to match. Make that explicit here. */}
        <p className="type-caption text-muted-foreground">
          Token-based estimate for the selected period, from metered billing lines. The cost on
          the Projects screen is a lifetime total from the raw event stream, so the two figures
          come from different sources and are not expected to match.
        </p>
      </section>

      {partnerUsd > 0 && (
        <section className="space-y-1">
          <h3 className="type-label text-muted-foreground">Aixle Flow (estimate)</h3>
          <p className="type-h4 tabular-nums">{formatCost(partnerUsd)}</p>
          {formatCostBasisBreakdown(summary?.partner_cost_by_basis).map((line) => (
            <p key={line} className="type-caption text-muted-foreground">{line}</p>
          ))}
          <p className="type-caption text-muted-foreground">
            Aixle Flow cost is an estimate of activity. It is never part of Billed or Accrued.
          </p>
        </section>
      )}

      <section className="space-y-2">
        <h3 className="type-label text-muted-foreground">Committed pool vs overage</h3>
        {pool === 0 && overage === 0 ? (
          <Empty>No committed-pool spend for this period.</Empty>
        ) : (
          <dl className="grid grid-cols-2 gap-4">
            <div>
              <dt className="type-caption text-muted-foreground">Committed pool</dt>
              <dd className="type-h4 tabular-nums">{formatCost(pool)}</dd>
              <dd className="type-caption text-muted-foreground">Prepaid, consumed over the cycle</dd>
            </div>
            <div>
              <dt className="type-caption text-muted-foreground">On-demand overage</dt>
              <dd className="type-h4 tabular-nums">{formatCost(overage)}</dd>
              <dd className="type-caption text-muted-foreground">Marginal spend above the pool</dd>
            </div>
          </dl>
        )}
      </section>
    </div>
  );
}

const COVERAGE_BUCKETS: {
  key: keyof NonNullable<BillingSummary["unattributed_by_bucket"]>;
  label: string;
  why: string;
}[] = [
  { key: "__Pooled__", label: "Pooled", why: "Org-level vendor spend with no per-actor signal." },
  { key: "__Untracked__", label: "Mappable", why: "Carries an actor identity not yet bound to a person." },
  { key: "__Deleted__", label: "Deleted", why: "Actor removed at the vendor. Expected, not actionable." },
];

function CoverageDetail({ summary }: { summary: BillingSummary | undefined }) {
  const buckets = summary?.unattributed_by_bucket;
  const total = summary?.unattributed_cost_usd ?? 0;
  const mappable = summary?.mappable_cost_usd ?? 0;
  const actorCount = summary?.unmapped_actor_count ?? 0;
  const coverage = summary?.coverage_by_project ?? summary?.coverage_ratio ?? null;

  return (
    <div className="space-y-4">
      <dl className="grid grid-cols-2 gap-4">
        <div>
          <dt className="type-caption text-muted-foreground">Coverage</dt>
          <dd className="type-h4 tabular-nums">{coverage != null ? formatPercentage(coverage) : "—"}</dd>
          <dd className="type-caption text-muted-foreground">Share of spend with a home</dd>
        </div>
        <div>
          <dt className="type-caption text-muted-foreground">Unattributed</dt>
          <dd className="type-h4 tabular-nums">{formatCost(total)}</dd>
          <dd className="type-caption text-muted-foreground">Usage with no per-person owner</dd>
        </div>
      </dl>

      {!buckets || total === 0 ? (
        <Empty>All usage is attributed.</Empty>
      ) : (
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Bucket</TableHead>
              <TableHead>Why</TableHead>
              <TableHead className="text-right">Cost</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {COVERAGE_BUCKETS.map((b) => (
              <TableRow key={b.key}>
                <TableCell className="font-medium">{b.label}</TableCell>
                <TableCell className="type-caption text-muted-foreground">{b.why}</TableCell>
                <TableCell className="text-right tabular-nums">{formatCost(buckets[b.key] ?? 0)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}

      {mappable > 0 && (
        <p className="type-caption text-muted-foreground">
          <span className="font-medium text-foreground tabular-nums">{formatCost(mappable)}</span> is mappable
          {actorCount > 0 && (
            <>
              {" "}
              across <span className="font-medium text-foreground tabular-nums">{formatCount(actorCount)}</span>{" "}
              {actorCount === 1 ? "identity" : "identities"}
            </>
          )}
          . Bind identities from the Overview tab to raise coverage.
        </p>
      )}
    </div>
  );
}

const TOKEN_TYPE_ROWS: { key: keyof BillingTokenTypeTotals; label: string }[] = [
  { key: "input_uncached", label: "Input (uncached)" },
  { key: "cache_read", label: "Cache read" },
  { key: "cache_write_5m", label: "Cache write (5m)" },
  { key: "cache_write_1h", label: "Cache write (1h)" },
  { key: "output", label: "Output" },
  { key: "other", label: "Other" },
];

function EventsDetail({
  overview,
  summary,
}: {
  overview: OverviewStats | undefined;
  summary: BillingSummary | undefined;
}) {
  const totals = summary?.by_token_type;
  const total = totals ? TOKEN_TYPE_ROWS.reduce((s, r) => s + (totals[r.key] ?? 0), 0) : 0;

  return (
    <div className="space-y-4">
      <dl className="grid grid-cols-3 gap-4">
        <div>
          <dt className="type-caption text-muted-foreground">Total events</dt>
          <dd className="type-h4 tabular-nums">
            {overview != null ? formatCount(overview.total_events) : "—"}
          </dd>
        </div>
        <div>
          <dt className="type-caption text-muted-foreground">Tokens in</dt>
          <dd className="type-h4 tabular-nums">{formatTokens(overview?.total_tokens_in ?? 0)}</dd>
        </div>
        <div>
          <dt className="type-caption text-muted-foreground">Tokens out</dt>
          <dd className="type-h4 tabular-nums">{formatTokens(overview?.total_tokens_out ?? 0)}</dd>
        </div>
      </dl>

      <section className="space-y-2">
        <h3 className="type-label text-muted-foreground">Tokens by cost dimension</h3>
        {!totals || total === 0 ? (
          <Empty>No usage tokens for this period.</Empty>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Token type</TableHead>
                <TableHead className="text-right">Tokens</TableHead>
                <TableHead className="text-right">Share</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {TOKEN_TYPE_ROWS.map((row) => {
                const value = totals[row.key] ?? 0;
                return (
                  <TableRow key={row.key}>
                    <TableCell className="font-medium">{row.label}</TableCell>
                    <TableCell className="text-right tabular-nums">{formatTokens(value)}</TableCell>
                    <TableCell className="text-right tabular-nums">
                      {formatPercentage(total > 0 ? value / total : 0)}
                    </TableCell>
                  </TableRow>
                );
              })}
            </TableBody>
          </Table>
        )}
      </section>
    </div>
  );
}

function checkVariant(status: BillingHealth["checks"][number]["status"]) {
  if (status === "FAIL") return "destructive" as const;
  if (status === "WARN") return "secondary" as const;
  return "outline" as const;
}

function severityVariant(severity: BillingHealth["anomalies"][number]["severity"]) {
  if (severity === "critical") return "destructive" as const;
  if (severity === "warn") return "secondary" as const;
  return "outline" as const;
}

function RiskDetail({
  overview,
  health,
}: {
  overview: OverviewStats | undefined;
  health: BillingHealth | undefined;
}) {
  const checks = health?.checks ?? [];
  const anomalies = health?.anomalies ?? [];

  return (
    <div className="space-y-4">
      <div>
        <p className="type-caption text-muted-foreground">Risk alerts</p>
        <p className="type-h4 tabular-nums">
          {overview != null ? formatCount(overview.risk_alerts) : "—"}
        </p>
        <p className="type-caption text-muted-foreground">Secret and PII detection across events</p>
      </div>

      {checks.length > 0 && (
        <div className="flex flex-wrap gap-2">
          {checks.map((c) => (
            <Badge key={c.kind} variant={checkVariant(c.status)}>
              {c.kind.replace(/_/g, " ")}: {c.status}
              {c.count > 0 ? ` (${c.count})` : ""}
            </Badge>
          ))}
        </div>
      )}

      <section className="space-y-2">
        <h3 className="type-label text-muted-foreground">Active anomalies</h3>
        {anomalies.length === 0 ? (
          <Empty>No active anomalies. All checks pass.</Empty>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Kind</TableHead>
                <TableHead>Scope</TableHead>
                <TableHead className="text-right">Cost</TableHead>
                <TableHead className="text-right">Severity</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {anomalies.map((a) => (
                <TableRow key={a.id}>
                  <TableCell className="font-medium">{a.kind.replace(/_/g, " ")}</TableCell>
                  <TableCell className="text-muted-foreground">
                    {a.scope_type}
                    {a.scope_id ? `: ${a.scope_id}` : ""}
                  </TableCell>
                  <TableCell className="text-right tabular-nums">
                    {a.cost_usd !== null ? formatCost(a.cost_usd) : "—"}
                  </TableCell>
                  <TableCell className="text-right">
                    <Badge variant={severityVariant(a.severity)}>{a.severity}</Badge>
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
      </section>
    </div>
  );
}
