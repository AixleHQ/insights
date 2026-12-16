import { useCallback, useEffect, useRef, useState } from "react";
import type { PairingCode } from "@/lib/types";
import { AlertCircle, Loader2 } from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useAixleFlowConnections, useIssuePairingCode } from "@/hooks/useAixleFlow";
import { formatCountdown } from "@/lib/formatters";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { Button } from "@/components/ui/button";
import { ProviderLogo } from "@/components/icons";
import { CopyableSnippet } from "./CopyableSnippet";

interface AixleFlowConnectSheetProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

const TICK_MS = 1_000;

export function AixleFlowConnectSheet({ open, onOpenChange }: AixleFlowConnectSheetProps) {
  const { currentOrg } = useOrg();
  const { mutateAsync: issueCode } = useIssuePairingCode();
  // The result lives in local state (not the mutation observer) so it survives StrictMode's
  // simulated unmount/remount, which would otherwise drop the in-flight mutation's result.
  const [issue, setIssue] = useState<
    | { status: "idle" }
    | { status: "pending" }
    | { status: "error" }
    | { status: "ready"; pairing: PairingCode }
  >({ status: "idle" });
  const requestId = useRef(0);
  // Server time is the source of truth: remaining time is recomputed from expiresAt on every tick.
  const [now, setNow] = useState(() => Date.now());
  const issuedForOpen = useRef(false);

  // Polls the connections list every 5 s while the sheet is open so a fresh connection
  // shows up in the panel without a reload; the query stops when the sheet closes/unmounts.
  useAixleFlowConnections(currentOrg?.id ?? "", { enabled: open, poll: open });

  const generate = useCallback(() => {
    const id = ++requestId.current;
    setIssue({ status: "pending" });
    issueCode().then(
      (pairing) => {
        if (id !== requestId.current) return;
        setNow(Date.now());
        setIssue({ status: "ready", pairing });
      },
      () => {
        if (id === requestId.current) setIssue({ status: "error" });
      },
    );
  }, [issueCode]);

  // One code per open: the ref guards against a double mount / re-render issuing a second one.
  useEffect(() => {
    if (!open) {
      issuedForOpen.current = false;
      requestId.current += 1; // ignore a response that arrives after close
      // Drop the previous code so reopening never flashes it before the new one is issued.
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setIssue({ status: "idle" });
      return;
    }
    if (issuedForOpen.current) return;
    issuedForOpen.current = true;
    // Issuing a code on open is the point of the effect; generate() sets the pending state.
    generate();
  }, [open, generate]);

  useEffect(() => {
    if (!open) return;
    const timer = setInterval(() => setNow(Date.now()), TICK_MS);
    return () => clearInterval(timer);
  }, [open]);

  // A closed sheet shows nothing stale; reopening issues a fresh code (see the effect above).
  const view = open ? issue : { status: "idle" as const };
  const pairing = view.status === "ready" ? view.pairing : null;
  const remainingMs = pairing ? Date.parse(pairing.expiresAt) - now : 0;
  const expired = Boolean(pairing) && remainingMs <= 0;

  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent className="overflow-y-auto sm:max-w-md">
        <SheetHeader>
          <div className="flex items-center gap-3">
            <ProviderLogo provider="aixle_flow" size="md" showBackground />
            <SheetTitle>Connect Aixle Flow</SheetTitle>
          </div>
          <SheetDescription>
            In Flow, open Integrations → Insights and enter this code. The code works once and
            expires after 15 minutes.
          </SheetDescription>
        </SheetHeader>

        <div className="space-y-4 px-4 pb-4">
          {view.status === "pending" && (
            <div
              className="flex items-center gap-2 text-sm text-muted-foreground"
              role="status"
            >
              <Loader2 className="size-4 animate-spin" aria-hidden="true" />
              Generating code…
            </div>
          )}

          {view.status === "error" && (
            <div className="space-y-3" role="alert">
              <div className="flex items-start gap-2 text-sm text-destructive">
                <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
                <span>Couldn&apos;t generate a pairing code. Try again.</span>
              </div>
              <Button variant="outline" size="sm" onClick={generate}>
                Try again
              </Button>
            </div>
          )}

          {pairing && (
            <div className="space-y-3">
              <CopyableSnippet
                label="Pairing code"
                value={pairing.code}
                disabled={expired}
                stacked
                className={
                  "text-center font-mono text-2xl tracking-widest whitespace-nowrap break-normal" +
                  (expired ? " text-muted-foreground line-through" : "")
                }
              />
              {expired ? (
                <div className="space-y-3">
                  <p className="text-sm text-muted-foreground" role="status">
                    This code has expired.
                  </p>
                  <Button size="sm" onClick={generate}>
                    Generate new code
                  </Button>
                </div>
              ) : (
                <p className="text-sm text-muted-foreground" role="timer" aria-live="off">
                  Expires in {formatCountdown(remainingMs)}
                </p>
              )}
            </div>
          )}
        </div>
      </SheetContent>
    </Sheet>
  );
}
