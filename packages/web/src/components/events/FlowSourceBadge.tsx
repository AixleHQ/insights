import { Badge } from "@/components/ui/badge";
import { cn, isFlowEvent } from "@/lib/utils";

interface FlowSourceBadgeProps {
  ingestChannel: string | null | undefined;
  className?: string;
}

/** Marks an event received from Aixle Flow. Renders nothing for any other source. */
export function FlowSourceBadge({ ingestChannel, className }: FlowSourceBadgeProps) {
  if (!isFlowEvent(ingestChannel)) return null;

  return (
    <Badge
      variant="outline"
      className={cn("text-muted-foreground", className)}
      title="Received from Aixle Flow"
      aria-label="Source: Aixle Flow"
    >
      Aixle Flow
    </Badge>
  );
}
