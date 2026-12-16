import { useState, useCallback } from "react";
import { cn } from "@/lib/utils";
import { Download, X, ChevronLeft, ChevronRight, Shield } from "lucide-react";
import { useUnifiedAuditLogs, useExportUnifiedAuditLogs } from "@/hooks/useApi";
import type { UnifiedAuditLogFilters } from "@/hooks/useApi";
import type { UnifiedAuditLog } from "@/lib/types";
import { getAuditActionLabel } from "@/lib/audit-actions";
import { formatDateTime } from "@/lib/formatters";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import { Skeleton } from "@/components/ui/skeleton";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { AuditLogDrawer } from "./AuditLogDrawer";

interface UnifiedAuditTimelineTabProps {
  orgId: string;
}

type SeverityFilter = "all" | "info" | "warning" | "critical";
type OutcomeFilter = "all" | "success" | "failure";

export function UnifiedAuditTimelineTab({ orgId }: UnifiedAuditTimelineTabProps) {
  const [page, setPage] = useState(1);
  const [severityFilter, setSeverityFilter] = useState<SeverityFilter>("all");
  const [outcomeFilter, setOutcomeFilter] = useState<OutcomeFilter>("all");
  const [fromDate, setFromDate] = useState("");
  const [toDate, setToDate] = useState("");

  const [drawerOpen, setDrawerOpen] = useState(false);
  const [selectedLog, setSelectedLog] = useState<UnifiedAuditLog | null>(null);
  const [selectedIndex, setSelectedIndex] = useState(-1);

  const activeFilters: UnifiedAuditLogFilters = {
    page,
    per_page: 20,
    ...(severityFilter !== "all" ? { severity: severityFilter } : {}),
    ...(outcomeFilter !== "all" ? { outcome: outcomeFilter } : {}),
    ...(fromDate ? { from_date: fromDate } : {}),
    ...(toDate ? { to_date: toDate } : {}),
  };

  const { data, isLoading } = useUnifiedAuditLogs(orgId, activeFilters);
  const { exportLogs, isExporting } = useExportUnifiedAuditLogs(orgId);

  const logs = data?.data ?? [];
  const meta = data?.meta;

  const handleSeverityChange = useCallback((value: SeverityFilter) => {
    setSeverityFilter(value);
    setPage(1);
    setDrawerOpen(false);
  }, []);

  const handleOutcomeChange = useCallback((value: OutcomeFilter) => {
    setOutcomeFilter(value);
    setPage(1);
    setDrawerOpen(false);
  }, []);

  const handleFromChange = (value: string) => {
    setFromDate(value);
    setPage(1);
    setDrawerOpen(false);
  };

  const handleToChange = (value: string) => {
    setToDate(value);
    setPage(1);
    setDrawerOpen(false);
  };

  const clearFilters = () => {
    setSeverityFilter("all");
    setOutcomeFilter("all");
    setFromDate("");
    setToDate("");
    setPage(1);
    setDrawerOpen(false);
  };

  const hasActiveFilters =
    severityFilter !== "all" || outcomeFilter !== "all" || !!fromDate || !!toDate;

  const handleRowClick = (log: UnifiedAuditLog, index: number) => {
    setSelectedLog(log);
    setSelectedIndex(index);
    setDrawerOpen(true);
  };

  const handleNavigate = (direction: "prev" | "next") => {
    const next = direction === "prev" ? selectedIndex - 1 : selectedIndex + 1;
    if (next >= 0 && next < logs.length) {
      setSelectedIndex(next);
      setSelectedLog(logs[next]);
    }
  };

  const handleExport = () => {
    const exportFilters: Omit<UnifiedAuditLogFilters, "page" | "per_page"> = {
      ...(severityFilter !== "all" ? { severity: severityFilter } : {}),
      ...(outcomeFilter !== "all" ? { outcome: outcomeFilter } : {}),
      ...(fromDate ? { from_date: fromDate } : {}),
      ...(toDate ? { to_date: toDate } : {}),
    };
    void exportLogs(exportFilters);
  };

  return (
    <div className="space-y-4">
      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Filter By</CardTitle>
        </CardHeader>
        <CardContent>
          <div className="flex flex-wrap items-end gap-3">
            <div className="flex-1 min-w-36 space-y-1.5">
              <Label className="type-caption text-muted-foreground">Severity</Label>
              <Select value={severityFilter} onValueChange={(v) => handleSeverityChange(v as SeverityFilter)}>
                <SelectTrigger className="w-full">
                  <SelectValue placeholder="All" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="all">All</SelectItem>
                  <SelectItem value="info">Info</SelectItem>
                  <SelectItem value="warning">Warning</SelectItem>
                  <SelectItem value="critical">Critical</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="flex-1 min-w-36 space-y-1.5">
              <Label className="type-caption text-muted-foreground">Outcome</Label>
              <Select value={outcomeFilter} onValueChange={(v) => handleOutcomeChange(v as OutcomeFilter)}>
                <SelectTrigger className="w-full">
                  <SelectValue placeholder="All" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="all">All</SelectItem>
                  <SelectItem value="success">Success</SelectItem>
                  <SelectItem value="failure">Failure</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="flex-1 min-w-36 space-y-1.5">
              <Label htmlFor="unified-from-date" className="type-caption text-muted-foreground">From</Label>
              <Input
                id="unified-from-date"
                type="date"
                value={fromDate}
                onChange={(e) => handleFromChange(e.target.value)}
              />
            </div>
            <div className="flex-1 min-w-36 space-y-1.5">
              <Label htmlFor="unified-to-date" className="type-caption text-muted-foreground">To</Label>
              <Input
                id="unified-to-date"
                type="date"
                value={toDate}
                onChange={(e) => handleToChange(e.target.value)}
              />
            </div>
            <div className="flex items-end gap-2">
              <Button
                onClick={handleExport}
                disabled={isExporting}
              >
                <Download className="mr-2 size-4" />
                {isExporting ? "Exporting…" : "Export CSV"}
              </Button>
              {hasActiveFilters && (
                <Button variant="ghost" onClick={clearFilters}>
                  <X className="mr-1 size-3" />
                  Clear
                </Button>
              )}
            </div>
          </div>
        </CardContent>
      </Card>

      {meta?.truncated && (
        <p className="text-xs text-warning dark:text-warning">
          Results capped at 1,000 entries per source. Apply date or scope filters to narrow results.
        </p>
      )}

      <Card className="border-0 shadow-none">
        <CardContent className="p-0">
          {isLoading ? (
            <div className="space-y-2 p-4">
              {Array.from({ length: 5 }).map((_, i) => (
                <Skeleton key={i} className="h-10 w-full" />
              ))}
            </div>
          ) : logs.length === 0 ? (
            <div className="flex flex-col items-center justify-center py-12 text-center">
              <Shield className="mb-3 size-10 text-muted-foreground" />
              <p className="text-sm text-muted-foreground">No audit log entries found</p>
            </div>
          ) : (
            <Table>
              <TableHeader>
                <TableRow className="border-b border-border/50 bg-muted/80">
                  <TableHead className="type-caption font-medium text-muted-foreground">Date</TableHead>
                  <TableHead className="type-caption font-medium text-muted-foreground">Scope</TableHead>
                  <TableHead className="type-caption font-medium text-muted-foreground">Actor</TableHead>
                  <TableHead className="type-caption font-medium text-muted-foreground">Action</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {logs.map((log, index) => (
                  <TableRow
                    key={log.id}
                    className="cursor-pointer hover:bg-muted/50"
                    onClick={() => handleRowClick(log, index)}
                  >
                    <TableCell className="whitespace-nowrap text-xs text-muted-foreground">
                      {formatDateTime(log.createdAt)}
                    </TableCell>
                    <TableCell>
                      <Badge variant="outline" className="font-mono text-xs capitalize">
                        {log.scope}
                      </Badge>
                    </TableCell>
                    <TableCell className="text-sm">
                      {log.actor ? (
                        <span>{log.actor.name || log.actor.email}</span>
                      ) : (
                        <span className="type-caption text-muted-foreground">System</span>
                      )}
                    </TableCell>
                    <TableCell>
                      <Badge
                        variant="outline"
                        className={cn("font-mono text-xs", log.action.startsWith("impersonation") ? "border-warning/40 bg-warning/10 text-warning" : "text-muted-foreground")}
                      >
                        {getAuditActionLabel(log.action, log.scope)}
                      </Badge>
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>

      {meta && meta.total_pages > 1 && (
        <div className="flex items-center justify-between">
          <p className="text-sm text-muted-foreground">
            Page {meta.current_page} of {meta.total_pages} ({meta.total_count} entries)
          </p>
          <div className="flex gap-2">
            <Button
              size="sm"
              variant="outline"
              disabled={page <= 1}
              onClick={() => setPage((p) => p - 1)}
            >
              <ChevronLeft className="size-4" />
              Previous
            </Button>
            <Button
              size="sm"
              variant="outline"
              disabled={page >= meta.total_pages}
              onClick={() => setPage((p) => p + 1)}
            >
              Next
              <ChevronRight className="size-4" />
            </Button>
          </div>
        </div>
      )}

      <AuditLogDrawer
        log={selectedLog}
        open={drawerOpen}
        onOpenChange={setDrawerOpen}
        onNavigate={handleNavigate}
        hasPrev={selectedIndex > 0}
        hasNext={selectedIndex < logs.length - 1}
      />
    </div>
  );
}
