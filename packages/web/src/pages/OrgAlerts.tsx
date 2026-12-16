import React, { useMemo, useState } from "react";
import { Link, useLocation } from "react-router-dom";
import {
  Bell,
  ChevronDown,
  ChevronUp,
  Command,
  ExternalLink,
  FolderOpen,
  MoreHorizontal,
  Search,
  X,
  TriangleAlert,
  UserRound,
} from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useAlerts } from "@/hooks/useApi";
import { buildDemoAlerts, readAlertDemoMode } from "@/lib/alertsDemo";
import { config } from "@/lib/config";
import { type Alert, type AlertSeverity } from "@/lib/types";
import { formatDateTime } from "@/lib/formatters";
import { Button } from "@/components/ui/button";
import {
  Sheet,
  SheetClose,
  SheetContent,
  SheetDescription,
  SheetTitle,
} from "@/components/ui/sheet";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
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
import { cn } from "@/lib/utils";
import { AppRoutes } from "@/lib/routes";
import { EmptyState } from "@/components/ui/empty-state";

const severityStyle: Record<AlertSeverity, { text: string; border: string }> = {
  critical: { text: "text-risk-critical", border: "border-risk-critical/40" },
  error:    { text: "text-risk-high",     border: "border-risk-high/40" },
  warning:  { text: "text-risk-medium",   border: "border-risk-medium/40" },
  info:     { text: "text-risk-low",      border: "border-risk-low/40" },
};

function SeverityBadge({ severity }: { severity: AlertSeverity }) {
  const { text, border } = severityStyle[severity];
  return (
    <span className={cn("inline-flex items-center rounded-lg border bg-muted/50 px-2.5 py-1 text-sm font-medium capitalize", text, border)}>
      {severity}
    </span>
  );
}

function NotificationBadge({ status }: { status: Alert["notification_status"] }) {
  if (status === "sent") {
    return (
      <span className="inline-flex items-center rounded-lg border border-success/40 bg-muted/50 px-2.5 py-1 text-sm font-medium text-success">
        Sent
      </span>
    );
  }
  if (status === "failed") {
    return (
      <span className="inline-flex items-center rounded-lg border border-risk-critical/40 bg-muted/50 px-2.5 py-1 text-sm font-medium text-risk-critical">
        Failed
      </span>
    );
  }
  if (status === "pending") {
    return (
      <span className="inline-flex items-center rounded-lg border border-muted-foreground/20 bg-muted/50 px-2.5 py-1 text-sm font-medium text-muted-foreground">
        Pending
      </span>
    );
  }
  return <span className="text-muted-foreground">—</span>;
}

function IconBox({ children }: { children: React.ReactNode }) {
  return (
    <div className="flex size-10 shrink-0 items-center justify-center rounded-lg bg-muted">
      {children}
    </div>
  );
}

