import { describe, it, expect } from "vitest";
import {
  AUDIT_ACTION_LABELS,
  AUDIT_ACTION_OPTIONS,
  SCOPE_AUDIT_ACTION_KEYS,
  SCOPE_AUDIT_ACTION_OPTIONS,
  getAuditActionLabel,
} from "./audit-actions";

const AIXLE_FLOW_LABELS: [string, string][] = [
  ["aixle_flow_pairing_code_issued", "Aixle Flow Pairing Code Issued"],
  ["aixle_flow_connected", "Aixle Flow Connected"],
  ["aixle_flow_reconnected", "Aixle Flow Reconnected"],
  ["aixle_flow_secret_rotated", "Aixle Flow Secret Rotated"],
  ["aixle_flow_disconnected_by_partner", "Aixle Flow Disconnected by Partner"],
  ["aixle_flow_revoked_by_owner", "Aixle Flow Revoked by Owner"],
];

describe("AUDIT_ACTION_LABELS", () => {
  it("maps every expected action to a human-readable label", () => {
    const expectedActions = [
      "project.create",
      "project.delete",
      "settings.create",
      "settings.update",
      "settings.delete",
      "connector.create",
      "connector.update",
      "connector.delete",
      "connector.test",
      "connector.sync",
      "member.invited",
      "member.role_changed",
      "member.removed",
      "impersonation.started",
      "impersonation.ended",
      ...AIXLE_FLOW_LABELS.map(([action]) => action),
    ];

    for (const action of expectedActions) {
      expect(AUDIT_ACTION_LABELS[action]).toBeDefined();
      expect(typeof AUDIT_ACTION_LABELS[action]).toBe("string");
      expect(AUDIT_ACTION_LABELS[action].length).toBeGreaterThan(0);
    }
  });

  it("contains no empty labels", () => {
    for (const [key, label] of Object.entries(AUDIT_ACTION_LABELS)) {
      expect(label.trim(), `Label for "${key}" should not be empty`).not.toBe("");
    }
  });
});

describe("SCOPE_AUDIT_ACTION_OPTIONS", () => {
  it('starts with "All Actions" option', () => {
    expect(SCOPE_AUDIT_ACTION_OPTIONS[0]).toEqual({ value: "all", label: "All Actions" });
  });

  it("includes only organization/project scope actions", () => {
    expect(SCOPE_AUDIT_ACTION_OPTIONS).toHaveLength(SCOPE_AUDIT_ACTION_KEYS.length + 1);
    const values = SCOPE_AUDIT_ACTION_OPTIONS.slice(1).map((o) => o.value);
    expect(values).not.toContain("destroy");
    expect(values).toContain("settings.update");
  });

  it.each(AIXLE_FLOW_LABELS)("lists %s with label %s", (value, label) => {
    expect(SCOPE_AUDIT_ACTION_OPTIONS).toContainEqual({ value, label });
    expect(getAuditActionLabel(value)).toBe(label);
  });
});

describe("AUDIT_ACTION_OPTIONS", () => {
  it('starts with "All Actions" option', () => {
    expect(AUDIT_ACTION_OPTIONS[0]).toEqual({ value: "all", label: "All Actions" });
  });

  it("includes one option per action label plus All Actions", () => {
    const labelCount = Object.keys(AUDIT_ACTION_LABELS).length;
    expect(AUDIT_ACTION_OPTIONS).toHaveLength(labelCount + 1);
  });

  it("has value and label on every option", () => {
    for (const option of AUDIT_ACTION_OPTIONS) {
      expect(option).toHaveProperty("value");
      expect(option).toHaveProperty("label");
      expect(typeof option.value).toBe("string");
      expect(typeof option.label).toBe("string");
    }
  });

  it("derives option labels from AUDIT_ACTION_LABELS", () => {
    const derived = AUDIT_ACTION_OPTIONS.slice(1);
    for (const option of derived) {
      expect(AUDIT_ACTION_LABELS[option.value]).toBe(option.label);
    }
  });
});
