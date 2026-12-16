import type { Notification } from "@/contexts/NotificationsContext";

export function groupByDate(
  notifications: Notification[],
  now: Date = new Date()
): { label: string; items: Notification[] }[] {
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1).getTime();

  const groups: Record<string, Notification[]> = {
    Today: [],
    Yesterday: [],
    Earlier: [],
  };

  for (const n of notifications) {
    const ts = n.timestamp;
    if (ts >= today) groups.Today.push(n);
    else if (ts >= yesterday) groups.Yesterday.push(n);
    else groups.Earlier.push(n);
  }

  return Object.entries(groups)
    .filter(([, items]) => items.length > 0)
    .map(([label, items]) => ({ label, items }));
}