function AlertDetailDialog({ alert, onClose }: { alert: Alert | null; onClose: () => void }) {
  return (
    <Sheet modal={false} open={!!alert} onOpenChange={(open) => !open && onClose()}>
      <SheetContent
        side="right"
        showCloseButton={false}
        showOverlay={false}
        className="flex w-full flex-col gap-0 overflow-y-auto p-0 sm:max-w-xl bg-card"
      >
        {alert && (
          <>
            {/* Header */}
            <div className="border-b px-6 pb-4 pt-6">
              <div className="mb-1 flex items-start justify-between">
                <SheetTitle className="text-lg font-semibold leading-snug">
                  {alert.title}
                </SheetTitle>
                <div className="flex shrink-0 items-center gap-1 pl-4">
                  <Button variant="ghost" size="icon" aria-label="More options" className="size-8 text-muted-foreground">
                    <MoreHorizontal className="size-4" aria-hidden="true" />
                  </Button>
                  <SheetClose asChild>
                    <Button variant="ghost" size="icon" aria-label="Close" className="size-8 text-muted-foreground">
                      <X className="size-4" aria-hidden="true" />
                    </Button>
                  </SheetClose>
                </div>
              </div>
              <p className="text-sm text-muted-foreground">{formatDateTime(alert.created_at)}</p>
              <SheetDescription className="sr-only">Alert detail for {alert.title}</SheetDescription>
            </div>

            {/* Body */}
            <div className="flex-1 space-y-3 overflow-y-auto px-6 py-5">
              {/* Info grid */}
              <div className="grid grid-cols-2 gap-x-4 gap-y-5 rounded-lg border bg-muted/40 p-4">
                <div className="flex items-start gap-3">
                  <IconBox><UserRound aria-hidden="true" className="size-5 text-muted-foreground" /></IconBox>
                  <div>
                    <p className="text-xs text-muted-foreground">Triggered by</p>
                    <p className="mt-0.5 font-mono text-sm font-medium">{alert.triggered_by ?? "—"}</p>
                  </div>
                </div>
                <div className="flex items-start gap-3">
                  <IconBox><FolderOpen aria-hidden="true" className="size-5 text-muted-foreground" /></IconBox>
                  <div>
                    <p className="text-xs text-muted-foreground">Project</p>
                    <p className="mt-0.5 font-mono text-sm font-medium">
                      {alert.project_id ? (
                        <Link
                          to={AppRoutes.projects.detail(alert.project_id)}
                          className="hover:underline hover:text-foreground"
                          onClick={onClose}
                        >
                          {alert.project_name ?? "—"}
                        </Link>
                      ) : (
                        alert.project_name ?? "—"
                      )}
                    </p>
                  </div>
                </div>
                <div className="flex items-start gap-3">
                  <IconBox><Bell aria-hidden="true" className="size-5 text-muted-foreground" /></IconBox>
                  <div>
                    <p className="text-xs text-muted-foreground">Notification</p>
                    <div className="mt-1.5">
                      <NotificationBadge status={alert.notification_status} />
                    </div>
                  </div>
                </div>
                <div className="flex items-start gap-3">
                  <IconBox><TriangleAlert aria-hidden="true" className="size-5 text-muted-foreground" /></IconBox>
                  <div>
                    <p className="text-xs text-muted-foreground">Severity</p>
                    <div className="mt-1.5">
                      <SeverityBadge severity={alert.severity} />
                    </div>
                  </div>
                </div>
              </div>

              {/* Details */}
              <div className="rounded-lg border bg-muted/40 p-4 space-y-2">
                <p className="text-sm font-medium">Details</p>
                <p className="text-sm text-muted-foreground leading-relaxed">{alert.message}</p>
              </div>
            </div>

            {/* Footer */}
            {alert.event_id && (
              <div className="border-t px-6 py-4">
                <Button variant="outline" size="sm" asChild>
                  <Link to={AppRoutes.events.detail(alert.event_id)} onClick={onClose}>
                    <ExternalLink className="size-3.5" />
                    View triggering event
                  </Link>
                </Button>
              </div>
            )}
          </>
        )}
      </SheetContent>
    </Sheet>
  );
}

type SortColumn = "title" | "severity" | "triggered_by" | "project_name";
type SortDir = "asc" | "desc";

const severityOrder: Record<AlertSeverity, number> = {
  critical: 0, error: 1, warning: 2, info: 3,
};

function sortAlerts(alerts: Alert[], sort: { col: SortColumn; dir: SortDir } | null): Alert[] {
  if (!sort) return alerts;
  return [...alerts].sort((a, b) => {
    let cmp = 0;
    if (sort.col === "severity") {
      cmp = severityOrder[a.severity] - severityOrder[b.severity];
    } else {
      const av = (a[sort.col] ?? "").toLowerCase();
      const bv = (b[sort.col] ?? "").toLowerCase();
      cmp = av < bv ? -1 : av > bv ? 1 : 0;
    }
    return sort.dir === "asc" ? cmp : -cmp;
  });
}

function SortIcon({ col, sort }: { col: SortColumn; sort: { col: SortColumn; dir: SortDir } | null }) {
  if (sort?.col !== col) return null;
  return sort.dir === "asc"
    ? <ChevronUp className="ml-1 inline size-3" />
    : <ChevronDown className="ml-1 inline size-3" />;
}

function SortableHead({
  col, children, className, sort, onSort,
}: {
  col: SortColumn;
  children: React.ReactNode;
  className?: string;
  sort: { col: SortColumn; dir: SortDir } | null;
  onSort: (col: SortColumn) => void;
}) {
  return (
    <TableHead
      className={cn("cursor-pointer select-none hover:text-foreground text-sm text-muted-foreground font-medium", className)}
      onClick={() => onSort(col)}
    >
      {children}
      <SortIcon col={col} sort={sort} />
    </TableHead>
  );
}

