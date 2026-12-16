import { useState } from "react";
import { ChevronRight, Copy, Loader2, RefreshCw } from "lucide-react";
import { useMyToolAccounts, useMcpIngestExchange, useRevealProjectOtelToken } from "@/hooks/useApi";
import { formatDateTime } from "@/lib/formatters";
import type { McpIngestExchangeData } from "@/lib/types";
import { Card, CardContent } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { useCopyFlash } from "./useCopyFlash";

function extractIngestToken(data: McpIngestExchangeData, toolName: string): string | undefined {
  if (data.ingestToken) return data.ingestToken;
  return data.accounts?.[toolName]?.ingestToken;
}

interface ToolsAdvancedSectionProps {
  orgId: string;
  projectId: string | null;
  projectName: string | null;
}

/**
 * Collapsed by default. Nothing token-related is rendered (or fetched) while collapsed, and every
 * revealed value is dropped on collapse, on org change (the parent keys this component by org)
 * and on unmount.
 */
export function ToolsAdvancedSection(props: ToolsAdvancedSectionProps) {
  const [open, setOpen] = useState(false);

  return (
    <Card>
      <CardContent className="pt-6">
        <details open={open} onToggle={(e) => setOpen(e.currentTarget.open)}>
          <summary className="flex cursor-pointer list-none items-center gap-2 text-sm font-medium">
            <ChevronRight className={`size-4 transition-transform ${open ? "rotate-90" : ""}`} />
            Advanced: ingest tokens
          </summary>
          <p className="mt-2 text-xs text-muted-foreground">
            Only needed for manual or OpenTelemetry setups. Tokens are hidden until you ask.
          </p>
          {open && <AdvancedContent key={props.projectId ?? "no-project"} {...props} />}
        </details>
      </CardContent>
    </Card>
  );
}

