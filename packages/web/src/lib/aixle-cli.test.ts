import { describe, it, expect, vi, afterEach } from "vitest"

async function loadModule() {
  vi.resetModules()
  return await import("./aixle-cli")
}

function setHostname(hostname: string) {
  // jsdom's window.location is not writable; redefining the property is the
  // supported way to stub it for a single assertion.
  Object.defineProperty(window, "location", {
    value: { ...window.location, hostname },
    writable: true,
    configurable: true,
  })
}

const originalLocation = window.location

describe("resolveAixleChannelTarget", () => {
  it("uses the plain package spec for the stable channel", async () => {
    const { resolveAixleChannelTarget } = await loadModule()
    expect(resolveAixleChannelTarget("stable").packageSpec).toBe("@aixle/insights")
  })

  it("uses the @staging dist-tag for the staging channel", async () => {
    const { resolveAixleChannelTarget } = await loadModule()
    expect(resolveAixleChannelTarget("staging").packageSpec).toBe("@aixle/insights@staging")
  })

  // This asserts the CURRENT phase, deliberately. Production is not live yet, so both
  // channels point at the environment serving the sheet and differ only by npm package.
  // When `stable` is repointed at the production host, this test SHOULD fail — that is
  // the signal to fill in the production target rather than a regression.
  it("currently resolves both channels to the same host and realm (pre-production)", async () => {
    const { resolveAixleChannelTarget } = await loadModule()
    const stable = resolveAixleChannelTarget("stable")
    const staging = resolveAixleChannelTarget("staging")
    expect(staging.host).toBe(stable.host)
    expect(staging.keycloakUrl).toBe(stable.keycloakUrl)
  })
})

describe("buildAixleInsightsInitCommand", () => {
  const orgId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

  it("includes --organization-id with the supplied org uuid", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    expect(buildAixleInsightsInitCommand(orgId, "stable")).toContain(
      `--organization-id ${orgId}`,
    )
  })

  it("uses the plain package spec for the stable channel", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    const cmd = buildAixleInsightsInitCommand(orgId, "stable")
    expect(cmd).toContain("npx -y @aixle/insights init")
    expect(cmd).not.toContain("@aixle/insights@staging")
  })

  it("emits the staging spec for the staging channel", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    expect(buildAixleInsightsInitCommand(orgId, "staging")).toContain(
      "npx -y @aixle/insights@staging init",
    )
  })

  it("always passes both --host and --keycloak-url", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    for (const channel of ["stable", "staging"] as const) {
      const cmd = buildAixleInsightsInitCommand(orgId, channel)
      expect(cmd).toContain("--host ")
      expect(cmd).toContain("--keycloak-url ")
    }
  })

  it("changes only the package spec between channels, not the flags", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    const stable = buildAixleInsightsInitCommand(orgId, "stable")
    const staging = buildAixleInsightsInitCommand(orgId, "staging")
    // Strip the differing spec; the remainder (flags + values) must be identical.
    expect(staging.replace("@aixle/insights@staging", "@aixle/insights")).toBe(stable)
  })
})

describe("defaultAixleChannel", () => {
  afterEach(() => {
    Object.defineProperty(window, "location", {
      value: originalLocation,
      writable: true,
      configurable: true,
    })
  })

  it("preselects staging when the sheet is served from a staging host", async () => {
    setHostname("staging.insights.example.com")
    const { defaultAixleChannel } = await loadModule()
    expect(defaultAixleChannel()).toBe("staging")
  })

  it("preselects stable on the production host", async () => {
    setHostname("insights.example.com")
    const { defaultAixleChannel } = await loadModule()
    expect(defaultAixleChannel()).toBe("stable")
  })

  it("preselects stable for local development", async () => {
    setHostname("localhost")
    const { defaultAixleChannel } = await loadModule()
    expect(defaultAixleChannel()).toBe("stable")
  })

  it("does not match a host that merely contains the word staging", async () => {
    setHostname("stagingfoo.example.com")
    const { defaultAixleChannel } = await loadModule()
    expect(defaultAixleChannel()).toBe("stable")
  })
})

describe("resolvedAixleChannel", () => {
  function setSearch(search: string) {
    Object.defineProperty(window, "location", {
      value: { ...window.location, search },
      writable: true,
      configurable: true,
    })
  }

  afterEach(() => {
    Object.defineProperty(window, "location", {
      value: originalLocation,
      writable: true,
      configurable: true,
    })
  })

  it("returns staging when ?channel=staging is in the URL", async () => {
    setSearch("?channel=staging")
    const { resolvedAixleChannel } = await loadModule()
    expect(resolvedAixleChannel()).toBe("staging")
  })

  it("returns stable when ?channel=stable is in the URL", async () => {
    setSearch("?channel=stable")
    const { resolvedAixleChannel } = await loadModule()
    expect(resolvedAixleChannel()).toBe("stable")
  })

  it("overrides hostname: staging host with ?channel=stable yields stable", async () => {
    setHostname("staging.insights.example.com")
    setSearch("?channel=stable")
    const { resolvedAixleChannel } = await loadModule()
    expect(resolvedAixleChannel()).toBe("stable")
  })

  it("falls back to defaultAixleChannel when no ?channel param is set", async () => {
    setHostname("staging.insights.example.com")
    setSearch("")
    const { resolvedAixleChannel } = await loadModule()
    expect(resolvedAixleChannel()).toBe("staging")
  })

  it("on a staging host, a call with only org id uses the staging spec", async () => {
    setHostname("staging.insights.example.com")
    setSearch("")
    const { buildAixleInsightsInitCommand } = await loadModule()
    expect(buildAixleInsightsInitCommand("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")).toContain("npx -y @aixle/insights@staging init")
  })

  it("ignores unknown channel values and falls back to hostname detection", async () => {
    setHostname("localhost")
    setSearch("?channel=nightly")
    const { resolvedAixleChannel } = await loadModule()
    expect(resolvedAixleChannel()).toBe("stable")
  })
})

describe("buildAixleInsightsInitCommand --tool-name", () => {
  it("appends --tool-name and keeps --organization-id", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    const cmd = buildAixleInsightsInitCommand("org-9", "stable", "cursor")
    expect(cmd).toContain("init --tool-name cursor --host ")
    expect(cmd).toContain("--organization-id org-9")
  })

  it("omits --tool-name when no tool is given", async () => {
    const { buildAixleInsightsInitCommand } = await loadModule()
    expect(buildAixleInsightsInitCommand("org-9", "stable")).not.toContain("--tool-name")
  })
})

describe("buildAixleInstallCommand", () => {
  it("carries --tool and --project-id but never a token or a user id", async () => {
    const { buildAixleInstallCommand } = await loadModule()
    const cmd = buildAixleInstallCommand({ tool: "gemini-cli", projectId: "p1" })
    expect(cmd).toContain("| sh -s -- --tool gemini-cli --host ")
    expect(cmd).toContain("--project-id p1")
    expect(cmd).not.toContain("--user-id")
    expect(cmd).not.toMatch(/token/i)
  })

  it("omits --project-id when none is given", async () => {
    const { buildAixleInstallCommand } = await loadModule()
    expect(buildAixleInstallCommand({ tool: "kiro" })).not.toContain("--project-id")
  })
})
