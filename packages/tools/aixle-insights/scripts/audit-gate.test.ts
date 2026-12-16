import { describe, expect, it } from "vitest";
// @ts-expect-error plain .mjs script without type declarations
import { evaluate, EXEMPT } from "./audit-gate.mjs";

const ID = "GHSA-fc5q-39xc-vjpf";
const exemptions = { [ID]: { expires: "2026-12-31", reason: "test" } };
const TODAY = "2026-11-17";

const advisory = (id: string, name: string, severity: string) => ({
  source: 1,
  name,
  title: `${name} advisory`,
  url: `https://github.com/advisories/${id}`,
  severity,
});

const picomatchChain = () => ({
  vulnerabilities: {
    picomatch: { name: "picomatch", severity: "high", via: [advisory(ID, "picomatch", "high")] },
    fdir: { name: "fdir", severity: "high", via: ["picomatch"] },
    vite: { name: "vite", severity: "high", via: ["picomatch", "tinyglobby"] },
  },
});

describe("audit-gate evaluate", () => {
  it("passes a clean audit", () => {
    const r = evaluate({ vulnerabilities: {} }, exemptions, TODAY);
    expect(r.failures).toEqual([]);
    expect(r.notices.join("\n")).toContain("stale exemption GHSA-fc5q-39xc-vjpf");
  });

  it("excuses only the exempt advisory chain", () => {
    const r = evaluate(picomatchChain(), exemptions, TODAY);
    expect(r).toEqual({ ok: true, failures: [], notices: [] });
  });

  it("still fails on an unrelated high advisory next to the exempt one", () => {
    const audit = picomatchChain();
    audit.vulnerabilities["other"] = { name: "other", severity: "high", via: [advisory("GHSA-aaaa-bbbb-cccc", "other", "high")] };
    const r = evaluate(audit, exemptions, TODAY);
    expect(r.ok).toBe(false);
    expect(r.failures.join("\n")).toContain("GHSA-aaaa-bbbb-cccc");
  });

  it("does not excuse by package name: a different advisory on picomatch fails", () => {
    const audit = { vulnerabilities: { picomatch: { name: "picomatch", severity: "critical", via: [advisory("GHSA-zzzz-zzzz-zzzz", "picomatch", "critical")] } } };
    expect(evaluate(audit, exemptions, TODAY).ok).toBe(false);
  });

  it("ignores moderate advisories (level stays high)", () => {
    const audit = { vulnerabilities: { m: { name: "m", severity: "moderate", via: [advisory("GHSA-mmmm-mmmm-mmmm", "m", "moderate")] } } };
    expect(evaluate(audit, {}, TODAY).ok).toBe(true);
  });

  it("fails after the expiry date, naming advisory and date", () => {
    const r = evaluate(picomatchChain(), exemptions, "2027-01-01");
    expect(r.ok).toBe(false);
    expect(r.failures.join("\n")).toContain(`${ID} exemption expired on 2026-12-31`);
  });

  it("passes on the expiry day itself", () => {
    expect(evaluate(picomatchChain(), exemptions, "2026-12-31").ok).toBe(true);
  });

  it("prints a stale-exemption notice and passes when the advisory is gone", () => {
    const r = evaluate({ vulnerabilities: {} }, exemptions, TODAY);
    expect(r.ok).toBe(true);
    expect(r.notices).toHaveLength(1);
    expect(r.notices[0]).toContain("remove it");
  });

  it("fails on an npm audit error payload", () => {
    const r = evaluate({ error: { code: "ENOTFOUND", summary: "audit endpoint unreachable" } }, exemptions, TODAY);
    expect(r.ok).toBe(false);
    expect(r.failures[0]).toContain("audit endpoint unreachable");
  });

  it("fails on non-object or vulnerability-less output", () => {
    expect(evaluate(null, exemptions, TODAY).ok).toBe(false);
    expect(evaluate([], exemptions, TODAY).ok).toBe(false);
    expect(evaluate({}, exemptions, TODAY).ok).toBe(false);
  });

  it("ships no expired EXEMPT entry (each has an ISO expires that is not past)", () => {
    const today = new Date().toISOString().slice(0, 10);
    for (const [id, entry] of Object.entries(EXEMPT) as [string, { expires: string }][]) {
      expect(entry.expires, id).toMatch(/^\d{4}-\d{2}-\d{2}$/);
      expect(entry.expires >= today, `${id} expired`).toBe(true);
    }
  });

  it("with an empty EXEMPT, an unexempted critical advisory fails and a clean audit passes", () => {
    const crossSpawn = {
      vulnerabilities: {
        "cross-spawn": {
          name: "cross-spawn",
          severity: "critical",
          via: [advisory("GHSA-ghv9-86vm-4v8m", "cross-spawn", "critical")],
        },
      },
    };
    const bad = evaluate(crossSpawn, {}, TODAY);
    expect(bad.ok).toBe(false);
    expect(bad.failures.join("\n")).toContain("GHSA-ghv9-86vm-4v8m");
    expect(bad.failures.join("\n")).toContain("not exempt");
    const clean = evaluate({ vulnerabilities: {} }, {}, TODAY);
    expect(clean.ok).toBe(true);
    expect(clean.notices).toEqual([]);
  });
});
