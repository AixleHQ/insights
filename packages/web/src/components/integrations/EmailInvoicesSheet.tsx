import {
  Sheet,
  SheetContent,
  SheetHeader,
  SheetTitle,
  SheetDescription,
} from "@/components/ui/sheet";
import { ProviderLogo } from "@/components/icons";
import { EmailInvoicesPanel } from "./EmailInvoicesPanel";

interface EmailInvoicesSheetProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  orgId: string;
}

// Viewer for what the email-invoice connector has already ingested: parsed
// invoices with origin-trust badges, source-document downloads, and the
// reconstructed seat timeline. Opened from the connector's "View invoices" menu.
export function EmailInvoicesSheet({ open, onOpenChange, orgId }: EmailInvoicesSheetProps) {
  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent side="right" className="overflow-y-auto sm:max-w-2xl">
        <SheetHeader>
          <div className="flex items-center gap-3">
            <ProviderLogo provider="email_invoice" size="md" showBackground />
            <div>
              <SheetTitle>Email invoices</SheetTitle>
              <SheetDescription>
                Parsed provider invoices, origin-verification trust, and the seat timeline.
              </SheetDescription>
            </div>
          </div>
        </SheetHeader>

        <div className="mt-6 px-4 pb-6">
          {orgId ? (
            <EmailInvoicesPanel orgId={orgId} />
          ) : (
            <p className="text-sm text-muted-foreground">No organization selected.</p>
          )}
        </div>
      </SheetContent>
    </Sheet>
  );
}