function AdvancedContent({ orgId, projectId, projectName }: ToolsAdvancedSectionProps) {
  const { data: ingestRows, isLoading, isError } = useMyToolAccounts(orgId);
  const mcpExchange = useMcpIngestExchange();
  const reveal = useRevealProjectOtelToken();
  const { copiedKey, copy } = useCopyFlash();

  const [revealedByAccountId, setRevealedByAccountId] = useState<Record<string, string>>({});
  const [rotationError, setRotationError] = useState<string | null>(null);
  // Tied to the project it was revealed for: a different selected project never shows it.
  const [otlp, setOtlp] = useState<{ projectId: string; token: string } | null>(null);
  const [otlpError, setOtlpError] = useState(false);

  const sortedRows = [...(ingestRows ?? [])].sort((a, b) => a.displayName.localeCompare(b.displayName));
  const visibleOtlp = otlp && otlp.projectId === projectId ? otlp.token : null;

  async function handleRotate(accountId: string, toolName: string) {
    try {
      setRotationError(null);
      const data = await mcpExchange.mutateAsync({ toolName, orgId });
      if (data.organizationId !== orgId) {
        throw new Error("Rotation returned a token for a different organization");
      }
      const token = extractIngestToken(data, toolName);
      if (token) setRevealedByAccountId((prev) => ({ ...prev, [accountId]: token }));
    } catch (err) {
      if (!mcpExchange.isError) {
        setRotationError(err instanceof Error ? err.message : "Rotation failed");
      }
    }
  }

  async function handleReveal() {
    if (!projectId) return;
    setOtlpError(false);
    try {
      const response = await reveal.mutateAsync({ projectId });
      setOtlp({ projectId, token: response.data.ingestToken });
    } catch {
      setOtlp(null);
      setOtlpError(true);
    } finally {
      // Keep the secret out of the mutation cache; the component state is the only copy.
      reveal.reset();
    }
  }

  const exchangeError =
    rotationError ??
    (mcpExchange.isError
      ? mcpExchange.error instanceof Error
        ? mcpExchange.error.message
        : "Rotation failed"
      : null);

  return (
    <div className="mt-4 space-y-6">
      <div className="space-y-4">
        {isLoading ? (
          <div className="space-y-2">
            <Skeleton className="h-10 w-full" />
            <Skeleton className="h-10 w-full" />
          </div>
        ) : isError ? (
          <Alert variant="destructive">
            <AlertTitle>Could not load ingest tokens</AlertTitle>
            <AlertDescription>Try again in a moment.</AlertDescription>
          </Alert>
        ) : sortedRows.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            No ingest-linked tools yet. Run a setup command above to connect one.
          </p>
        ) : (
          <>
            {exchangeError && (
              <Alert variant="destructive">
                <AlertTitle>Rotation failed</AlertTitle>
                <AlertDescription>{exchangeError}</AlertDescription>
              </Alert>
            )}
            <div className="overflow-x-auto">
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Tool</TableHead>
                    <TableHead>Created</TableHead>
                    <TableHead>Last used</TableHead>
                    <TableHead className="text-right">Actions</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {sortedRows.map((row) => {
                    const revealed = revealedByAccountId[row.id];
                    return (
                      <TableRow key={row.id}>
                        <TableCell className="font-medium">{row.displayName}</TableCell>
                        <TableCell className="text-sm text-muted-foreground">
                          {formatDateTime(row.createdAt)}
                        </TableCell>
                        <TableCell className="text-sm text-muted-foreground">
                          {formatDateTime(row.lastUsedAt)}
                        </TableCell>
                        <TableCell className="space-x-2 text-right">
                          <Button
                            type="button"
                            variant="outline"
                            size="sm"
                            disabled={!revealed}
                            onClick={() => (revealed ? void copy(revealed, `tok-${row.id}`) : undefined)}
                          >
                            <Copy className="mr-1 size-3.5" />
                            {copiedKey === `tok-${row.id}` ? "Copied" : "Copy token"}
                          </Button>
                          <Button
                            type="button"
                            variant="secondary"
                            size="sm"
                            disabled={mcpExchange.isPending}
                            onClick={() => void handleRotate(row.id, row.toolName)}
                          >
                            {mcpExchange.isPending ? (
                              <Loader2 className="size-3.5 animate-spin" />
                            ) : (
                              <>
                                <RefreshCw className="mr-1 size-3.5" />
                                Rotate
                              </>
                            )}
                          </Button>
                        </TableCell>
                      </TableRow>
                    );
                  })}
                </TableBody>
              </Table>
            </div>
            <p className="text-xs text-muted-foreground">
              Rotate a token to get a new value you can copy once.
            </p>
            {Object.keys(revealedByAccountId).length > 0 && (
              <Alert>
                <AlertTitle>New token</AlertTitle>
                <AlertDescription className="space-y-2">
                  <p>
                    Your previous ingest token for the rotated tool is no longer valid. Copy the new
                    value now — it will not appear in this list after you leave the page.
                  </p>
                  {sortedRows.map((row) => {
                    const t = revealedByAccountId[row.id];
                    if (!t) return null;
                    return (
                      <div key={row.id} className="space-y-1">
                        <p className="text-xs font-medium">{row.displayName}</p>
                        <pre className="max-h-24 overflow-auto rounded bg-muted p-2 text-xs break-all">
                          {t}
                        </pre>
                        <Button
                          type="button"
                          variant="outline"
                          size="sm"
                          onClick={() => void copy(t, `reveal-${row.id}`)}
                        >
                          <Copy className="mr-2 size-3.5" />
                          {copiedKey === `reveal-${row.id}` ? "Copied" : "Copy new token"}
                        </Button>
                      </div>
                    );
                  })}
                </AlertDescription>
              </Alert>
            )}
          </>
        )}
      </div>

      <div className="space-y-3 border-t pt-4">
        <p className="text-sm font-medium">OpenTelemetry token</p>
        {projectId ? (
          <>
            <p className="text-xs text-muted-foreground">Project: {projectName}</p>
            <Button
              type="button"
              variant="outline"
              size="sm"
              disabled={reveal.isPending}
              onClick={() => void handleReveal()}
            >
              {reveal.isPending ? <Loader2 className="mr-2 size-3.5 animate-spin" /> : null}
              Reveal OTLP token
            </Button>
          </>
        ) : (
          <p className="text-xs text-muted-foreground">
            This organization has no projects yet, so there is no OpenTelemetry token to reveal.
          </p>
        )}
        {otlpError && (
          <Alert variant="destructive">
            <AlertTitle>Token not available</AlertTitle>
            <AlertDescription>
              You can't view the token for this project, or no OpenTelemetry connector is set up yet.
            </AlertDescription>
          </Alert>
        )}
        {visibleOtlp && (
          <div className="space-y-2">
            <pre
              aria-label="OpenTelemetry token"
              className="max-h-24 overflow-auto rounded bg-muted p-2 text-xs break-all"
            >
              {visibleOtlp}
            </pre>
            <Button type="button" variant="outline" size="sm" onClick={() => void copy(visibleOtlp, "otlp")}>
              <Copy className="mr-2 size-3.5" />
              {copiedKey === "otlp" ? "Copied" : "Copy token"}
            </Button>
            <p className="text-xs text-muted-foreground">
              Shown once on this page. It disappears when you collapse this section, switch
              organization or leave.
            </p>
          </div>
        )}
      </div>
    </div>
  );
}
