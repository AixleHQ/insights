import { useMemo, useState } from "react";
import { useOrg } from "@/contexts/OrgContext";
import { useMyToolStatus, useProjects } from "@/hooks/useApi";
import {
  buildAixleInsightsInitCommand,
  buildAixleInstallCommand,
  type AixleInitTool,
  type AixleInstallTool,
} from "@/lib/aixle-cli";
import type { MyToolStatus } from "@/lib/types";
import { toolStatus } from "@/lib/tool-status";
import { ToolAccounts } from "./ToolAccounts";
import { ToolSetupRow } from "@/components/profile/ToolSetupRow";
import { ToolsAdvancedSection } from "@/components/profile/ToolsAdvancedSection";
import { useCopyFlash } from "@/components/profile/useCopyFlash";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

type ToolDef =
  | { key: string; name: string; kind: "init"; tool: AixleInitTool }
  | { key: string; name: string; kind: "install"; tool: AixleInstallTool };

const TOOLS: ToolDef[] = [
  { key: "claude_code", name: "Claude Code", kind: "init", tool: "claude_code" },
  { key: "cursor", name: "Cursor", kind: "init", tool: "cursor" },
  { key: "codex", name: "Codex", kind: "install", tool: "codex" },
  { key: "gemini_cli", name: "Gemini CLI", kind: "install", tool: "gemini-cli" },
  { key: "kiro", name: "Kiro", kind: "install", tool: "kiro" },
];

function helperFor(def: ToolDef, hasProjects: boolean): string {
  if (def.kind === "init") {
    return `Run on the machine where you use ${def.name}. A one-time Keycloak login connects it — no token to copy.`;
  }
  const base = `Run on the machine where you use ${def.name}. The installer asks for your ingest token on the terminal; it is never part of the command.`;
  return hasProjects ? base : `${base} The installer will ask which project to use.`;
}

export function SettingsToolsSection() {
  const { currentOrg, currentRole } = useOrg();
  const orgId = currentOrg?.id ?? "";
  // Viewers are read-only: no commands, no status, no token access (AIX-503).
  const canContribute = currentRole === "owner" || currentRole === "member";

  const { data: projects } = useProjects(canContribute ? orgId : "");
  const statusQuery = useMyToolStatus(orgId, canContribute);
  const { copiedKey, failedKey, copy } = useCopyFlash();

  const [pickedProjectId, setPickedProjectId] = useState("");
  // Falls back to the first project when the pick is gone (org switch / deleted project).
  const selectedProject =
    projects?.find((p) => p.id === pickedProjectId) ?? projects?.[0] ?? null;
  const projectId = selectedProject?.id ?? null;
  const hasProjects = !!projects && projects.length > 0;

  const commands = useMemo(() => {
    const out: Record<string, string> = {};
    if (!orgId) return out;
    for (const def of TOOLS) {
      out[def.key] =
        def.kind === "init"
          ? buildAixleInsightsInitCommand(orgId, undefined, def.tool)
          : buildAixleInstallCommand({
              tool: def.tool,
              projectId: projectId ?? undefined,
            });
    }
    return out;
  }, [orgId, projectId]);

  const statusByTool = useMemo(
    () => new Map<string, MyToolStatus>((statusQuery.data ?? []).map((row) => [row.toolName, row])),
    [statusQuery.data],
  );

  if (!orgId) {
    return (
      <Card>
        <CardContent className="pt-6">
          <div className="rounded-lg border border-dashed bg-muted/30 p-6">
            <p className="text-sm text-muted-foreground">
              Select an organization to connect your tools.
            </p>
          </div>
        </CardContent>
      </Card>
    );
  }

  if (!canContribute) {
    return (
      <div className="space-y-8">
        <Card>
          <CardHeader>
            <CardTitle>Connect your tools</CardTitle>
          </CardHeader>
          <CardContent>
            <div className="rounded-lg border border-dashed bg-muted/30 p-6">
              <p className="text-sm text-muted-foreground">
                You don't have permission to contribute data to this organization. Ingest tokens are
                available to Owners and Members only. Contact an organization owner if you need to
                connect a tool.
              </p>
            </div>
          </CardContent>
        </Card>
        <Card>
          <CardContent className="pt-6">
            <p className="mb-4 text-sm font-medium">Linked tool accounts</p>
            <ToolAccounts embedded />
          </CardContent>
        </Card>
      </div>
    );
  }

  const statusFor = (key: string) => {
    if (statusQuery.isError) return "unavailable" as const;
    if (statusQuery.isPending) return null;
    const row = statusByTool.get(key);
    return toolStatus(row?.lastEventAt ?? null, row?.accountState ?? null);
  };

  return (
    <div className="space-y-8">
      <Card>
        <CardHeader>
          <CardTitle>Connect your tools</CardTitle>
          <CardDescription>
            Run one command per tool. No ingest token to copy by hand.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          {hasProjects && (
            <div className="space-y-1">
              <p className="text-sm font-medium">Project for Codex, Gemini CLI and Kiro</p>
              <Select value={projectId ?? ""} onValueChange={setPickedProjectId}>
                <SelectTrigger aria-label="Project for Codex, Gemini CLI and Kiro" className="w-full sm:w-72">
                  <SelectValue placeholder="Select a project" />
                </SelectTrigger>
                <SelectContent>
                  {projects?.map((p) => (
                    <SelectItem key={p.id} value={p.id}>
                      {p.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              <p className="text-xs text-muted-foreground">Sets `--project-id` in their commands.</p>
            </div>
          )}
          {statusQuery.isError && (
            <Alert variant="destructive">
              <AlertTitle>Couldn't load tool status</AlertTitle>
              <AlertDescription>Commands below still work. We'll retry automatically.</AlertDescription>
            </Alert>
          )}
          <div className="space-y-3">
            {TOOLS.map((def) => (
              <ToolSetupRow
                key={`${orgId}-${def.key}`}
                name={def.name}
                command={commands[def.key] ?? ""}
                helper={helperFor(def, hasProjects)}
                status={statusFor(def.key)}
                copied={copiedKey === def.key}
                copyFailed={failedKey === def.key}
                onCopy={() => void copy(commands[def.key] ?? "", def.key)}
              />
            ))}
          </div>
        </CardContent>
      </Card>

      <Card>
        <CardContent className="pt-6">
          <p className="mb-4 text-sm font-medium">Linked tool accounts</p>
          <ToolAccounts embedded />
        </CardContent>
      </Card>

      <ToolsAdvancedSection
        key={orgId}
        orgId={orgId}
        projectId={projectId}
        projectName={selectedProject?.name ?? null}
      />
    </div>
  );
}
