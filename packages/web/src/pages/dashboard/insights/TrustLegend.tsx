import { Info } from "lucide-react";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { TierChip, type Tier } from "./tierChip";

const TIERS: { tier: Tier; label: string; blurb: string }[] = [
  {
    tier: "invoice",
    label: "Billing",
    blurb: "Billed by the vendor for consumption. Highest trust, arrives with a lag.",
  },
  {
    tier: "fixed",
    label: "Fixed",
    blurb: "Seats and committed pools. Known from the contract, independent of activity.",
  },
  {
    tier: "runtime",
    label: "Runtime",
    blurb: "Tokens times rate from OTEL and cloud logs. Live to the minute, lower trust.",
  },
  {
    tier: "gap",
    label: "Gap",
    blurb: "Money with no owner: pooled by the vendor, or missing a source. Shown, never redistributed.",
  },
];

// The trust-tier vocabulary. Colour encodes where a number comes from (and how much to
// trust it), not the tool or project. Rendered as an info popover next to the Dashboard
// title (matches the prototype), so it stays a glossary you reach for, not a banner.
export function TrustLegend() {
  return (
    <Popover>
      <PopoverTrigger asChild>
        <button
          type="button"
          aria-label="What the trust tiers mean"
          className="text-muted-foreground transition-colors hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 rounded-full"
        >
          <Info className="size-4" />
        </button>
      </PopoverTrigger>
      <PopoverContent align="start" className="w-96 space-y-3">
        <p className="type-label text-muted-foreground">What the colours mean</p>
        <div className="grid gap-3">
          {TIERS.map(({ tier, label, blurb }) => (
            <div key={tier} className="space-y-1">
              <TierChip tier={tier}>{label}</TierChip>
              <p className="type-caption text-muted-foreground">{blurb}</p>
            </div>
          ))}
        </div>
      </PopoverContent>
    </Popover>
  );
}
