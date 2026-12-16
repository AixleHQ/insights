import React, { useState } from "react";
import { useOrg } from "@/contexts/OrgContext";
import { useCreateEmailInvoiceConnector, useInboxStatus } from "@/hooks/useApi";
import { ApiError } from "@/lib/api";
import {
  Sheet,
  SheetContent,
  SheetHeader,
  SheetTitle,
  SheetDescription,
  SheetFooter,
} from "@/components/ui/sheet";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { ProviderLogo } from "@/components/icons";
import { Check, Copy, Mail, Wand2, Loader2 } from "lucide-react";
import type { Connector } from "@/lib/types";

interface EmailInvoiceConnectSheetProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onSuccess: () => void;
}

export function EmailInvoiceConnectSheet({
  open,
  onOpenChange,
  onSuccess,
}: EmailInvoiceConnectSheetProps) {
  const { currentOrg } = useOrg();
  const createConnector = useCreateEmailInvoiceConnector();

  const [label, setLabel] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [created, setCreated] = useState<Connector | null>(null);
  const [copied, setCopied] = useState(false);

  const reset = () => {
    setLabel("");
    setError(null);
    setCreated(null);
    setCopied(false);
  };

  const handleOpenChange = (nextOpen: boolean) => {
    if (!nextOpen) reset();
    onOpenChange(nextOpen);
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!currentOrg) return;

    setError(null);
    try {
      const connector = await createConnector.mutateAsync({
        orgId: currentOrg.id,
        label,
      });
      setCreated(connector);
      onSuccess();
    } catch (err) {
      if (err instanceof ApiError && err.status === 422) {
        const data = err.data as { errors?: Record<string, string[]> } | null;
        const first = data?.errors ? Object.values(data.errors)[0]?.[0] : undefined;
        setError(first ?? "Could not create the inbox. Please try again.");
      } else if (err instanceof Error) {
        setError(err.message);
      } else {
        setError("Something went wrong. Please try again.");
      }
    }
  };

  const inboxAddress = created?.inboxAddress ?? null;

  const { data: inboxStatus } = useInboxStatus(
    currentOrg?.id ?? "",
    created?.id ?? null,
    { enabled: open && !!created, refetchInterval: 5_000 },
  );

  const selfTestPassed = inboxStatus?.self_test_passed ?? false;
  const inboundCount = inboxStatus?.inbound_received_count ?? 0;

  const handleCopy = async () => {
    if (!inboxAddress) return;
    await navigator.clipboard.writeText(inboxAddress);
    setCopied(true);
    setTimeout(() => setCopied(false), 2000);
  };

  return (
    <Sheet open={open} onOpenChange={handleOpenChange}>
      <SheetContent side="right" className="overflow-y-auto">
        <SheetHeader>
          <div className="flex items-center gap-3">
            <ProviderLogo provider="email_invoice" size="md" showBackground />
            <div>
              <SheetTitle>Email Invoices</SheetTitle>
              <SheetDescription>
                Forward Anthropic and Claude billing emails to a dedicated inbox for automatic parsing.
              </SheetDescription>
            </div>
          </div>
        </SheetHeader>

        {created && inboxAddress ? (
          <div className="mt-6 space-y-6 px-4">
            <Alert>
              <Check className="size-4" />
              <AlertTitle>Inbox ready</AlertTitle>
              <AlertDescription>
                Your dedicated forwarding address is generated. Follow the steps below to route your provider invoices to it.
              </AlertDescription>
            </Alert>

            <div className="space-y-2">
              <Label>Forwarding address</Label>
              <div className="flex items-stretch overflow-hidden rounded-md border bg-muted font-mono text-xs">
                <code className="flex-1 break-all px-3 py-2 leading-relaxed">
                  {inboxAddress}
                </code>
                <button
                  type="button"
                  onClick={handleCopy}
                  className="shrink-0 border-l px-3 text-muted-foreground transition-colors hover:bg-accent hover:text-foreground"
                  aria-label="Copy inbox address"
                >
                  {copied ? (
                    <Check className="size-3.5 text-success" />
                  ) : (
                    <Copy className="size-3.5" />
                  )}
                </button>
              </div>
            </div>

            <div className="space-y-4">
              <h3 className="text-sm font-medium">Set up forwarding</h3>
              <ol className="space-y-5 text-sm">
                <li className="flex gap-3">
                  <span className="flex size-6 shrink-0 items-center justify-center rounded-full bg-muted text-xs font-semibold text-muted-foreground">
                    1
                  </span>
                  <div className="pt-0.5">
                    <p>Copy the forwarding address above.</p>
                  </div>
                </li>

                <li className="flex gap-3">
                  <span className="flex size-6 shrink-0 items-center justify-center rounded-full bg-muted text-xs font-semibold text-muted-foreground">
                    2
                  </span>
                  <div className="pt-0.5">
                    <p>
                      In the mailbox that receives your provider invoices (for example
                      the billing inbox for Anthropic or Claude), create a forwarding
                      rule that matches invoice emails and forwards them to this address.
                    </p>
                    <p className="mt-1 text-xs text-muted-foreground">
                      In Gmail: Settings → Filters and Blocked Addresses → Create a new
                      filter (from <code className="rounded bg-muted px-1 py-0.5 font-mono">billing@anthropic.com</code>) → Forward it to the address above.
                    </p>
                  </div>
                </li>

                <li className="flex gap-3">
                  <span className="flex size-6 shrink-0 items-center justify-center rounded-full bg-muted text-xs font-semibold text-muted-foreground">
                    3
                  </span>
                  <div className="pt-0.5">
                    <p>
                      Alternatively, add this address as a billing-notification recipient
                      directly in your provider&apos;s billing settings, if they support it.
                    </p>
                  </div>
                </li>

                <li className="flex gap-3">
                  <span className="flex size-6 shrink-0 items-center justify-center rounded-full bg-muted text-xs font-semibold text-muted-foreground">
                    4
                  </span>
                  <div className="pt-0.5">
                    <p>
                      Send a test invoice from your mailbox to confirm the address was
                      copied correctly — the status below updates automatically when it arrives.
                    </p>
                  </div>
                </li>
              </ol>
            </div>

            <div className="space-y-3 rounded-lg border p-4">
              <div className="flex items-center gap-2">
                {selfTestPassed ? (
                  <Check className="size-4 text-success" />
                ) : (
                  <Loader2 className="size-4 animate-spin text-muted-foreground" />
                )}
                <div className="flex-1">
                  <p className="text-sm font-medium">System check</p>
                  <p className="text-xs text-muted-foreground">
                    {selfTestPassed
                      ? "The receive chain is verified — a synthetic message was ingested successfully."
                      : "Verifying the receive chain…"}
                  </p>
                </div>
              </div>

              <div className="flex items-center gap-2 border-t pt-3">
                {inboundCount > 0 ? (
                  <Check className="size-4 text-success" />
                ) : (
                  <Loader2 className="size-4 animate-spin text-muted-foreground" />
                )}
                <div className="flex-1">
                  <p className="text-sm font-medium">Verify your address</p>
                  <p className="text-xs text-muted-foreground">
                    {inboundCount > 0
                      ? `Received ${inboundCount} forwarded ${inboundCount === 1 ? "email" : "emails"} — your address works.`
                      : "Waiting for a real email forwarded to this address…"}
                  </p>
                </div>
              </div>
            </div>

            <p className="text-xs text-muted-foreground">
              Only needed if this address is exposed or misused: <strong>Regenerate token</strong> from the
              integration menu issues a new address. The old one stops accepting mail immediately, so
              update your forwarding rule right after.
            </p>
          </div>
        ) : (
          <form onSubmit={handleSubmit} className="flex flex-col gap-4 px-4">
            <div className="space-y-1">
              <Label htmlFor="connector-label">
                Label <span className="font-normal text-muted-foreground">(optional)</span>
              </Label>
              <Input
                id="connector-label"
                type="text"
                placeholder="e.g. Anthropic billing"
                value={label}
                onChange={(e) => setLabel(e.target.value)}
                autoComplete="off"
              />
            </div>

            <Alert>
              <Mail className="size-4" />
              <AlertTitle>No API key needed</AlertTitle>
              <AlertDescription>
                Generate a unique inbox address, then forward provider invoices there — each message is stored and parsed automatically.
              </AlertDescription>
            </Alert>

            {error && <p className="text-sm text-destructive">{error}</p>}
          </form>
        )}

        <SheetFooter>
          {created ? (
            <Button onClick={() => handleOpenChange(false)}>Done</Button>
          ) : (
            <>
              <Button
                variant="outline"
                onClick={() => handleOpenChange(false)}
                disabled={createConnector.isPending}
              >
                Cancel
              </Button>
              <Button onClick={handleSubmit} disabled={createConnector.isPending}>
                <Wand2 className="mr-2 size-4" />
                {createConnector.isPending ? "Generating…" : "Generate address"}
              </Button>
            </>
          )}
        </SheetFooter>
      </SheetContent>
    </Sheet>
  );
}
