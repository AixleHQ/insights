import { useNavigate } from "react-router-dom";
import { Card, CardAction, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { ErrorState } from "@/components/ui/error-state";
import { Skeleton } from "@/components/ui/skeleton";
import { humanizeToolName, cn } from "@/lib/utils";
import { formatCount, formatPercentage } from "@/lib/formatters";
import { AppRoutes } from "@/lib/routes";
import type { RiskAlertRow } from "@/hooks/useApi";

type RiskActivityTableProps = {
  rows: RiskAlertRow[];
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
};

// Prompt-content status per tool. "off" is an org-wide statement (a single global capture
// flag, not a per-tool setting) — surfaced honestly rather than implying a per-tool toggle.
const CONTENT_LABEL: Record<NonNullable<RiskAlertRow["promptContent"]>, string> = {
  captured: "captured",
  none: "vendor gives none",
  off: "turned off by owner",
  // Aixle Flow events never carry prompt content, whatever the org capture flag says.
  not_collected: "not collected",
};

// Coloured status pill: green when we actually scanned content, amber when the owner turned
// capture off, rose when the vendor exposes none. Colour mirrors the prototype and encodes
// why a row does (or does not) contribute to the alert denominator.
// Chart Color System status roles (Figma Team view): captured = success, vendor gives none =
// error, turned off by owner = warning. The pill text always names the state (never color alone).
const CONTENT_TONE: Record<NonNullable<RiskAlertRow["promptContent"]>, string> = {
  captured: "bg-chart-status-success/15 text-chart-status-success",
  none: "bg-chart-status-error/15 text-chart-status-error",
  off: "bg-chart-status-warning/15 text-chart-status-warning",
  // A known structural gap, not a warning or an error: neutral.
  not_collected: "bg-muted text-muted-foreground",
};

const FLOW_SOURCE = "aixle_flow";
const flowSuffix = " · Aixle Flow";

// "Risk Alerts" — secret/PII detection runs only on captured prompt content. Events that
// are never scanned (vendor exposes none, or capture is off) show as gaps here instead of
// being folded into the alert total, so the alert count keeps an honest denominator.
export function RiskActivityTable({ rows, isLoading, isError, onRetry }: RiskActivityTableProps) {
  const navigate = useNavigate();

  const scanned = rows.reduce((s, r) => s + (r.scanned ?? 0), 0);
  const totalEvents = rows.reduce((s, r) => s + (r.totalEvents ?? r.eventCount ?? 0), 0);
  const coverage = totalEvents > 0 ? scanned / totalEvents : null;

  const rowLabel = (row: RiskAlertRow) =>
    `${humanizeToolName(row.toolName)}${row.source === FLOW_SOURCE ? flowSuffix : ""}`;

  const handleRowClick = (toolName: string) => {
    navigate(`${AppRoutes.events.root}?tool_name=${encodeURIComponent(toolName)}&risk_level=not_none`);
  };

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="type-h4">Risk Alerts</CardTitle>
        <CardDescription className="type-caption">
          Secret and PII detection runs on captured prompt content only.
        </CardDescription>
        {coverage != null && (
          <CardAction>
            <span className="inline-flex items-center gap-1.5 rounded-full bg-muted px-2 py-0.5 text-caption font-medium text-muted-foreground">
              Detection covers {formatPercentage(coverage)} of events
            </span>
          </CardAction>
        )}
      </CardHeader>
      <CardContent className="px-6 pb-2 pt-0">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Tool</TableHead>
              <TableHead>Events</TableHead>
              <TableHead>Scanned</TableHead>
              <TableHead>Alerts</TableHead>
              <TableHead>Prompt content</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isError ? (
              <TableRow>
                <TableCell colSpan={5} className="h-24">
                  <ErrorState
                    compact
                    title="Could not load risk activity"
                    description="Something went wrong fetching the data."
                    onRetry={onRetry}
                  />
                </TableCell>
              </TableRow>
            ) : isLoading ? (
              Array.from({ length: 3 }).map((_, i) => (
                <TableRow key={i}>
                  {Array.from({ length: 5 }).map((_, j) => (
                    <TableCell key={j}><Skeleton className="h-4 w-16" /></TableCell>
                  ))}
                </TableRow>
              ))
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={5} className="h-24 text-center text-muted-foreground">
                  No events in this period
                </TableCell>
              </TableRow>
            ) : (
              rows.map((row) => {
                const alerts = row.alertCount ?? row.eventCount;
                const scanned = row.scanned ?? 0;
                const total = row.totalEvents ?? row.eventCount;
                const status = row.promptContent ?? "off";
                const isFlow = row.source === FLOW_SOURCE;
                // Only rows with alerts link to events: the risk filter would open an empty list otherwise.
                const clickable = alerts > 0;
                return (
                  <TableRow
                    key={`${row.toolName}:${row.source ?? "native"}`}
                    className={clickable ? "cursor-pointer hover:bg-muted/50" : undefined}
                    onClick={clickable ? () => handleRowClick(row.toolName) : undefined}
                  >
                    <TableCell className="whitespace-normal font-medium">{rowLabel(row)}</TableCell>
                    <TableCell className="tabular-nums">{formatCount(total)}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {scanned > 0 ? formatCount(scanned) : "—"}
                    </TableCell>
                    <TableCell className="tabular-nums">
                      {scanned > 0 || isFlow ? formatCount(alerts) : "—"}
                    </TableCell>
                    <TableCell>
                      <span
                        className={cn(
                          "inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-caption font-medium",
                          CONTENT_TONE[status]
                        )}
                      >
                        {CONTENT_LABEL[status]}
                      </span>
                    </TableCell>
                  </TableRow>
                );
              })
            )}
          </TableBody>
        </Table>
        {!isLoading && !isError && rows.length > 0 && (
          <p className="py-3 type-caption text-muted-foreground">
            Alerts get a denominator: events that are never scanned (vendor exposes no content, or
            capture was turned off by the owner) show as gaps here instead of being folded into the
            total.
          </p>
        )}
      </CardContent>
    </Card>
  );
}
