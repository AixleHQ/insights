import { describe, it, expect } from "vitest";
import { canViewEventPrompt, showEventsUserColumn } from "./eventAccess";

describe("eventAccess", () => {
  describe("canViewEventPrompt", () => {
    it("allows organization owners", () => {
      expect(canViewEventPrompt("owner")).toBe(true);
    });

    it("allows global admins even without owner role", () => {
      expect(canViewEventPrompt("member", true)).toBe(true);
      expect(canViewEventPrompt(null, true)).toBe(true);
    });

    it("denies members, viewers, and admins-by-name without global flag", () => {
      expect(canViewEventPrompt("member")).toBe(false);
      expect(canViewEventPrompt("viewer")).toBe(false);
      expect(canViewEventPrompt("admin")).toBe(false);
    });

    it("denies null or undefined roles", () => {
      expect(canViewEventPrompt(null)).toBe(false);
      expect(canViewEventPrompt(undefined)).toBe(false);
    });
  });

  describe("project owner (PO)", () => {
    it("allows prompt text and the User column when the user owns the project", () => {
      expect(canViewEventPrompt("member", false, true)).toBe(true);
      expect(showEventsUserColumn("member", true)).toBe(true);
    });

    it("still denies a plain member who does not own the project", () => {
      expect(canViewEventPrompt("member", false, false)).toBe(false);
      expect(showEventsUserColumn("member", false)).toBe(false);
    });
  });

  describe("project viewer (V)", () => {
    it("allows prompt text and the User column for a viewed project", () => {
      expect(canViewEventPrompt("viewer", false, true)).toBe(true);
      expect(showEventsUserColumn("viewer", true)).toBe(true);
    });

    it("denies a viewer outside the viewed project", () => {
      expect(canViewEventPrompt("viewer", false, false)).toBe(false);
      expect(showEventsUserColumn("viewer", false)).toBe(false);
    });
  });

  describe("showEventsUserColumn", () => {
    it("matches canViewEventPrompt (owner only)", () => {
      expect(showEventsUserColumn("owner")).toBe(true);
      expect(showEventsUserColumn("member")).toBe(false);
      expect(showEventsUserColumn(null)).toBe(false);
    });

    it("shows the column to a project owner without an org role", () => {
      expect(showEventsUserColumn(null, true)).toBe(true);
      expect(showEventsUserColumn("owner", false)).toBe(true);
    });
  });
});
