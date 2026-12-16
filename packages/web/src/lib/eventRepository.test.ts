import { describe, expect, it } from "vitest";
import { eventRepositoryDisplay } from "./eventRepository";

describe("eventRepositoryDisplay", () => {
  it("prefers the linked repository over repo_name", () => {
    expect(
      eventRepositoryDisplay({
        repository: { fullName: "acme/widget", url: "https://github.com/acme/widget" },
        metadata: { repo_name: "acme/other" },
      }),
    ).toEqual({
      label: "acme/widget",
      href: "https://github.com/acme/widget",
    });
  });

  it("falls back to metadata.repo_name when no linked repository", () => {
    expect(
      eventRepositoryDisplay({ metadata: { repo_name: "acme/demo" } }),
    ).toEqual({ label: "acme/demo" });
  });

  it("returns null when the event has no linked repository and no repo_name", () => {
    expect(eventRepositoryDisplay({ repository: null, metadata: {} })).toBeNull();
  });

  it("does not use local workspace paths as a repository", () => {
    expect(
      eventRepositoryDisplay({
        metadata: { workspace: "/Users/dev/insights", cwd: "/tmp/repo" },
      }),
    ).toBeNull();
  });
});
