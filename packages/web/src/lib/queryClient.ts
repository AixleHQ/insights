import { QueryClient } from "@tanstack/react-query";
import { ApiError } from "./api";

const DEFAULT_RETRY_DELAY_MS = 500;
const MAX_RATE_LIMIT_DELAY_MS = 10_000;
const RATE_LIMIT_RETRIES = 3;

/**
 * Delay before retrying a 429 (FLOW-356): the API sends `retry_after` (seconds to the
 * end of its 10 s window). Retrying sooner only lands in the same window again.
 */
export function rateLimitDelayMs(error: unknown): number | null {
  if (!(error instanceof ApiError) || error.status !== 429) return null;

  const data = error.data as { retry_after?: unknown } | null;
  const seconds = typeof data?.retry_after === "number" ? data.retry_after : 1;
  return Math.min(Math.max(seconds, 1) * 1000, MAX_RATE_LIMIT_DELAY_MS);
}

export function shouldRetryQuery(failureCount: number, error: unknown): boolean {
  // Never retry on authorization or not-found errors — these are definitive
  if (error instanceof ApiError && (error.status === 403 || error.status === 404)) {
    return false;
  }
  if (rateLimitDelayMs(error) !== null) return failureCount < RATE_LIMIT_RETRIES;

  return failureCount < 1;
}

export function queryRetryDelay(_attempt: number, error: unknown): number {
  return rateLimitDelayMs(error) ?? DEFAULT_RETRY_DELAY_MS;
}

export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 1000 * 60, // 1 minute
      retry: shouldRetryQuery,
      retryDelay: queryRetryDelay,
      refetchOnWindowFocus: false,
    },
  },
});
