import { useMemo, useState } from "react";
import { ChevronDown, ChevronUp } from "lucide-react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { ErrorState } from "@/components/ui/error-state";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { TopToolsChart } from "@/components/dashboard/TopToolsChart";
import type { ToolUsageData } from "@/components/dashboard/TopToolsChart";
import { humanizeToolName } from "@/lib/utils";
import { getModelDisplayName } from "@/lib/model-names";
import { formatCost, formatPercentage, formatSignedPercent, formatTokens } from "@/lib/formatters";
import type { BillingModelSlice, BillingProviderSlice } from "@/lib/types";

type ActiveTool = {
  tool_name: string;
  total_events: number;
  total_cost_usd: number;
  active_users: number;
};

type UsageByToolCardProps = {
  // Event-side activity (tool_events): drives the chart shape only. NOT a money source.
  tools: ActiveTool[];
  // Billing truth (billing_line_items grouped by provider): the only valid source for money,
  // tokens, and the billing model on this page.
  providers: BillingProviderSlice[];
  // Billing truth grouped by model, for the "by model" view.
  models?: BillingModelSlice[];
  // "tool" (default) shows the Spend-by-tool table; "model" shows Spend-by-model.
  groupBy?: "tool" | "model";
  periodDesc?: string;
  // The full-screen Usage Breakdown page renders its own grouped bars above this card, so it
  // suppresses the built-in Top Tools chart and keeps only the Spend table.
  showChart?: boolean;
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
};

// The provider's billing model from the billing_models on its rows: seat/pool are fixed plans,
// otherwise metered. This is the only model the billing row can assert (the event stream can't).
function providerModel(billingModels: string[] | undefined): string {
  if (billingModels?.includes("seat")) return "Seat";
  if (billingModels?.includes("pool")) return "Pool";
  return "Metered";
}

const billedOf = (p: BillingProviderSlice) => p.billed_cost_usd ?? p.cost_usd;
const billedOfModel = (m: BillingModelSlice) => m.billed_cost_usd ?? m.cost_usd;
const tokensOf = (r: { tokens_in?: number; tokens_out?: number }) => (r.tokens_in ?? 0) + (r.tokens_out ?? 0);

function Dash() {
  return <span className="text-muted-foreground">—</span>;
}

type TableState = { isLoading?: boolean; isError?: boolean; onRetry?: () => void };

// Loading / error rows shared by both spend tables; null when the rows should render.
function StateRow({ colSpan, isLoading, isError, onRetry }: TableState & { colSpan: number }) {
  if (isError) {
    return (
      <TableRow>
        <TableCell colSpan={colSpan}>
          <ErrorState compact title="Could not load spend" description="Something went wrong fetching billing data." onRetry={onRetry} />
        </TableCell>
      </TableRow>
    );
  }
  if (isLoading) {
    return (
      <>
        {Array.from({ length: 3 }).map((_, i) => (
          <TableRow key={i}>
            <TableCell colSpan={colSpan}>
              <Skeleton className="h-5 w-full" />
            </TableCell>
          </TableRow>
        ))}
      </>
    );
  }
  return null;
}

// Figma Usage Breakdown › "Spend by tool": billing truth grouped by provider. Event counts are
// absent on purpose — they're a different plane and would invite reading a per-event cost
// billing never states.
function SpendByToolTable({
  providers,
  periodDesc,
  ...state
}: { providers: BillingProviderSlice[]; periodDesc?: string } & TableState) {
  const totalBilled = useMemo(() => providers.reduce((s, p) => s + billedOf(p), 0), [providers]);
  const rows = useMemo(() => [...providers].sort((a, b) => billedOf(b) - billedOf(a)), [providers]);

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="type-h4">Spend by tool</CardTitle>
        <CardDescription className="type-caption">
          Billed by the provider{periodDesc ? ` — ${periodDesc}` : " this period"}. The chart above counts
          events; money and billing model come from the invoice, not the event stream.
        </CardDescription>
      </CardHeader>
      <CardContent>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Provider</TableHead>
              <TableHead>Tokens</TableHead>
              <TableHead>Share of spend</TableHead>
              <TableHead>Cost this period</TableHead>
              <TableHead>AI Usage</TableHead>
              <TableHead>Billing model</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {state.isLoading || state.isError ? (
              <StateRow colSpan={6} {...state} />
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={6} className="text-center text-muted-foreground">
                  No provider spend this period
                </TableCell>
              </TableRow>
            ) : (
              rows.map((p) => {
                const tokens = tokensOf(p);
                const billed = billedOf(p);
                return (
                  <TableRow key={p.provider}>
                    <TableCell className="font-medium">{humanizeToolName(p.provider)}</TableCell>
                    <TableCell className="tabular-nums">{tokens > 0 ? formatTokens(tokens) : <Dash />}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {totalBilled > 0 ? formatPercentage(billed / totalBilled) : "—"}
                    </TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">{formatCost(billed)}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {p.usage_cost_usd != null ? formatCost(p.usage_cost_usd) : "—"}
                    </TableCell>
                    <TableCell className="text-muted-foreground">{providerModel(p.billing_models)}</TableCell>
                  </TableRow>
                );
              })
            )}
          </TableBody>
        </Table>
      </CardContent>
    </Card>
  );
}

