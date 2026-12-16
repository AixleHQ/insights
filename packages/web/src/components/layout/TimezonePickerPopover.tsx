import { Globe } from "lucide-react";
import { Link } from "react-router";
import { Button } from "@/components/ui/button";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { getUtcOffsetLabel, resolveDashboardTimezone } from "@/lib/display-timezone";

interface TimezonePickerPopoverProps {
  orgTimezone: string;
}

/**
 * Read-only indicator of the organization's dashboard timezone (AIX-750).
 * The zone is shared org truth: every viewer buckets and labels in it, so there is
 * deliberately no per-viewer override here. It is changed in Settings by an admin.
 */
export function TimezonePickerPopover({ orgTimezone }: TimezonePickerPopoverProps) {
  const zone = resolveDashboardTimezone(orgTimezone);

  return (
    <Popover>
      <PopoverTrigger asChild>
        <Button variant="ghost" size="icon" aria-label="Timezone" className="text-muted-foreground">
          <Globe className="size-4" />
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-72 space-y-2 p-3">
        <div className="text-muted-foreground text-xs font-semibold uppercase tracking-wide">
          Dashboard timezone
        </div>
        <div className="flex items-center justify-between text-sm">
          <span data-testid="dashboard-timezone-name">{zone}</span>
          <span className="text-muted-foreground text-xs">{getUtcOffsetLabel(zone)}</span>
        </div>
        <p className="text-muted-foreground text-xs">
          All days, charts and event dates are bucketed and labelled in this organization timezone.
          Admins can change it in{" "}
          <Link to="/settings" className="underline">
            Settings
          </Link>
          .
        </p>
      </PopoverContent>
    </Popover>
  );
}
