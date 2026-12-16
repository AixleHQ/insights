import { createContext, useContext, useState, useEffect, useCallback } from "react";
import type { ReactNode } from "react";
import { useLocation } from "react-router-dom";
import { useOrg } from "./OrgContext";
import { useWebSocket } from "@/hooks/useWebSocket";
import { config } from "@/lib/config";
import {
  buildDemoNotifications,
  migrateNotifications,
  notificationHref,
  readNotificationDemoMode,
  type Notification,
} from "@/lib/notifications";

export type { Notification } from "@/lib/notifications";

export type NotificationsStatus = "loading" | "success" | "error";

interface NotificationsContextType {
  notifications: Notification[];
  unreadCount: number;
  status: NotificationsStatus;
  markAsRead: (id: string) => void;
  markAllAsRead: () => void;
  clearAll: () => void;
  retry: () => void;
}

const NotificationsContext = createContext<NotificationsContextType | undefined>(undefined);

// eslint-disable-next-line react-refresh/only-export-components
export function useNotifications() {
  const context = useContext(NotificationsContext);
  if (!context) {
    throw new Error("useNotifications must be used within a NotificationsProvider");
  }
  return context;
}

const MAX_NOTIFICATIONS = 50;

function readStoredNotifications(storageKey: string): {
  notifications: Notification[];
  status: NotificationsStatus;
} {
  try {
    const stored = localStorage.getItem(storageKey);
    return {
      notifications: stored ? migrateNotifications(JSON.parse(stored)) : [],
      status: "success",
    };
  } catch {
    return { notifications: [], status: "error" };
  }
}

export function NotificationsProvider({ children }: { children: ReactNode }) {
  const { currentOrg } = useOrg();
  const { search } = useLocation();
  const storageKey = `db90_notifications_${currentOrg?.id}`;

  const [notifications, setNotifications] = useState<Notification[]>(() => {
    return readStoredNotifications(storageKey).notifications;
  });
  const [status, setStatus] = useState<NotificationsStatus>(
    () => readStoredNotifications(storageKey).status,
  );

  const demoMode = readNotificationDemoMode(search, {
    isDev: import.meta.env.DEV,
    appEnv: config.appEnv,
  });

  const loadFromStorage = useCallback(() => {
    const next = readStoredNotifications(storageKey);
    setNotifications(next.notifications);
    setStatus(next.status);
  }, [storageKey]);

  // Sync to localStorage
  useEffect(() => {
    if (demoMode === "1" || demoMode === "error") return;
    if (currentOrg?.id && status !== "error") {
      localStorage.setItem(storageKey, JSON.stringify(notifications));
    }
  }, [notifications, storageKey, currentOrg?.id, status, demoMode]);

  // Reload when org changes. Demo query params win so visual QA is not
  // overwritten when OrgContext hydrates after the first paint.
  /* eslint-disable react-hooks/set-state-in-effect */
  useEffect(() => {
    if (demoMode === "1") {
      setNotifications(buildDemoNotifications());
      setStatus("success");
      return;
    }
    if (demoMode === "error") {
      setStatus("error");
      return;
    }
    if (currentOrg?.id) {
      loadFromStorage();
    }
  }, [currentOrg?.id, loadFromStorage, demoMode]);
  /* eslint-enable react-hooks/set-state-in-effect */

  const addNotification = useCallback(
    (notification: Omit<Notification, "id" | "read" | "timestamp"> & { id?: string }) => {
      const newNotification: Notification = {
        ...notification,
        id: notification.id ?? `${Date.now()}-${Math.random().toString(36).slice(2, 11)}`,
        read: false,
        timestamp: Date.now(),
        href: notification.href || notificationHref(notification.kind),
      };

      setNotifications((prev) => [newNotification, ...prev].slice(0, MAX_NOTIFICATIONS));
      setStatus("success");
    },
    [],
  );

  const handleAlert = useCallback(
    (data: unknown) => {
      const alert = data as { alert?: { title?: string; description?: string } };
      addNotification({
        title: alert.alert?.title || "Alert",
        description: alert.alert?.description || "New alert received",
        kind: "cost_alert",
        scopeKind: "org",
        scopeLabel: "Org-wide",
        lifecycle: "active",
        resolvedAt: null,
        href: notificationHref("cost_alert"),
      });
    },
    [addNotification],
  );

  // Subscribe to WebSocket alerts only — tool events are not inbox items.
  // TODO: Re-enable when ActionCable authentication is properly configured
  useWebSocket({
    autoConnect: false,
    onAlert: handleAlert,
  });

  const markAsRead = useCallback((id: string) => {
    setNotifications((prev) =>
      prev.map((n) => (n.id === id ? { ...n, read: true } : n)),
    );
  }, []);

  const markAllAsRead = useCallback(() => {
    setNotifications((prev) => prev.map((n) => ({ ...n, read: true })));
  }, []);

  const clearAll = useCallback(() => {
    setNotifications([]);
  }, []);

  const unreadCount = notifications.filter((n) => !n.read).length;

  return (
    <NotificationsContext.Provider
      value={{
        notifications,
        unreadCount,
        status,
        markAsRead,
        markAllAsRead,
        clearAll,
        retry: loadFromStorage,
      }}
    >
      {children}
    </NotificationsContext.Provider>
  );
}
