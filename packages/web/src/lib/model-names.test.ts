import { describe, expect, it } from "vitest";
import { getModelDisplayName } from "./model-names";

describe("getModelDisplayName", () => {
  it.each([
    ["anthropic/claude-sonnet-5", "Claude Sonnet 5"],
    ["claude-sonnet-4-5", "Claude Sonnet 4.5"],
    ["claude-sonnet-4-5-20250929", "Claude Sonnet 4.5"],
    ["anthropic/claude-sonnet-4-5", "Claude Sonnet 4.5"],
    ["claude-3-5-sonnet-20241022", "Claude Sonnet 3.5"],
    ["claude-opus-4", "Claude Opus 4"],
    ["openai/gpt-4.1", "GPT-4.1"],
    ["gpt-4.1-mini", "GPT-4.1 mini"],
    ["gpt-4o", "GPT-4o"],
    ["anthropic/claude-sonnet-4.5", "Claude Sonnet 4.5"],
    ["claude-haiku-4-5", "Claude Haiku 4.5"],
    ["gpt-4o-2024-08-06", "GPT-4o"],
    ["openai/gpt-4o-mini", "GPT-4o mini"],
    ["claude-opus-5-5", "Claude Opus 5.5"],
    ["gemini-2.5-pro", "Gemini 2.5 Pro"],
    ["some-model", "some-model"],
    ["acme/some-model", "some-model"],
    ["unknown", "Unknown model"],
    ["UNKNOWN", "Unknown model"],
    ["", "Unknown model"],
    ["Other", "Other"],
    ["other models", "Other"],
  ])("maps %s to %s", (id, expected) => {
    expect(getModelDisplayName(id)).toBe(expected);
  });

  it("handles null and undefined", () => {
    expect(getModelDisplayName(null)).toBe("Unknown model");
    expect(getModelDisplayName(undefined)).toBe("Unknown model");
  });

  it("uses the API hint only when the map has no match", () => {
    expect(getModelDisplayName("some-model", "acme/some-model")).toBe("some-model");
    expect(getModelDisplayName("claude-sonnet-4-5", "whatever")).toBe("Claude Sonnet 4.5");
  });
});
