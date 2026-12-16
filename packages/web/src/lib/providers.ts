export type IntegrationScope = "org" | "project" | "persona";

export type IntegrationProvider =
  | "github"
  | "gitlab"
  | "bitbucket"
  | "jira"
  | "linear"
  | "slack"
  | "figma"
  | "claude"
  | "claude-code"
  | "anthropic"
  | "openai"
  | "openrouter"
  | "gemini"
  | "cursor"
  | "github_copilot"
  | "email_invoice"
  | "aixle_flow"
  | "google"
  | "bedrock"
  | "otel";

/**
 * Push-based providers: clients send data to us, nothing is polled or probed,
 * so sync/test actions and sync status UI don't apply. Keep in sync with
 * OrganizationConnectorsController::NO_SYNC_CONNECTOR_TYPES.
 */
export const NO_SYNC_PROVIDERS: readonly IntegrationProvider[] = ["otel"];

export const supportsSync = (provider: IntegrationProvider): boolean =>
  !NO_SYNC_PROVIDERS.includes(provider);

export interface ProviderInfo {
  id: IntegrationProvider;
  name: string;
  description: string;
  category: "code" | "project" | "ai" | "design" | "communication" | "billing";
  features: string[];
  available: boolean;
  comingSoon?: boolean;
  inputLabel?: string;
  inputPlaceholder?: string;
  connectSheet?: "webhook";
  scope: IntegrationScope;
  /** When true, multiple connectors of this provider are allowed per org. */
  multiInstance?: boolean;
}

