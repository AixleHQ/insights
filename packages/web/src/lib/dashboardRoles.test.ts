import { describe, it, expect } from "vitest";
import { getViewerStatus } from "./dashboardRoles";

const p = (...roles: (string | null)[]) =>
  roles.map((currentUserRole) => ({ currentUserRole })) as { currentUserRole: "owner" | "member" | "viewer" | null }[];

describe("getViewerStatus", () => {
  it.each([
    ["org viewer, projects loading", "viewer", undefined, "viewer"],
    ["org viewer, owner project", "viewer", p("owner"), "viewer"],
    ["org owner, projects loading", "owner", undefined, "not-viewer"],
    ["org owner, all viewer projects", "owner", p("viewer"), "not-viewer"],
    ["member, loading", "member", undefined, "loading"],
    ["member, all viewer", "member", p("viewer", "viewer"), "viewer"],
    ["member, mixed", "member", p("viewer", "member"), "not-viewer"],
    ["member, viewer + owner", "member", p("viewer", "owner"), "not-viewer"],
    ["member, no projects", "member", p(), "not-viewer"],
    ["member, null project role", "member", p(null), "not-viewer"],
    ["no role, empty projects", null, p(), "not-viewer"],
  ] as const)("%s", (_n, orgRole, projects, expected) => {
    expect(getViewerStatus({ orgRole, projects: projects as never, projectsLoading: true })).toBe(expected);
  });

  it("member with no project data and no query in flight (disabled or errored) is not a viewer", () => {
    expect(getViewerStatus({ orgRole: "member", projects: undefined, projectsLoading: false })).toBe("not-viewer");
    expect(getViewerStatus({ orgRole: "member", projects: undefined })).toBe("not-viewer");
  });
});
