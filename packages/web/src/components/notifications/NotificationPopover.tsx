import { useState, type ReactNode } from "react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { NotificationBellIcon } from "@/components/icons";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import { Separator } from "@/components/ui/separator";
import { Skeleton } from "@/components/ui/skeleton";
import { useNotifications } from "@/contexts/NotificationsContext";
import { formatUnreadBadge, POPOVER_LIMIT } from "@/lib/notifications";
import { AppRoutes } from "@/lib/routes";
import { NotificationEmptyState } from "./NotificationEmptyState";
import { NotificationRow } from "./NotificationRow";

function UnreadBadge({ count }: { count: number }) {
  const label = formatUnreadBadge(count);
  if (!label) return null;
  return (
    <span
      data-slot="unread-badge"
      className="absolute -top-3.5 -right-2.5 z-10 flex h-5 min-w-5 items-center justify-center rounded-md bg-unread-badge px-0.5 type-caption leading-none font-medium tabular-nums text-unread-badge-foreground"
      aria-hidden
    >
      {label}
    </span>
  );
}

function PopoverSkeleton() {
  return (
    <div className="space-y-3 p-4" data-testid="notification-popover-skeleton">
      {Array.from({ length: 3 }).map((_, index) => (
        <div key={index} className="flex gap-3">
          <Skeleton className="size-4 rounded-sm" />
          <div className="flex-1 space-y-2">
            <Skeleton className="h-4 w-3/4" />
            <Skeleton className="h-3 w-full" />
          </div>
        </div>
      ))}
    </div>
  );
}

export function NotificationPopover() {
  const {
    notifications,
    unreadCount,
    status,
    markAsRead,
    markAllAsRead,
    retry,
  } = useNotifications();
  const [open, setOpen] = useState(false);
  const preview = [...notifications]
    .sort((a, b) => b.timestamp - a.timestamp)
    .slice(0, POPOVER_LIMIT);

  const triggerLabel =
    unreadCount > 0
      ? `Notifications, ${formatUnreadBadge(unreadCount)} unread`
      : "Notifications";

  const closeAndMarkRead = (id: string) => {
    markAsRead(id);
    setOpen(false);
  };

  let body: ReactNode;
  if (status === "loading") {
    body = <PopoverSkeleton />;
  } else if (status === "error") {
    body = <NotificationEmptyState variant="error" compact onRetry={retry} />;
  } else if (notifications.length === 0) {
    body = <NotificationEmptyState variant="never" compact />;
  } else if (unreadCount === 0) {
    body = <NotificationEmptyState variant="caught-up" compact />;
  } else {
    body = (
      <div className="max-h-80 overflow-y-auto py-1">
        {preview.map((notification) => (
          <NotificationRow
            key={notification.id}
            notification={notification}
            density="popover"
            onSelect={(item) => closeAndMarkRead(item.id)}
          />
        ))}
      </div>
    );
  }

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          className="relative size-8 overflow-visible"
          aria-label={triggerLabel}
        >
          <span className="relative inline-flex size-4">
            <NotificationBellIcon className="size-4" />
            <UnreadBadge count={unreadCount} />
          </span>
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-96 p-0">
        <div className="flex items-center justify-between px-4 py-3">
          <p className="type-label text-foreground">Notifications</p>
          {unreadCount > 0 && status === "success" && (
            <Button
              variant="ghost"
              size="sm"
              className="h-auto p-0 font-bold text-foreground hover:text-foreground"
              onClick={markAllAsRead}
            >
              Mark all read
            </Button>
          )}
        </div>
        <Separator />
        {body}
        <Separator />
        <div className="px-2 py-2">
          <Button variant="ghost" size="sm" className="w-full" asChild>
            <Link to={AppRoutes.notifications} onClick={() => setOpen(false)}>
              View all notifications
            </Link>
          </Button>
        </div>
      </PopoverContent>
    </Popover>
  );
}
