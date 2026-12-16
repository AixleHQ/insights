import { Sparkles, Wrench, Lightbulb, type LucideIcon } from "lucide-react";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Progress } from "@/components/ui/progress";
import { Skeleton } from "@/components/ui/skeleton";
import { ErrorState } from "@/components/ui/error-state";
import { usePromptInsights, type PromptInsightsCallout } from "@/hooks/useApi";
import { formatScoreValue } from "@/lib/formatters";
import { humanizeToolName } from "@/lib/utils";

interface Props {
  orgId: string;
  userId: string;
  period: string;
  projectId?: string;
}

const CALLOUT_ICONS: Record<PromptInsightsCallout["type"], LucideIcon> = {
  strength: Sparkles,
  tool: Wrench,
  opportunity: Lightbulb,
};

const DIMENSIONS = [
  { key: "structure" as const, label: "Structure" },
  { key: "context" as const, label: "Context" },
  { key: "specificity" as const, label: "Specificity" },
];

function formatCalloutText(callout: PromptInsightsCallout): string {
  if (callout.type !== "tool") return callout.text;
  const [slug, rest] = callout.text.split(" · ");
  const name = humanizeToolName(slug);
  return rest ? `${name} · ${rest}` : name;
}

export function PromptInsightsSection({ orgId, userId, period, projectId }: Props) {
  const { data, isLoading, isError, refetch } = usePromptInsights(orgId, userId, period, projectId);

  return (
    <Card className="gap-4">
      <CardHeader className="pb-0">
        <CardTitle className="type-body-lg font-medium">Prompt Insights</CardTitle>
      </CardHeader>
      <CardContent>
        {isLoading ? (
          <div className="space-y-3">
            <Skeleton className="h-10 w-32" />
            <Skeleton className="h-4 w-full" />
            <Skeleton className="h-4 w-full" />
            <Skeleton className="h-4 w-full" />
          </div>
        ) : isError ? (
          <ErrorState
            compact
            title="Could not load insights"
            description="Something went wrong fetching prompt insights."
            onRetry={() => refetch()}
          />
        ) : !data || data.callouts.length === 0 ? (
          <p className="text-sm text-muted-foreground text-center py-4">
            Not enough data yet. Keep using your AI tools and check back soon.
          </p>
        ) : (
          <div className="space-y-5">
            {/* Score sits above the two-column row (Figma: title → score → Structure | Top Strength) */}
            <div className="flex items-baseline gap-2">
              <span className="font-mono-display text-4xl font-bold tracking-tight">
                {formatScoreValue(data.score)}
              </span>
              <span className="type-body text-muted-foreground">/10</span>
            </div>

            <div className="grid grid-cols-1 items-start gap-6 md:grid-cols-2 md:gap-x-0">
              {/* Left: dimension bars */}
              <div className="space-y-5 md:pr-6 md:border-r md:border-border">
                {DIMENSIONS.map(({ key, label }) => {
                  const value = data.dimensions[key];
                  return (
                    <div key={key} className="space-y-2">
                      <div className="flex justify-between">
                        <span className="type-body text-muted-foreground">{label}</span>
                        <span className="type-body font-medium tabular-nums">{formatScoreValue(value)}</span>
                      </div>
                      <Progress
                        value={value * 10}
                        className="h-2.5"
                        aria-label={`${label} score ${formatScoreValue(value)} out of 10`}
                      />
                    </div>
                  );
                })}
              </div>

              {/* Right: callout items */}
              <div className="space-y-6 md:pl-6">
                {data.callouts.map((callout) => {
                  const Icon = CALLOUT_ICONS[callout.type];
                  return (
                    <div key={callout.type} className="flex items-start gap-3">
                      <Icon className="size-5 shrink-0 mt-0.5 text-muted-foreground" />
                      <div>
                        <p className="type-body text-muted-foreground">{callout.label}</p>
                        <p className="type-body font-medium">{formatCalloutText(callout)}</p>
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          </div>
        )}
      </CardContent>
    </Card>
  );
}
