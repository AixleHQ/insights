#!/usr/bin/env node
// CI dependency-advisory gate for packages/tools (AIX-559, card #229).
//
// Equivalent to `npm audit --audit-level=high`, except that named advisory IDs
// may be excused until a fixed expiry date. The level is never lowered: only an
// advisory ID listed in EXEMPT is excused — never a package name or a severity.
// Anything else at high/critical fails, and so does an expired exemption, an
// `error` payload from npm, or output that is not JSON.
//
// The published dependency tree is audited by a separate CI step
// (`npm audit --omit=dev --audit-level=moderate`) that has no exemptions.
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

/**
 * Currently empty. To excuse an advisory add `"GHSA-xxxx": { expires: "YYYY-MM-DD", reason }`
 * (advisory ID only, never a package name); see ARD.md decision I.
 */
export const EXEMPT = {};

const BLOCKING = new Set(["high", "critical"]);

/** GHSA id from an advisory object's url, e.g. https://github.com/advisories/GHSA-xxxx. */
function advisoryId(advisory) {
  const match = /(GHSA-[a-z0-9-]+)\/?$/i.exec(String(advisory.url ?? ""));
  return match ? match[1] : `source-${advisory.source ?? "unknown"}`;
}

/**
 * Pure evaluation of `npm audit --json` output.
 * @param {unknown} audit parsed JSON
 * @param {Record<string, {expires: string, reason: string}>} exemptions
 * @param {string} today ISO date (YYYY-MM-DD)
 * @returns {{ ok: boolean, failures: string[], notices: string[] }}
 */
export function evaluate(audit, exemptions, today) {
  const failures = [];
  const notices = [];
  if (audit === null || typeof audit !== "object" || Array.isArray(audit)) {
    return { ok: false, failures: ["npm audit output is not a JSON object"], notices };
  }
  if (audit.error) {
    const detail = typeof audit.error === "object" ? audit.error.summary ?? audit.error.code ?? "" : String(audit.error);
    return { ok: false, failures: [`npm audit returned an error: ${detail}`.trim()], notices };
  }
  if (audit.vulnerabilities === null || typeof audit.vulnerabilities !== "object") {
    return { ok: false, failures: ["npm audit output has no `vulnerabilities` object"], notices };
  }

  // Advisories are the object entries in `via`; string entries only name another
  // vulnerable package in the chain and are covered by that package's own entry.
  const advisories = new Map();
  for (const vuln of Object.values(audit.vulnerabilities)) {
    for (const via of vuln?.via ?? []) {
      if (via && typeof via === "object") advisories.set(advisoryId(via), via);
    }
  }

  for (const [id, advisory] of advisories) {
    if (!BLOCKING.has(advisory.severity)) continue;
    const exemption = Object.hasOwn(exemptions, id) ? exemptions[id] : undefined;
    if (!exemption) {
      failures.push(`${id} (${advisory.severity}, ${advisory.name}): ${advisory.title ?? "no title"} — not exempt`);
    } else if (today > exemption.expires) {
      failures.push(`${id} exemption expired on ${exemption.expires} — fix or renew it in scripts/audit-gate.mjs`);
    }
  }

  for (const id of Object.keys(exemptions)) {
    if (!advisories.has(id)) {
      notices.push(
        `stale exemption ${id}: npm audit no longer reports it (a patched version exists) — remove it from EXEMPT in scripts/audit-gate.mjs and bump the dependency`,
      );
    }
  }

  return { ok: failures.length === 0, failures, notices };
}

function main() {
  const run = spawnSync("npm", ["audit", "--json"], {
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
    shell: process.platform === "win32",
  });
  let audit;
  try {
    audit = JSON.parse(run.stdout);
  } catch {
    console.error(`audit-gate: npm audit did not return JSON (exit ${run.status}): ${(run.stderr || run.stdout || "").slice(0, 500)}`);
    process.exit(1);
  }
  const today = new Date().toISOString().slice(0, 10);
  const { ok, failures, notices } = evaluate(audit, EXEMPT, today);
  for (const notice of notices) console.warn(`audit-gate: NOTICE ${notice}`);
  for (const failure of failures) console.error(`audit-gate: FAIL ${failure}`);
  if (ok) console.log("audit-gate: no unexempted high or critical advisories");
  process.exit(ok ? 0 : 1);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
