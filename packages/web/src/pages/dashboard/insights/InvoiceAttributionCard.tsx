import { Info } from "lucide-react";
import { useMemo, useState } from "react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { TabNav } from "@/components/ui/tab-nav";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { formatCost, formatPercent, formatPercentage } from "@/lib/formatters";
import { cn } from "@/lib/utils";
import type { BillingSummary } from "@/lib/types";

type InvoiceAttributionCardProps = {
  summary: BillingSummary | undefined;
};

type Segment = {
  key: string;
  label: string;
  amount: number;
  color: string;
  dot: string;
  why: string;
  closes: string | null;
};

// "Billing attribution" — how the invoice breaks down by attribution signal. Every slice states
// WHY it lands there and WHAT closes it (FR-18, FR-21); the remainder is never dissolved into
// "other". Attributed spend splits into metered (allocated by token share) and seats (exact per
// holder). Pooled money the vendor gives no split for caps coverage: progress is measured against
// that ceiling, not 100%. Pooled is shown, never redistributed.
export function InvoiceAttributionCard({ summary }: InvoiceAttributionCardProps) {
  const [basis, setBasis] = useState<"person" | "project">("person");

  const segments = useMemo<Segment[]>(() => {
    const byModel = summary?.by_billing_model ?? {};
    const total = summary?.total_cost_usd ?? 0;

    if (basis === "project") {
      // Project view: usage rows carry a project_id; seat/pool/cloud are org-level and can't
      // split per project. no_project is usage with no project_id; org-level is the project
      // analog of pooled (structurally unsplittable).
      const noProject = summary?.no_project_cost_usd ?? 0;
      const orgLevel = summary?.org_level_cost_usd ?? 0;
      const attributed = Math.max(total - noProject - orgLevel, 0);

      return [
        {
          key: "metered",
          label: "Attributed · project",
          amount: attributed,
          color: "var(--color-chart-coverage-metered)",
          dot: "bg-chart-coverage-metered",
          why: "Metered usage tied to a project",
          closes: null,
        },
        {
          key: "pooled",
          label: "Org-level",
          amount: orgLevel,
          color: "var(--color-chart-coverage-pooled)",
          dot: "bg-chart-coverage-pooled",
          why: "Seats and pooled plans aren't tied to a project",
          closes: "Not splittable by project",
        },
        {
          key: "mappable",
          label: "No project",
          amount: noProject,
          color: "var(--color-chart-coverage-unattributed)",
          dot: "bg-chart-coverage-unattributed",
          why: "Usage with no project signal — OTEL not deployed on some sources",
          closes: "Roll out the OTEL config on the remaining sources",
        },
      ];
    }

    // Person view: the attribution-signal breakdown of the invoice.
    const buckets = summary?.unattributed_by_bucket;
    const pooled = buckets?.__Pooled__ ?? 0;
    const untrackedBucket = buckets?.__Untracked__ ?? 0;
    // Aixle Flow usage with no matched person is carved out of __Untracked__ so it reads
    // "Untracked" (US 45), never a bare "Unattributed"; the two segments still sum to the bucket.
    const flowUntracked = Math.min(summary?.untracked_partner_cost_usd ?? 0, untrackedBucket);
    const mappable = untrackedBucket - flowUntracked;
    const deleted = buckets?.__Deleted__ ?? 0;
    const attributed = Math.max(total - pooled - untrackedBucket - deleted, 0);
    // Seat fees are inherently attributed to the seat holder, exact. Metered is the rest of the
    // attributed spend (allocated to people by token share). seat can't exceed attributed.
    const seats = Math.min(byModel.seat ?? 0, attributed);
    const metered = Math.max(attributed - seats, 0);

    return [
      {
        key: "metered",
        label: "Attributed · metered",
        amount: metered,
        color: "var(--color-chart-coverage-metered)",
        dot: "bg-chart-coverage-metered",
        why: "Allocated by token share",
        closes: null,
      },
      {
        key: "seats",
        label: "Attributed · seats",
        amount: seats,
        color: "var(--color-chart-coverage-seats)",
        dot: "bg-chart-coverage-seats",
        why: "Seat fee goes to the seat holder, exact",
        closes: null,
      },
      {
        key: "pooled",
        label: "Pooled",
        amount: pooled,
        color: "var(--color-chart-coverage-pooled)",
        dot: "bg-chart-coverage-pooled",
        why: "Vendor gives no per-person split",
        closes: "Blocked at vendor",
      },
      {
        key: "mappable",
        label: "Unattributed",
        amount: mappable,
        color: "var(--color-chart-coverage-unattributed)",
        dot: "bg-chart-coverage-unattributed",
        why: "Person known from the API key, project unknown — OTEL not deployed on some sources",
        closes: "Roll out the OTEL config on the remaining sources",
      },
      ...(flowUntracked > 0
        ? [
            {
              key: "flow_untracked",
              label: "Untracked · Aixle Flow",
              amount: flowUntracked,
              color: "var(--color-chart-coverage-untracked)",
              dot: "bg-chart-coverage-untracked",
              why: "Aixle Flow usage with no matched person",
              closes: "Match the Flow user emails to members",
            },
          ]
        : []),
      {
        key: "deleted",
        label: "Untracked",
        amount: deleted,
        color: "var(--color-chart-coverage-untracked)",
        dot: "bg-chart-coverage-untracked",
        why: "Key deleted at vendor, owner unknown",
        closes: "Map the remaining API keys to members",
      },
    ];
  }, [summary, basis]);

  const total = segments.reduce((s, seg) => s + seg.amount, 0);
  const pooled = segments.find((s) => s.key === "pooled")?.amount ?? 0;
  const attributed = segments
    .filter((s) => s.key === "metered" || s.key === "seats")
    .reduce((s, seg) => s + seg.amount, 0);
  // Ceiling: the most that can ever be attributed, since pooled money can never be split.
  const ceiling = total > 0 ? 1 - pooled / total : null;
  const explained = total > 0 ? attributed / total : null;
  // Recoverable = the gap between the ceiling and what's explained today (mappable + deleted).
  const recoverablePts =
    ceiling != null && explained != null ? Math.max(0, ceiling - explained) * 100 : null;
  const coverage =
    basis === "person"
      ? summary?.coverage_by_person ?? summary?.coverage_ratio ?? explained
      : summary?.coverage_by_project ?? summary?.coverage_ratio ?? explained;

  return (
    <Card>
      <CardHeader className="flex flex-row items-start justify-between gap-4 pb-3">
        <div className="space-y-1">
          <CardTitle className="type-h4">Billing attribution</CardTitle>
          <CardDescription className="type-caption">
            {explained != null && summary
              ? `${formatPercentage(coverage ?? explained)} of ${formatCost(summary.total_cost_usd)} explained this period`
              : "How the invoice breaks down by signal"}
            {ceiling != null && ` — ceiling ${formatPercentage(ceiling)}`}
          </CardDescription>
        </div>
        <TabNav
          tabs={[
            { label: "By person", key: "person" },
            { label: "By project", key: "project" },
          ]}
          variant="default"
          activeTab={basis}
          onChange={(v) => setBasis(v as "person" | "project")}
        />
      </CardHeader>
      <CardContent className="space-y-5">
        <div
          className="flex h-3 w-full overflow-hidden rounded-full bg-muted"
          role="img"
          aria-label="Attribution segments"
        >
          {total > 0 &&
            segments.map((seg) => (
              <div
                key={seg.key}
                style={{ width: `${(seg.amount / total) * 100}%`, background: seg.color }}
                title={`${seg.label}: ${formatCost(seg.amount)}`}
              />
            ))}
        </div>

        <div
          className={cn(
            "grid gap-4 sm:grid-cols-2",
            segments.length <= 3 || segments.length > 5 ? "lg:grid-cols-3" : "lg:grid-cols-5",
          )}
        >
          {segments.map((seg) => (
            <div key={seg.key} className="space-y-1">
              <div className="flex items-center gap-2 type-caption text-muted-foreground">
                <span className={cn("size-1.5 rounded-full", seg.dot)} />
                {seg.label}
              </div>
              <div className="type-h4 tabular-nums text-foreground">
                {total > 0 ? formatPercentage(seg.amount / total) : "—"}
              </div>
              <div className="type-caption tabular-nums text-muted-foreground">
                {formatCost(seg.amount)}
              </div>
              <p className="type-caption text-muted-foreground">
                {seg.why}
                {seg.closes && (
                  <>
                    {" · "}
                    <span className="text-foreground">Closes it:</span> {seg.closes}
                  </>
                )}
              </p>
            </div>
          ))}
        </div>

        {ceiling != null && (
          <p className="border-t border-border pt-4 type-caption text-muted-foreground">
            <span className="font-medium text-foreground">Ceiling {formatPercentage(ceiling)}</span> —
            pooled vendor spend has no per-person or per-project split, so coverage can't close
            further with current sources.
            {recoverablePts != null && recoverablePts >= 0.5 && (
              <>
                {" "}
                {formatPercent(Math.round(recoverablePts), 0)} of spend recoverable in this view.
                <TooltipProvider>
                  <Tooltip>
                    <TooltipTrigger asChild>
                      <button
                        type="button"
                        aria-label="What does recoverable mean?"
                        className="ml-1 inline-flex align-middle text-muted-foreground hover:text-foreground"
                      >
                        <Info className="size-3.5" aria-hidden="true" />
                      </button>
                    </TooltipTrigger>
                    <TooltipContent className="max-w-xs">
                      The share of spend that can still be attributed once OTEL is rolled out and API
                      keys are mapped.
                    </TooltipContent>
                  </Tooltip>
                </TooltipProvider>
              </>
            )}
          </p>
        )}
      </CardContent>
    </Card>
  );
}
