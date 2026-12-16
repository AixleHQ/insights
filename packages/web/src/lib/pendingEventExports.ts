/**
 * Persists queued events exports in localStorage so a page reload or a
 * closed tab does not lose the job. The server keeps the finished CSV for 24 hours.
 */

export interface PendingEventExport {
  jobId: string;
  filename: string;
  createdAt: number;
}

const STORAGE_PREFIX = "pending_event_exports:";
const MAX_AGE_MS = 24 * 60 * 60 * 1000;

const storageKey = (orgId: string) => `${STORAGE_PREFIX}${orgId}`;

function write(orgId: string, entries: PendingEventExport[]): void {
  try {
    if (entries.length === 0) localStorage.removeItem(storageKey(orgId));
    else localStorage.setItem(storageKey(orgId), JSON.stringify(entries));
  } catch {
    // storage unavailable (private mode, quota): resume just won't work
  }
}

export function getPendingEventExports(orgId: string): PendingEventExport[] {
  try {
    const parsed: unknown = JSON.parse(localStorage.getItem(storageKey(orgId)) ?? "[]");
    if (!Array.isArray(parsed)) return [];
    const now = Date.now();
    return parsed.filter(
      (e): e is PendingEventExport =>
        typeof e?.jobId === "string" &&
        typeof e?.filename === "string" &&
        typeof e?.createdAt === "number" &&
        now - e.createdAt < MAX_AGE_MS,
    );
  } catch {
    return [];
  }
}

export function addPendingEventExport(orgId: string, entry: Omit<PendingEventExport, "createdAt">): void {
  const rest = getPendingEventExports(orgId).filter((e) => e.jobId !== entry.jobId);
  write(orgId, [...rest, { ...entry, createdAt: Date.now() }]);
}

export function removePendingEventExport(orgId: string, jobId: string): void {
  write(orgId, getPendingEventExports(orgId).filter((e) => e.jobId !== jobId));
}