// Figma Usage Breakdown › "Spend by Model": Billed (sortable) vs the AI-usage estimate per model.
// Difference = (AI usage − billed) / billed, same convention as the Billing Models card. Seats
// and pools bill per plan, not per model, so these rows are effectively the metered lane.
function SpendByModelTable({ models, ...state }: { models: BillingModelSlice[] } & TableState) {
  const [desc, setDesc] = useState(true);
  const rows = useMemo(
    () => [...models].sort((a, b) => (desc ? billedOfModel(b) - billedOfModel(a) : billedOfModel(a) - billedOfModel(b))),
    [models, desc]
  );
  const SortIcon = desc ? ChevronDown : ChevronUp;

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="type-h4">Spend by Model</CardTitle>
        <CardDescription className="type-caption">Billed vs AI usage · metered lane only</CardDescription>
      </CardHeader>
      <CardContent>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Model</TableHead>
              <TableHead aria-sort={desc ? "descending" : "ascending"}>
                <button
                  type="button"
                  onClick={() => setDesc((d) => !d)}
                  className="inline-flex items-center gap-1 hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring rounded"
                >
                  Billed
                  <SortIcon className="size-3" aria-hidden />
                </button>
              </TableHead>
              <TableHead>Tokens</TableHead>
              <TableHead>AI Usage</TableHead>
              <TableHead>Difference</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {state.isLoading || state.isError ? (
              <StateRow colSpan={5} {...state} />
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={5} className="text-center text-muted-foreground">
                  No model spend this period
                </TableCell>
              </TableRow>
            ) : (
              rows.map((m) => {
                const tokens = tokensOf(m);
                const billed = billedOfModel(m);
                const usage = m.usage_cost_usd;
                const diff = usage != null && billed > 0 ? ((usage - billed) / billed) * 100 : null;
                return (
                  <TableRow key={m.model}>
                    <TableCell className="font-medium" title={m.model}>
                      {getModelDisplayName(m.model)}
                    </TableCell>
                    <TableCell className="tabular-nums font-medium">{formatCost(billed)}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {tokens > 0 ? formatTokens(tokens) : "—"}
                    </TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {usage != null ? formatCost(usage) : "—"}
                    </TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {diff != null ? formatSignedPercent(diff) : "—"}
                    </TableCell>
                  </TableRow>
                );
              })
            )}
          </TableBody>
        </Table>
      </CardContent>
      <p className="border-t px-6 pt-4 type-caption text-muted-foreground">
        Difference compares token estimates with billed spend. Fixed plans are excluded from this calibration.
      </p>
    </Card>
  );
}

export function UsageByToolCard({
  tools,
  providers,
  models = [],
  groupBy = "tool",
  periodDesc,
  showChart = true,
  isLoading,
  isError,
  onRetry,
}: UsageByToolCardProps) {
  const chartData: ToolUsageData[] = useMemo(
    () =>
      tools.map((t) => ({
        tool_name: t.tool_name,
        event_count: t.total_events,
        total_cost: t.total_cost_usd,
      })),
    [tools]
  );

  return (
    <div className="space-y-4" data-testid="usage-by-tool-card">
      {showChart && (
        <TopToolsChart
          data={chartData}
          periodDesc={periodDesc}
          isLoading={isLoading}
          isError={isError}
          onRetry={onRetry}
        />
      )}
      {groupBy === "model" ? (
        <SpendByModelTable models={models} isLoading={isLoading} isError={isError} onRetry={onRetry} />
      ) : (
        <SpendByToolTable
          providers={providers}
          periodDesc={periodDesc}
          isLoading={isLoading}
          isError={isError}
          onRetry={onRetry}
        />
      )}
    </div>
  );
}
