import { useMemo } from "react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { cn, humanizeToolName } from "@/lib/utils";
import { formatCost, formatDeltaPercent } from "@/lib/formatters";
import type { BillingProviderSlice, BillingSummary } from "@/lib/types";

// billing_model keys grouped into the lanes the invoice is built from — mirrors the API's
// SpendQuery::LEDGER_LANES. Metered = per-token / on-demand cloud; Seats = subscription seats,
// pools and their overage.
const LANE_KEYS = {
  metered: ["usage", "cloud_cost"],
  seats: ["seat", "pool", "overage"],
} as const;

type Row = {
  key: "metered" | "seats" | "aixle_flow" | "estimate";
  label: string;
  // Swatch colour from the Chart Color System money lanes.
  swatch: string;
  plans: string | null;
  invoiced: number | null;
  accrued: number | null;
  aiUsage: number | null;
  // Signed % of AI usage vs invoiced; null when either side is missing.
  difference: number | null;
};

// Providers whose billing rows carry any of the lane's billing models, as display names.
function plansFor(providers: BillingProviderSlice[], keys: readonly string[]): string | null {
  const names = providers
    .filter((p) => p.billing_models?.some((m) => keys.includes(m)))
    .map((p) => humanizeToolName(p.provider));
  return names.length > 0 ? names.join(" · ") : null;
}

function sumKeys(byModel: Record<string, number>, keys: readonly string[]): number | null {
  const present = keys.filter((k) => byModel[k] != null);
  return present.length === 0 ? null : present.reduce((s, k) => s + (byModel[k] ?? 0), 0);
}

function Money({ value }: { value: number | null }) {
  return value == null ? <span className="text-muted-foreground">—</span> : <>{formatCost(value)}</>;
}

type BillingModelsCardProps = {
  summary: BillingSummary | undefined;
  providers?: BillingProviderSlice[];
};

// "Billing Models" — how this period's invoice is built, as a table (Figma Team frame,
// node 3139-9333). Invoiced/Accrued come from the per-lane ledger (provider-truth billed vs
// derived rows); AI usage is the token-rate estimate; the estimate row is the reference
// repricing of seat & pool tokens at list API rates — never billed.
export function BillingModelsCard({ summary, providers = [] }: BillingModelsCardProps) {
  const rows = useMemo<Row[]>(() => {
    const byModel = summary?.by_billing_model ?? {};
    const ledger = summary?.billing_model_ledger;

    const meteredInvoiced = ledger?.metered.invoiced_usd ?? sumKeys(byModel, LANE_KEYS.metered);
    const meteredAccrued = ledger?.metered.accrued_usd ?? null;
    const meteredUsage = summary?.usage_cost_usd ?? null;
    // Comparing AI usage to the invoice only means something once the invoice holds most of
    // the lane: while accrued (not yet invoiced) spend exceeds it, the % explodes (e.g. a
    // $0.0093 invoice vs $25.70 usage → +276202%), so the difference is dashed instead.
    const difference =
      meteredInvoiced != null &&
      meteredInvoiced > 0 &&
      meteredUsage != null &&
      (meteredAccrued ?? 0) <= meteredInvoiced
        ? ((meteredUsage - meteredInvoiced) / meteredInvoiced) * 100
        : null;

    // Aixle Flow is an AI-usage estimate, never part of the invoice (hidden when 0).
    const partnerUsd = summary?.partner_usage_cost_usd ?? 0;
    const flowRows: Row[] =
      partnerUsd > 0
        ? [
            {
              key: "aixle_flow",
              label: "Aixle Flow",
              swatch: "bg-chart-money-estimate",
              plans: null,
              invoiced: null,
              accrued: null,
              aiUsage: partnerUsd,
              difference: null,
            },
          ]
        : [];

    return [
      {
        key: "metered",
        label: "Metered",
        swatch: "bg-chart-money-billed",
        plans: plansFor(providers, LANE_KEYS.metered),
        invoiced: meteredInvoiced,
        accrued: meteredAccrued,
        aiUsage: meteredUsage,
        difference,
      },
      {
        key: "seats",
        label: "Seats",
        swatch: "bg-chart-money-seats",
        plans: plansFor(providers, LANE_KEYS.seats),
        invoiced: ledger?.fixed.invoiced_usd ?? sumKeys(byModel, LANE_KEYS.seats),
        accrued: ledger?.fixed.accrued_usd ?? null,
        aiUsage: null,
        difference: null,
      },
      ...flowRows,
      {
        key: "estimate",
        label: "AI usage estimate",
        swatch: "bg-chart-money-estimate",
        plans: "Seat & pool tokens repriced at API rates",
        invoiced: null,
        accrued: null,
        aiUsage: summary?.at_api_rates_usd ?? null,
        difference: null,
      },
    ];
  }, [summary, providers]);

  return (
    <Card>
      <CardHeader className="pb-3">
        <CardTitle className="type-h4">Billing Models</CardTitle>
        <CardDescription className="type-caption">How this period's invoice is built</CardDescription>
      </CardHeader>
      <CardContent>
        <Table>
          <TableHeader>
            <TableRow className="hover:bg-transparent">
              <TableHead>Billing model</TableHead>
              <TableHead>Plans</TableHead>
              <TableHead>Invoiced</TableHead>
              <TableHead>Accrued</TableHead>
              <TableHead>AI usage</TableHead>
              <TableHead>Difference</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((row) => (
              <TableRow key={row.key} className="hover:bg-transparent">
                <TableCell>
                  <span className="flex items-center gap-2 font-medium text-foreground">
                    <span aria-hidden className={cn("size-2.5 shrink-0 rounded-[2px]", row.swatch)} />
                    {row.label}
                  </span>
                </TableCell>
                <TableCell className="whitespace-normal text-muted-foreground">
                  {row.plans ?? "—"}
                </TableCell>
                <TableCell className="tabular-nums text-muted-foreground">
                  <Money value={row.invoiced} />
                </TableCell>
                <TableCell className="tabular-nums text-muted-foreground">
                  <Money value={row.accrued} />
                </TableCell>
                <TableCell className="tabular-nums text-muted-foreground">
                  <Money value={row.aiUsage} />
                </TableCell>
                <TableCell className="tabular-nums text-muted-foreground">
                  {row.difference == null ? "—" : formatDeltaPercent(row.difference)}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
        {(summary?.partner_usage_cost_usd ?? 0) > 0 && (
          <p className="mt-3 type-caption text-muted-foreground">
            Aixle Flow is an estimate and is not part of the invoice.
          </p>
        )}
      </CardContent>
    </Card>
  );
}
