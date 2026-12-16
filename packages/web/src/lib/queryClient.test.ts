import { describe, expect, it } from "vitest";
import { ApiError } from "./api";
import { queryRetryDelay, rateLimitDelayMs, shouldRetryQuery } from "./queryClient";

const rateLimited = (retryAfter?: unknown) =>
  new ApiError("Rate Limited", 429, retryAfter === undefined ? null : { code: "rate_limit_exceeded", retry_after: retryAfter });

describe("query retry policy", () => {
  it("waits for the API's retry_after on a 429, capped at 10 s", () => {
    expect(rateLimitDelayMs(rateLimited(4))).toBe(4000);
    expect(rateLimitDelayMs(rateLimited(60))).toBe(10_000);
    expect(rateLimitDelayMs(rateLimited())).toBe(1000);
    expect(rateLimitDelayMs(rateLimited("soon"))).toBe(1000);
  });

  it("retries a 429 up to three times", () => {
    expect(shouldRetryQuery(2, rateLimited(3))).toBe(true);
    expect(shouldRetryQuery(3, rateLimited(3))).toBe(false);
    expect(queryRetryDelay(1, rateLimited(3))).toBe(3000);
  });

  it("keeps one quick retry for other errors and none for 403/404", () => {
    const serverError = new ApiError("Server error", 500);

    expect(shouldRetryQuery(0, serverError)).toBe(true);
    expect(shouldRetryQuery(1, serverError)).toBe(false);
    expect(queryRetryDelay(0, serverError)).toBe(500);
    expect(shouldRetryQuery(0, new ApiError("Forbidden", 403))).toBe(false);
    expect(shouldRetryQuery(0, new ApiError("Not found", 404))).toBe(false);
  });
});
