import { ShieldCheck, ShieldAlert, ShieldQuestion } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { cn } from "@/lib/utils";
import type { InvoiceTrust } from "@/lib/types";

// Origin-verification posture for an ingested invoice. Colour encodes how much
// to trust that the email genuinely came from the vendor:
// - verified  → DKIM/SPF/DMARC all aligned (safe to bill)
// - forwarded → arrived via a forwarding rule, source not directly attestable
// - unverified→ auth checks failed or absent (never rolled into billed cost)
const CONFIG: Record<
  InvoiceTrust,
  { label: string; className: string; icon: typeof ShieldCheck }
> = {
  verified: {
    label: "Verified",
    className: "bg-success/10 border-success/30 text-success",
    icon: ShieldCheck,
  },
  forwarded: {
    label: "Forwarded",
    className: "bg-warning/10 border-warning/30 text-warning",
    icon: ShieldQuestion,
  },
  unverified: {
    label: "Unverified",
    className: "bg-muted border-border text-muted-foreground",
    icon: ShieldAlert,
  },
};

export function InvoiceTrustBadge({
  trust,
  className,
}: {
  trust: InvoiceTrust;
  className?: string;
}) {
  const { label, className: variantClass, icon: Icon } = CONFIG[trust];
  return (
    <Badge variant="outline" className={cn(variantClass, className)}>
      <Icon aria-hidden />
      {label}
    </Badge>
  );
}
