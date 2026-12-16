import { CircleAlert, FileText, Flag, RefreshCw } from "lucide-react";
import { Link } from "react-router-dom";
import { Badge } from "@/components/ui/badge";
import {
  formatLifecycleLabel,
  type Notification,
  type NotificationKind,
} from "@/lib/notifications";
import { cn, formatDistanceToNow } from "@/lib/utils";

const KIND_ICON = {
  cost_alert: CircleAlert,
  token_alert: FileText,
  risk_alert: Flag,
  retention_warning: RefreshCw,
} as const;

const KIND_ICON_CLASS: Record<NotificationKind, string> = {
  cost_alert: "text-warning",
  token_alert: "text-warning",
  risk_alert: "text-destructive",
  retention_warning: "text-primary",
};

export interface NotificationRowProps {
  notification: Notification;
  density?: "page" | "popover";
  onSelect?: (notification: Notification) => void;
}

export function NotificationRow({
  notification,
  density = "page",
  onSelect,
}: NotificationRowProps) {
  const Icon = KIND_ICON[notification.kind];
  const isPage = density === "page";

  return (
    <Link
      to={notification.href}
      onClick={() => onSelect?.(notification)}
      className={cn(
        "flex items-start gap-3 rounded-lg text-left outline-none transition-colors",
        "focus-visible:border-ring focus-visible:ring-ring/50 focus-visible:ring-[3px]",
        isPage
          ? "border bg-card p-4 hover:bg-accent/40"
          : "px-4 py-3 hover:bg-accent/50",
      )}
    >
      <Icon
        className={cn("mt-0.5 size-4 shrink-0", KIND_ICON_CLASS[notification.kind])}
        aria-hidden
      />
      <div className="min-w-0 flex-1 space-y-1">
        <div className="flex items-start justify-between gap-2">
          <p
            className={cn(
              "type-label truncate",
              notification.read
                ? "font-normal text-muted-foreground"
                : "font-medium text-foreground",
            )}
          >
            {notification.title}
          </p>
          <div className="flex shrink-0 items-center gap-2">
            <span className="type-caption tabular-nums text-muted-foreground">
              {formatDistanceToNow(new Date(notification.timestamp))}
            </span>
            {!notification.read && (
              <span className="size-2 rounded-full bg-primary" aria-label="Unread" />
            )}
          </div>
        </div>
        <p
          className={cn(
            "text-sm text-muted-foreground",
            isPage ? "whitespace-normal" : "line-clamp-2",
          )}
        >
          {notification.description}
        </p>
        <div className="flex flex-wrap items-center gap-1.5 pt-1">
          <Badge variant="outline" className="rounded-md">
            {notification.scopeLabel}
          </Badge>
          {isPage && (
            <Badge
              variant="outline"
              className={cn(
                "rounded-md",
                notification.lifecycle === "active"
                  ? "border-warning/30 bg-warning/15 text-warning"
                  : undefined,
              )}
            >
              {formatLifecycleLabel(notification.lifecycle, notification.resolvedAt)}
            </Badge>
          )}
        </div>
      </div>
    </Link>
  );
}
