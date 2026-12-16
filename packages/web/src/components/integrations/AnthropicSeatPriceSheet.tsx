import { useState } from "react";
import {
  Sheet,
  SheetContent,
  SheetHeader,
  SheetTitle,
  SheetDescription,
} from "@/components/ui/sheet";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Check, Users } from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useUpdateConnector } from "@/hooks/useApi";
import { formatCost } from "@/lib/formatters";

interface AnthropicSeatPriceSheetProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  connectorId: string;
  seatCount?: number | null;
  activeUsers?: number | null;
  pricePerSeatUsd?: number | null;
}

// claude.ai subscription seats: Anthropic's Admin API syncs the seat COUNT, but the
// per-seat contract price has no API source, so the operator enters it here. The billing
// pipeline multiplies count x price into the Anthropic seat line item (separate lane from
// API usage, so no double-count).
export function AnthropicSeatPriceSheet({
  open,
  onOpenChange,
  connectorId,
  seatCount,
  activeUsers,
  pricePerSeatUsd,
}: AnthropicSeatPriceSheetProps) {
  const { currentOrg } = useOrg();
  const updateConnector = useUpdateConnector();

  const [price, setPrice] = useState(
    pricePerSeatUsd != null ? String(pricePerSeatUsd) : ""
  );
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const parsedPrice = Number.parseFloat(price);
  const priceValid = Number.isFinite(parsedPrice) && parsedPrice >= 0;
  const seats = seatCount ?? 0;
  const monthlyFee = priceValid ? parsedPrice * seats : 0;

  const handleSave = async () => {
    if (!priceValid) return;
    if (!currentOrg) {
      setError("Organization context not available. Please reload the page.");
      return;
    }
    setError(null);
    try {
      await updateConnector.mutateAsync({
        orgId: currentOrg.id,
        connectorId,
        data: { config: { price_per_seat_usd: parsedPrice } },
      });
      setSaved(true);
      setTimeout(() => setSaved(false), 3000);
    } catch (err) {
      const message = err instanceof Error ? err.message : "Failed to save. Please try again.";
      setError(message);
    }
  };

  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent className="overflow-y-auto">
        <SheetHeader>
          <SheetTitle className="flex items-center gap-2">
            <Users className="size-4" />
            claude.ai Seat Pricing
          </SheetTitle>
          <SheetDescription>
            Anthropic bills a fixed seat fee plus API usage. We sync the seat count
            automatically, but the per-seat price is a contract rate only you know, so
            enter it here to capture the subscription spend.
          </SheetDescription>
        </SheetHeader>

        <div className="mt-6 space-y-6 px-1">
          <div className="grid grid-cols-2 gap-3">
            <div className="rounded-lg border p-3">
              <p className="text-xs text-muted-foreground">Assigned seats</p>
              <p className="mt-1 text-lg font-semibold">{seatCount ?? "—"}</p>
            </div>
            <div className="rounded-lg border p-3">
              <p className="text-xs text-muted-foreground">Active users</p>
              <p className="mt-1 text-lg font-semibold">{activeUsers ?? "—"}</p>
            </div>
          </div>

          <div className="space-y-2">
            <Label htmlFor="seat-price">Price per seat (USD / month)</Label>
            <Input
              id="seat-price"
              type="number"
              min="0"
              step="0.01"
              inputMode="decimal"
              placeholder="e.g. 30"
              value={price}
              onChange={(e) => setPrice(e.target.value)}
            />
            <p className="text-xs text-muted-foreground">
              Your claude.ai Team/Enterprise per-seat contract rate. Leave blank to skip
              seat-fee capture (API usage is still tracked separately).
            </p>
          </div>

          {priceValid && seats > 0 && (
            <div className="rounded-lg bg-muted/50 p-4 text-sm">
              <div className="flex items-center justify-between">
                <span className="text-muted-foreground">
                  {seats} {seats === 1 ? "seat" : "seats"} × {formatCost(parsedPrice)}
                </span>
                <span className="font-semibold">{formatCost(monthlyFee)} / mo</span>
              </div>
            </div>
          )}

          {error && <p className="text-sm text-destructive">{error}</p>}

          <Button
            type="button"
            className="w-full"
            variant={saved ? "outline" : "default"}
            disabled={!priceValid || updateConnector.isPending}
            onClick={handleSave}
          >
            {saved ? (
              <>
                <Check className="mr-1.5 size-4 text-success" />
                Saved
              </>
            ) : updateConnector.isPending ? (
              "Saving…"
            ) : (
              "Save seat price"
            )}
          </Button>
        </div>
      </SheetContent>
    </Sheet>
  );
}
