import { FileText, Mail, Download, Loader2, AlertTriangle, ShieldCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Skeleton } from "@/components/ui/skeleton";
import { Badge } from "@/components/ui/badge";
import { formatCost } from "@/lib/formatters";
import {
  useProviderInvoice,
  useDownloadInvoiceOriginal,
  useDownloadInvoiceAttachment,
  useVerifyInvoice,
} from "@/hooks/useApi";
import type { InvoiceLine, InvoiceLineKind } from "@/lib/types";
import { InvoiceTrustBadge } from "./InvoiceTrustBadge";

const LINE_LABELS: Record<InvoiceLineKind, string> = {
  subscription: "Subscription",
  seat_proration: "Seat change",
  extra_usage: "Overage / usage",
  prepaid_credits: "Prepaid credits",
  tax: "Tax",
  discount: "Discount",
  other: "Other",
};

const TIER_LABELS: Record<NonNullable<InvoiceLine["tier"]>, string> = {
  premium: "Premium",
  standard: "Standard",
};

// Integrity tolerance mirrors ProviderInvoice::INTEGRITY_TOLERANCE on the API —
// the parser only marks an invoice `parsed` when Σlines == total within 1¢.
const INTEGRITY_TOLERANCE = 0.01;

export function InvoiceDetail({
  orgId,
  invoiceId,
}: {
  orgId: string;
  invoiceId: string;
}) {
  const { data: invoice, isLoading } = useProviderInvoice(orgId, invoiceId);
  const downloadOriginal = useDownloadInvoiceOriginal();
  const downloadAttachment = useDownloadInvoiceAttachment();
  const verifyInvoice = useVerifyInvoice();

  if (isLoading || !invoice) {
    return (
      <div className="space-y-2 p-4">
        <Skeleton className="h-4 w-40" />
        <Skeleton className="h-4 w-full" />
        <Skeleton className="h-4 w-3/4" />
      </div>
    );
  }

  const linesTotal = invoice.parsedLines.reduce((sum, line) => sum + (line.amount ?? 0), 0);
  const total = invoice.total ?? 0;
  const integrityOk = Math.abs(linesTotal - total) <= INTEGRITY_TOLERANCE;

  return (
    <div className="space-y-4 rounded-lg border bg-muted/30 p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="space-y-0.5">
          <p className="text-sm font-medium">
            {invoice.invoiceNumber ? `Invoice ${invoice.invoiceNumber}` : "Provider invoice"}
          </p>
          <p className="text-xs text-muted-foreground">
            {invoice.provider}
            {invoice.vendorAccountId ? ` · ${invoice.vendorAccountId}` : ""}
          </p>
        </div>
        <InvoiceTrustBadge trust={invoice.trust} />
      </div>

      {!invoice.trustedForBilling && (
        <div className="flex flex-wrap items-center justify-between gap-2 rounded-md border border-warning/30 bg-warning/5 p-3">
          <p className="text-xs text-warning">
            Held out of billed cost — the sender&apos;s origin isn&apos;t verified. Confirm the
            source to include it in billing.
          </p>
          <Button
            size="sm"
            variant="outline"
            disabled={verifyInvoice.isPending}
            onClick={() => verifyInvoice.mutate({ orgId, invoiceId: invoice.id })}
          >
            {verifyInvoice.isPending ? (
              <Loader2 className="size-3.5 animate-spin" />
            ) : (
              <ShieldCheck className="size-3.5" />
            )}
            Mark as verified
          </Button>
        </div>
      )}

      {invoice.trustedForBilling && invoice.manuallyVerifiedAt && (
        <p className="flex items-center gap-1.5 text-xs text-success">
          <ShieldCheck className="size-3.5" />
          Manually verified — included in billed cost.
        </p>
      )}

      {invoice.parsedLines.length > 0 ? (
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Line</TableHead>
              <TableHead className="text-right">Qty</TableHead>
              <TableHead className="text-right">Amount</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {invoice.parsedLines.map((line, idx) => (
              <TableRow key={`${line.kind}-${idx}`}>
                <TableCell>
                  <span className="font-medium">{LINE_LABELS[line.kind] ?? line.kind}</span>
                  {line.tier ? (
                    <Badge variant="secondary" className="ml-2 align-middle text-[10px]">
                      {TIER_LABELS[line.tier]}
                    </Badge>
                  ) : null}
                  {line.description ? (
                    <span className="block text-xs text-muted-foreground">{line.description}</span>
                  ) : null}
                </TableCell>
                <TableCell className="text-right tabular-nums">{line.qty ?? "—"}</TableCell>
                <TableCell className="text-right tabular-nums">{formatCost(line.amount)}</TableCell>
              </TableRow>
            ))}
            <TableRow>
              <TableCell className="font-semibold">Total</TableCell>
              <TableCell />
              <TableCell className="text-right font-semibold tabular-nums">
                {formatCost(total)}
              </TableCell>
            </TableRow>
          </TableBody>
        </Table>
      ) : (
        <p className="text-xs text-muted-foreground">
          This message has not been parsed into line items yet.
        </p>
      )}

      {!integrityOk && (
        <p className="flex items-center gap-1.5 text-xs text-warning">
          <AlertTriangle className="size-3.5" />
          Line items ({formatCost(linesTotal)}) don&apos;t reconcile to the invoice total —
          flagged for review.
        </p>
      )}

      <div className="flex flex-wrap gap-2 border-t pt-3">
        {invoice.hasOriginal && (
          <Button
            size="sm"
            variant="outline"
            disabled={downloadOriginal.isPending}
            onClick={() =>
              downloadOriginal.mutate({
                orgId,
                invoiceId: invoice.id,
                filename: `${invoice.invoiceNumber ?? invoice.id}.eml`,
              })
            }
          >
            {downloadOriginal.isPending ? (
              <Loader2 className="size-3.5 animate-spin" />
            ) : (
              <Mail className="size-3.5" />
            )}
            Original email
          </Button>
        )}
        {invoice.attachments.map((att) => (
          <Button
            key={att.index}
            size="sm"
            variant="outline"
            disabled={downloadAttachment.isPending}
            onClick={() =>
              downloadAttachment.mutate({
                orgId,
                invoiceId: invoice.id,
                index: att.index,
                filename: att.filename,
                contentType: att.contentType ?? att.content_type,
              })
            }
          >
            {downloadAttachment.isPending ? (
              <Loader2 className="size-3.5 animate-spin" />
            ) : att.filename.toLowerCase().endsWith(".pdf") ? (
              <FileText className="size-3.5" />
            ) : (
              <Download className="size-3.5" />
            )}
            {att.filename}
          </Button>
        ))}
      </div>
    </div>
  );
}
