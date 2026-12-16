import { useState } from "react";
import { Fragment } from "react";
import { ChevronDown, ChevronRight, ChevronLeft, Inbox } from "lucide-react";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { EmptyState } from "@/components/ui/empty-state";
import { formatCost, formatMediumUsDate } from "@/lib/formatters";
import { cn } from "@/lib/utils";
import { useProviderInvoices, useInvoiceSummary } from "@/hooks/useApi";
import type { InvoiceTrust } from "@/lib/types";
import { InvoiceTrustBadge } from "./InvoiceTrustBadge";
import { InvoiceDetail } from "./InvoiceDetail";
import { SeatTimelinePanel } from "./SeatTimelinePanel";

const TRUST_FILTERS: { value: string; label: string }[] = [
  { value: "all", label: "All" },
  { value: "verified", label: "Verified" },
  { value: "forwarded", label: "Forwarded" },
  { value: "unverified", label: "Unverified" },
];

// First-of-month `YYYY-MM-DD` for the current month offset by `delta` months.
// delta 0 = this month, -1 = last month, etc. Used to page the summary window.
function monthParam(delta: number): string {
  const d = new Date();
  d.setDate(1);
  d.setMonth(d.getMonth() + delta);
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, "0");
  return `${y}-${m}-01`;
}

// This-month totals, split by whether the cost is billed. Billed and held are
// never summed into one figure — held invoices (forwarded/unverified) stay out of
// billed cost until a human vouches for them. Months are navigable because a
// receipt paid last month rolls up there, not into the arrival month.
function MonthlyTotals({ orgId }: { orgId: string }) {
  const [monthOffset, setMonthOffset] = useState(0);
  const month = monthParam(monthOffset);
  const { data: summary, isLoading } = useInvoiceSummary(orgId, month);

  const monthLabel = new Date(`${month}T00:00:00`).toLocaleDateString("en-US", {
    month: "long",
    year: "numeric",
  });

  return (
    <div className="rounded-lg border p-3">
      <div className="flex items-center justify-between">
        <p className="type-caption text-muted-foreground">{monthLabel}</p>
        <div className="flex items-center gap-1">
          <Button
            variant="ghost"
            size="icon"
            className="size-6"
            aria-label="Previous month"
            onClick={() => setMonthOffset((o) => o - 1)}
          >
            <ChevronLeft className="size-4" />
          </Button>
          <Button
            variant="ghost"
            size="icon"
            className="size-6"
            aria-label="Next month"
            disabled={monthOffset >= 0}
            onClick={() => setMonthOffset((o) => Math.min(0, o + 1))}
          >
            <ChevronRight className="size-4" />
          </Button>
        </div>
      </div>

      {isLoading || !summary ? (
        <Skeleton className="mt-2 h-12 w-full" />
      ) : (
        <div className="mt-1 flex flex-wrap gap-6">
          <div>
            <p className="text-xs text-muted-foreground">Billed</p>
            <p className="text-lg font-semibold tabular-nums">{formatCost(summary.billedTotal)}</p>
            <p className="mt-0.5 text-xs text-muted-foreground tabular-nums">
              Seats {formatCost(summary.billedSeatTotal)} · Extra usage{" "}
              {formatCost(summary.billedExtraTotal)}
            </p>
          </div>
          {summary.heldTotal > 0 && (
            <div>
              <p className="text-xs text-warning">Held for review</p>
              <p className="text-lg font-semibold tabular-nums text-warning">
                {formatCost(summary.heldTotal)}
              </p>
            </div>
          )}
        </div>
      )}
    </div>
  );
}

function InvoicesTab({ orgId }: { orgId: string }) {
  const [trust, setTrust] = useState<string>("all");
  const [expanded, setExpanded] = useState<string | null>(null);
  const { data: invoices, isLoading } = useProviderInvoices(
    orgId,
    trust === "all" ? undefined : trust,
  );

  return (
    <div className="space-y-3">
      <MonthlyTotals orgId={orgId} />

      <div className="flex flex-wrap gap-1.5">
        {TRUST_FILTERS.map((filter) => (
          <button
            key={filter.value}
            type="button"
            onClick={() => setTrust(filter.value)}
            className={cn(
              "rounded-full border px-2.5 py-0.5 text-caption font-medium transition-colors",
              trust === filter.value
                ? "border-primary bg-primary text-primary-foreground"
                : "border-border text-muted-foreground hover:bg-accent",
            )}
          >
            {filter.label}
          </button>
        ))}
      </div>

      {isLoading ? (
        <div className="space-y-2">
          <Skeleton className="h-9 w-full" />
          <Skeleton className="h-9 w-full" />
          <Skeleton className="h-9 w-full" />
        </div>
      ) : !invoices || invoices.length === 0 ? (
        <EmptyState
          icon={<Inbox className="size-5 text-muted-foreground" />}
          title="No invoices yet"
          description="Forwarded provider invoices appear here once they arrive and are parsed."
        />
      ) : (
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead className="w-8" />
              <TableHead>Received</TableHead>
              <TableHead>Invoice</TableHead>
              <TableHead>Trust</TableHead>
              <TableHead className="text-right">Total</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {invoices.map((invoice) => {
              const isOpen = expanded === invoice.id;
              return (
                <Fragment key={invoice.id}>
                  <TableRow
                    className="cursor-pointer"
                    onClick={() => setExpanded(isOpen ? null : invoice.id)}
                  >
                    <TableCell className="text-muted-foreground">
                      {isOpen ? (
                        <ChevronDown className="size-4" />
                      ) : (
                        <ChevronRight className="size-4" />
                      )}
                    </TableCell>
                    <TableCell className="text-xs text-muted-foreground">
                      {formatMediumUsDate(invoice.receivedAt)}
                    </TableCell>
                    <TableCell>
                      <span className="font-medium">
                        {invoice.invoiceNumber ?? invoice.subject ?? "—"}
                      </span>
                      <span className="block text-xs text-muted-foreground">
                        {invoice.provider}
                      </span>
                    </TableCell>
                    <TableCell>
                      <InvoiceTrustBadge trust={invoice.trust as InvoiceTrust} />
                    </TableCell>
                    <TableCell className="text-right font-medium tabular-nums">
                      {formatCost(invoice.total)}
                    </TableCell>
                  </TableRow>
                  {isOpen && (
                    <TableRow key={`${invoice.id}-detail`}>
                      <TableCell colSpan={5} className="p-2">
                        <InvoiceDetail orgId={orgId} invoiceId={invoice.id} />
                      </TableCell>
                    </TableRow>
                  )}
                </Fragment>
              );
            })}
          </TableBody>
        </Table>
      )}
    </div>
  );
}

// Received-invoices view for an existing email-invoice connector: the parsed
// invoice list (with origin-trust badges + traceability drilldown) and the
// reconstructed seat timeline. Built as a standalone panel so it drops into the
// AIX-719 Insights dashboard with a one-line import once that lands.
export function EmailInvoicesPanel({ orgId }: { orgId: string }) {
  return (
    <Tabs defaultValue="invoices" className="w-full">
      <TabsList>
        <TabsTrigger value="invoices">Received invoices</TabsTrigger>
        <TabsTrigger value="seats">Seat timeline</TabsTrigger>
      </TabsList>
      <TabsContent value="invoices" className="mt-4">
        <InvoicesTab orgId={orgId} />
      </TabsContent>
      <TabsContent value="seats" className="mt-4">
        <SeatTimelinePanel orgId={orgId} />
      </TabsContent>
    </Tabs>
  );
}
