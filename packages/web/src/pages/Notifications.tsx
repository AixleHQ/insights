import { useMemo, useState, type ReactNode } from "react";
import { Link } from "react-router-dom";
import { CheckCheck, Settings } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Skeleton } from "@/components/ui/skeleton";
import { TabNav } from "@/components/ui/tab-nav";
import {
  NotificationEmptyState,
  NotificationRow,
} from "@/components/notifications";
import { useNotifications } from "@/contexts/NotificationsContext";
import {
  filterNotifications,
  groupNotificationsByDate,
  uniqueScopeOptions,
  NOTIFICATION_KIND_LABELS,
  NOTIFICATION_KINDS,
  type NotificationFilters,
  type NotificationKind,
} from "@/lib/notifications";
import { AppRoutes } from "@/lib/routes";

const READ_TABS = [
  { label: "All", key: "all" },
  { label: "Unread", key: "unread" },
];

const DEFAULT_FILTERS: NotificationFilters = {
  unreadOnly: false,
  kind: "all",
  scopeKey: "all",
};

function PageSkeleton() {
  return (
    <div className="space-y-6" data-testid="notifications-page-skeleton">
      {Array.from({ length: 2 }).map((_, groupIndex) => (
        <div key={groupIndex} className="space-y-2">
          <Skeleton className="h-4 w-20" />
          {Array.from({ length: 2 }).map((_, rowIndex) => (
            <Skeleton key={rowIndex} className="h-24 w-full rounded-lg" />
          ))}
        </div>
      ))}
    </div>
  );
}

export function Notifications() {
  const { notifications, unreadCount, status, markAsRead, markAllAsRead, retry } =
    useNotifications();
  const [filters, setFilters] = useState<NotificationFilters>(DEFAULT_FILTERS);

  const scopeOptions = useMemo(() => uniqueScopeOptions(notifications), [notifications]);
  const filtered = useMemo(
    () => filterNotifications(notifications, filters),
    [notifications, filters],
  );
  const groups = useMemo(() => groupNotificationsByDate(filtered), [filtered]);
  const typeOrScopeActive = filters.kind !== "all" || filters.scopeKey !== "all";

  const clearFilters = () => setFilters(DEFAULT_FILTERS);

  let body: ReactNode;
  if (status === "loading") {
    body = <PageSkeleton />;
  } else if (status === "error") {
    body = <NotificationEmptyState variant="error" onRetry={retry} />;
  } else if (notifications.length === 0) {
    body = <NotificationEmptyState variant="never" />;
  } else if (filtered.length === 0 && filters.unreadOnly && !typeOrScopeActive) {
    body = <NotificationEmptyState variant="caught-up" />;
  } else if (filtered.length === 0) {
    body = <NotificationEmptyState variant="filtered" onClearFilters={clearFilters} />;
  } else {
    body = (
      <div className="space-y-6">
        {groups.map((group) => (
          <section key={group.label} className="space-y-2">
            <h2 className="type-caption font-medium text-muted-foreground">{group.label}</h2>
            <div className="space-y-2">
              {group.notifications.map((notification) => (
                <NotificationRow
                  key={notification.id}
                  notification={notification}
                  onSelect={(item) => markAsRead(item.id)}
                />
              ))}
            </div>
          </section>
        ))}
      </div>
    );
  }

  return (
    <div className="mx-auto max-w-2xl space-y-6">
      <h1 className="type-h2">Notifications</h1>

      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex flex-wrap items-center gap-2">
          <TabNav
            tabs={READ_TABS}
            activeTab={filters.unreadOnly ? "unread" : "all"}
            variant="default"
            onChange={(key) =>
              setFilters((current) => ({ ...current, unreadOnly: key === "unread" }))
            }
          />
          <Select
            value={filters.kind}
            onValueChange={(value) =>
              setFilters((current) => ({
                ...current,
                kind: value as NotificationKind | "all",
              }))
            }
          >
            <SelectTrigger size="sm" aria-label="Filter by type">
              <SelectValue placeholder="All Types" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">All Types</SelectItem>
              {NOTIFICATION_KINDS.map((kind) => (
                <SelectItem key={kind} value={kind}>
                  {NOTIFICATION_KIND_LABELS[kind]}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
          <Select
            value={filters.scopeKey}
            onValueChange={(value) =>
              setFilters((current) => ({ ...current, scopeKey: value }))
            }
          >
            <SelectTrigger size="sm" aria-label="Filter by scope">
              <SelectValue placeholder="All Scopes" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">All Scopes</SelectItem>
              {scopeOptions.map((option) => (
                <SelectItem key={option.key} value={option.key}>
                  {option.label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <div className="flex items-center gap-2">
          <Button
            variant="outline"
            size="sm"
            onClick={markAllAsRead}
            disabled={unreadCount === 0}
          >
            <CheckCheck className="size-4" />
            Mark all read
          </Button>
          <Button variant="outline" size="icon-sm" asChild>
            <Link to={AppRoutes.settings.alerts} aria-label="Alert settings">
              <Settings className="size-4" />
            </Link>
          </Button>
        </div>
      </div>

      {body}
    </div>
  );
}
