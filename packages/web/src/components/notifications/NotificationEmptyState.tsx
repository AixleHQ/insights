import { TriangleAlert } from "lucide-react";
import { Link } from "react-router-dom";
import { ChecksIcon, ShieldCheckIcon } from "@/components/icons";
import { Button } from "@/components/ui/button";
import { EmptyState } from "@/components/ui/empty-state";
import { AppRoutes } from "@/lib/routes";

export type NotificationEmptyVariant = "never" | "caught-up" | "filtered" | "error";

export interface NotificationEmptyStateProps {
  variant: NotificationEmptyVariant;
  compact?: boolean;
  onRetry?: () => void;
  onClearFilters?: () => void;
}

export function NotificationEmptyState({
  variant,
  compact = false,
  onRetry,
  onClearFilters,
}: NotificationEmptyStateProps) {
  const copy = {
    never: {
      icon: <ShieldCheckIcon className="size-6 text-foreground" />,
      title: "Nothing has crossed a threshold yet",
      description: "That's a good sign, not a gap. Confirm your thresholds are set.",
      action: (
        <Button variant="outline" size={compact ? "sm" : "default"} asChild>
          <Link to={AppRoutes.settings.alerts}>Go to Alert Settings</Link>
        </Button>
      ),
    },
    "caught-up": {
      icon: <ChecksIcon className="size-6 text-foreground" />,
      title: "You're all caught up",
      description: "No unread notifications.",
      action: undefined,
    },
    filtered: {
      icon: undefined,
      title: "No notifications match these filters",
      description: "Try another type or scope, or clear filters to see everything.",
      action: (
        <Button variant="outline" size={compact ? "sm" : "default"} onClick={onClearFilters}>
          Clear filters
        </Button>
      ),
    },
    error: {
      icon: <TriangleAlert className="size-6 text-destructive" aria-hidden />,
      title: "Couldn't load notifications",
      description: "Something went wrong on our end.",
      action: (
        <Button variant="outline" size={compact ? "sm" : "default"} onClick={onRetry}>
          Retry
        </Button>
      ),
    },
  }[variant];

  return (
    <EmptyState
      icon={copy.icon}
      title={copy.title}
      description={copy.description}
      action={copy.action}
      className={compact ? "gap-4 rounded-none border-0 px-6 py-8" : undefined}
    />
  );
}
