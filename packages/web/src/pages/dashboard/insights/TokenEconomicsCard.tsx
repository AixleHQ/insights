import { useMemo } from "react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { formatCost, formatPercent, formatPercentage, formatTokens } from "@/lib/formatters";
import type { BillingSummary } from "@/lib/types";

type TokenEconomicsCardProps = {
  summary: BillingSummary | undefined;
};

type TokenKey = keyof NonNullable<BillingSummary["by_token_type"]>;

// Figma Team frame: four bars, label above, "tokens · share" on the right. Chart Color System token
// economics: input blue, cache read green, cache write yellow, output gray. Both cache-write TTLs
// fold into one Cache write bar (the frame has one); "Other" appears only when it carries tokens,
// so nothing the backend counted is hidden.
const TOKEN_TYPE_ROWS: { id: string; keys: TokenKey[]; label: string; color: string; optional?: boolean }[] = [
  { id: "input", keys: ["input_uncached"], label: "Input (uncached)", color: "var(--color-chart-token-input)" },
  { id: "cache-read", keys: ["cache_read"], label: "Cache read", color: "var(--color-chart-token-cache-read)" },
  {
    id: "cache-write",
    keys: ["cache_write_5m", "cache_write_1h"],
    label: "Cache write",
    color: "var(--color-chart-token-cache-write)",
  },
  { id: "output", keys: ["output"], label: "Output", color: "var(--color-chart-token-output)" },
  { id: "other", keys: ["other"], label: "Other", color: "var(--color-muted-foreground)", optional: true },
];

// "Token economics" — the quotient of two independent sources: tokens live only in the
// runtime, money only in the invoice, and blended $/Mtok exists in neither alone. It is what
// catches a vendor price change before the monthly report does. Computed on the metered lane
// only (backend already does this); dividing a subscription by tokens is a meaningless figure.
export function TokenEconomicsCard({ summary }: TokenEconomicsCardProps) {
  const byType = summary?.by_token_type;

  const rows = useMemo(() => {
    if (!byType) return [];
    const withValues = TOKEN_TYPE_ROWS.map((r) => ({
      ...r,
      value: r.keys.reduce((s, k) => s + (byType[k] ?? 0), 0),
    })).filter((r) => !r.optional || r.value > 0);
    const total = withValues.reduce((s, r) => s + r.value, 0);
    return withValues.map((r) => ({ ...r, share: total > 0 ? (r.value / total) * 100 : 0 }));
  }, [byType]);

  const blended = summary?.blended_cost_per_mtok;
  const metrics = [
    { label: "$ per 1M tokens", value: blended != null ? formatCost(blended) : "—" },
    {
      label: "Cache hit rate",
      value: summary?.cache_hit_rate != null ? formatPercentage(summary.cache_hit_rate) : "—",
    },
    {
      label: "Premium model share",
      value: summary?.premium_pct != null ? formatPercent(summary.premium_pct) : "—",
    },
  ];

  const hasUnknownRate = metrics.some((m) => m.value === "—");

  return (
    <Card>
      <CardHeader className="border-b pb-4">
        <CardTitle className="type-h4">Token economics</CardTitle>
        <CardDescription className="type-caption">
          {blended != null ? `Blended rate ${formatCost(blended)}/Mtok · ` : "Blended rate from the invoice · "}
          metered lane only
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-5">
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
          {metrics.map((m) => (
            <div key={m.label} className="rounded-lg border bg-muted/40 p-4">
              <div className="font-mono type-caption uppercase tracking-wide text-muted-foreground">{m.label}</div>
              <div className="mt-2 type-h3">{m.value}</div>
            </div>
          ))}
        </div>

        {hasUnknownRate && (summary?.partner_usage_cost_usd ?? 0) > 0 && (
          <p className="type-caption text-muted-foreground">
            Rates use events with known token counts only. Aixle Flow events without token counts are excluded.
          </p>
        )}

        {rows.length > 0 && (
          <ul className="space-y-4">
            {rows.map((r) => (
              <li key={r.id} className="space-y-1.5">
                <div className="flex items-baseline justify-between gap-3 type-caption">
                  <span>{r.label}</span>
                  <span className="text-muted-foreground tabular-nums">
                    {formatTokens(r.value)} · {formatPercent(r.share)}
                  </span>
                </div>
                <span className="block h-1 overflow-hidden rounded-full bg-muted">
                  <span className="block h-full rounded-full" style={{ width: `${r.share}%`, background: r.color }} />
                </span>
              </li>
            ))}
          </ul>
        )}
      </CardContent>
    </Card>
  );
}