export function OrgAlerts() {
  const { currentOrg } = useOrg();
  const { search: locationSearch } = useLocation();
  const { data: rawAlerts, isLoading } = useAlerts(currentOrg?.id || "");
  const [selectedAlert, setSelectedAlert] = useState<Alert | null>(null);
  const [sort, setSort] = useState<{ col: SortColumn; dir: SortDir } | null>(null);
  const [search, setSearch] = useState("");
  const [projectFilter, setProjectFilter] = useState<string>("all");

  const demoMode = readAlertDemoMode(locationSearch, {
    isDev: import.meta.env.DEV,
    appEnv: config.appEnv,
  });
  const demoEnabled = demoMode === "1";

  const tableAlerts = useMemo(
    () => (demoEnabled ? buildDemoAlerts() : (rawAlerts ?? [])),
    [demoEnabled, rawAlerts],
  );

  const projectOptions = useMemo(() => {
    const names = [...new Set(tableAlerts.map((a) => a.project_name).filter(Boolean))] as string[];
    return names.sort();
  }, [tableAlerts]);

  const filtered = useMemo(() => {
    let result = tableAlerts;
    if (projectFilter !== "all") result = result.filter((a) => a.project_name === projectFilter);
    if (search.trim()) {
      const q = search.trim().toLowerCase();
      result = result.filter(
        (a) =>
          a.title.toLowerCase().includes(q) ||
          a.message.toLowerCase().includes(q) ||
          (a.triggered_by ?? "").toLowerCase().includes(q) ||
          (a.project_name ?? "").toLowerCase().includes(q),
      );
    }
    return result;
  }, [tableAlerts, projectFilter, search]);

  const showEmpty = !demoEnabled && !isLoading && filtered.length === 0;
  const sorted = useMemo(() => sortAlerts(filtered, sort), [filtered, sort]);

  function toggleSort(col: SortColumn) {
    setSort((prev) =>
      prev?.col === col
        ? { col, dir: prev.dir === "asc" ? "desc" : "asc" }
        : { col, dir: "asc" },
    );
  }

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">Alerts</h1>
        <p className="text-sm text-muted-foreground">
          History of fired alerts across all projects in your organization
        </p>
      </div>

      <div className="flex gap-2">
        <div className="relative w-64">
          <Search className="absolute left-2.5 top-1/2 -translate-y-1/2 size-4 text-muted-foreground pointer-events-none" />
          <Input
            aria-label="Search alerts"
            placeholder="Search alerts..."
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="pl-8 pr-16"
          />
          <kbd className="pointer-events-none absolute right-1.5 top-1/2 -translate-y-1/2 hidden h-6 select-none items-center gap-1 rounded-md border border-muted-foreground/20 bg-muted/80 px-1.5 font-mono text-[11px] font-medium text-muted-foreground sm:flex">
            <Command aria-hidden="true" className="size-3" />
            K
          </kbd>
        </div>
        <Select value={projectFilter} onValueChange={setProjectFilter}>
          <SelectTrigger className="w-[180px]">
            <SelectValue placeholder="All Projects" />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value="all">All Projects</SelectItem>
            {projectOptions.map((name) => (
              <SelectItem key={name} value={name}>{name}</SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>

      {isLoading && !demoEnabled ? (
        <div className="rounded-md border">
          <div className="p-4 space-y-3">
            {Array.from({ length: 5 }).map((_, i) => (
              <Skeleton key={i} className="h-10 w-full" />
            ))}
          </div>
        </div>
      ) : showEmpty ? (
        <EmptyState
          icon={<Bell className="size-8 text-muted-foreground" />}
          title="No alerts fired yet"
          description="Alerts will appear here when your configured thresholds or risk rules are triggered."
        />
      ) : (
        <Table>
          <TableHeader>
            <TableRow>
              <SortableHead col="title" sort={sort} onSort={toggleSort}>Rule</SortableHead>
              <SortableHead col="severity" className="w-[110px]" sort={sort} onSort={toggleSort}>Severity</SortableHead>
              <TableHead className="hidden md:table-cell text-sm text-muted-foreground font-medium">Details</TableHead>
              <SortableHead col="triggered_by" className="hidden lg:table-cell" sort={sort} onSort={toggleSort}>Triggered by</SortableHead>
              <SortableHead col="project_name" className="hidden lg:table-cell" sort={sort} onSort={toggleSort}>Project</SortableHead>
              <TableHead className="w-[180px] text-sm text-muted-foreground font-medium">Timestamp</TableHead>
              <TableHead className="w-[110px] text-sm text-muted-foreground font-medium">Notification</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {sorted.map((alert) => (
              <TableRow
                key={alert.id}
                className="cursor-pointer"
                onClick={() => setSelectedAlert(alert)}
              >
                <TableCell className="py-5 text-sm text-muted-foreground">
                  {alert.title}
                </TableCell>
                <TableCell className="py-5">
                  <SeverityBadge severity={alert.severity} />
                </TableCell>
                <TableCell className="hidden md:table-cell py-5 max-w-[240px] truncate text-sm text-muted-foreground">
                  {alert.message}
                </TableCell>
                <TableCell className="hidden lg:table-cell py-5 text-sm text-muted-foreground">
                  {alert.triggered_by ?? "—"}
                </TableCell>
                <TableCell className="hidden lg:table-cell py-5 text-sm text-muted-foreground">
                  {alert.project_name ?? "—"}
                </TableCell>
                <TableCell className="py-5 text-sm text-muted-foreground whitespace-nowrap">
                  {formatDateTime(alert.created_at)}
                </TableCell>
                <TableCell className="py-5">
                  <NotificationBadge status={alert.notification_status} />
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}

      <AlertDetailDialog alert={selectedAlert} onClose={() => setSelectedAlert(null)} />
    </div>
  );
}