export const availableProviders: ProviderInfo[] = [
  // Code Hosting / Version Control
  {
    id: "github",
    name: "GitHub",
    description: "Connect repositories, pull requests, and commits",
    category: "code",
    scope: "project",
    features: [
      "Repository tracking",
      "Pull request events",
      "Commit monitoring",
      "Copilot usage analytics",
    ],
    available: true,
    multiInstance: true,
  },
  {
    id: "gitlab",
    name: "GitLab",
    description: "Connect projects, merge requests, and pipelines",
    category: "code",
    scope: "project",
    features: [
      "Project tracking",
      "Merge request events",
      "Pipeline monitoring",
      "CI/CD analytics",
    ],
    available: true,
    multiInstance: true,
  },
  {
    id: "bitbucket",
    name: "Bitbucket",
    description: "Connect workspaces, repositories, pull requests, and pipelines",
    category: "code",
    scope: "project",
    features: [
      "Workspace sync",
      "Repository tracking",
      "Pull request events",
      "Commit monitoring",
      "Pipeline monitoring",
    ],
    available: true,
    multiInstance: true,
  },

  // Project Management
  {
    id: "jira",
    name: "Jira",
    description: "Connect issues and projects for context",
    category: "project",
    scope: "org",
    features: ["Issue tracking", "Project context", "Sprint monitoring"],
    available: true,
    multiInstance: true,
  },
  {
    id: "linear",
    name: "Linear",
    description: "Connect teams, projects, issues, and cycles",
    category: "project",
    scope: "org",
    features: ["Team sync", "Project context", "Issue throughput", "Cycle monitoring"],
    available: true,
    multiInstance: true,
  },

  // AI / LLM Providers
  {
    id: "claude",
    name: "Claude",
    description: "Track Claude API usage and conversations",
    category: "ai",
    scope: "org",
    features: [
      "API usage tracking",
      "Token consumption",
      "Cost analytics",
      "Model usage breakdown",
    ],
    available: false,
    comingSoon: true,
  },
  {
    id: "anthropic",
    name: "Anthropic API",
    description: "Track Anthropic API usage, costs, and model analytics",
    category: "ai",
    scope: "org",
    features: [
      "API key management",
      "Usage monitoring",
      "Cost tracking",
      "Rate limit visibility",
    ],
    available: true,
  },
  {
    id: "openai",
    name: "OpenAI",
    description: "Track OpenAI API usage and costs",
    category: "ai",
    scope: "org",
    features: [
      "API usage tracking",
      "GPT model analytics",
      "Token consumption",
      "Cost breakdown",
    ],
    available: true,
    inputPlaceholder: "sk-admin-...",
    multiInstance: true,
  },
  {
    id: "openrouter",
    name: "OpenRouter",
    description: "Multi-model AI gateway tracking",
    category: "ai",
    scope: "org",
    features: [
      "Multi-provider analytics",
      "Model comparison",
      "Cost optimization",
      "Usage patterns",
    ],
    available: true,
    multiInstance: true,
  },
  {
    id: "gemini",
    name: "Gemini",
    description: "Track Google Gemini API usage",
    category: "ai",
    scope: "org",
    features: [
      "API usage tracking",
      "Model analytics",
      "Token consumption",
      "Cost breakdown",
    ],
    available: true,
  },
  {
    id: "cursor",
    name: "Cursor",
    description: "Track Cursor Teams seat usage and spend",
    category: "ai",
    scope: "org",
    features: ["Seat count tracking", "Usage-based overage", "Daily sync"],
    available: true,
    inputLabel: "Admin API Key",
    inputPlaceholder: "key_...",
  },
  {
    id: "github_copilot",
    name: "GitHub Copilot",
    description: "Track real Copilot seat counts, suggestion acceptance rates, and daily active users via the GitHub API",
    category: "ai",
    scope: "org",
    features: [
      "Seat count & active users",
      "Acceptance rate tracking",
      "Lines suggested vs accepted",
      "Daily sync from GitHub API",
    ],
    available: true,
  },
  {
    id: "bedrock",
    name: "Amazon Bedrock",
    description: "Track Bedrock model-invocation usage",
    category: "ai",
    scope: "org",
    features: [
      "CloudWatch usage ingestion",
    ],
    available: true,
  },
  {
    id: "otel",
    name: "OpenTelemetry (OTLP)",
    description: "Accept OpenTelemetry (OTLP) usage telemetry as an ingest channel. Claude Code, Cursor, Codex and Gemini CLI are recognised by their own event vocabularies; anything else is still accepted and recorded as a generic event.",
    category: "ai",
    scope: "org",
    features: [
      "One ingest token for the whole organization",
      "Richer per-action event data than the CLI package scan",
      "No filesystem access required",
      "Deduplicated against the CLI package channel (Claude Code today)",
    ],
    available: true,
  },

  // Design
  {
    id: "figma",
    name: "Figma",
    description: "Track AI features in Figma",
    category: "design",
    scope: "org",
    features: [
      "AI plugin usage",
      "Design generation",
      "Collaboration insights",
    ],
    available: false,
    comingSoon: true,
  },

  // Billing
  {
    id: "email_invoice",
    name: "Email Invoices",
    description: "Forward Anthropic/Claude billing emails to a dedicated inbox — invoices are parsed automatically for seat and usage cost tracking",
    category: "billing",
    scope: "org",
    features: [
      "Dedicated forwarding address",
      "Automatic invoice ingest",
      "Seat & usage cost parsing",
      "No API key required",
    ],
    available: true,
    multiInstance: true,
  },

  // Aixle Flow usage export (owner / super admin only — filtered in pages/Integrations.tsx)
  {
    id: "aixle_flow",
    name: "Aixle Flow",
    description: "Receive usage data from Aixle Flow companies with a one-time pairing code",
    category: "ai",
    scope: "org",
    features: [
      "One-time pairing code",
      "Per-company connections",
      "Revoke at any time",
    ],
    available: true,
    multiInstance: true,
  },

  // Communication
  {
    id: "slack",
    name: "Slack",
    description: "Receive alerts and notifications",
    category: "communication",
    scope: "org",
    features: ["Alert notifications", "Usage summaries", "Bot commands"],
    available: true,
  },
];

export const categoryLabels: Record<ProviderInfo["category"], string> = {
  code: "Code Hosting",
  project: "Project Management",
  ai: "AI Tools",
  design: "Design",
  billing: "Billing",
  communication: "Communication",
};
