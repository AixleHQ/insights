import { Plug } from "lucide-react";
import { Card, CardContent, CardHeader, CardTitle, CardDescription } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Skeleton } from "@/components/ui/skeleton";
import { useConnectedPrincipals, useToolAccounts, type ConnectedPrincipal } from "@/hooks/useApi";
import { humanizeToolName } from "@/lib/utils";
import { TierChip } from "@/pages/dashboard/insights/tierChip";
import type { MemberPeriod } from "./memberPeriods";

interface Props {
  orgId: string;
  userId: string;
  period: MemberPeriod;
}

const SOURCE_LABELS: Record<string, string> = {
  otel_email: "OTEL email",
  vendor_api_key: "Vendor API key",
  bedrock_role: "Bedrock role",
  github_copilot: "GitHub Copilot",
  email_invoice: "Email Invoices",
  bedrock: "Amazon Bedrock",
  otel: "OpenTelemetry",
  cursor: "Cursor",
  cursor_admin: "Cursor Admin",
};

export function PersonalConnectedToolsSection({ orgId, userId, period }: Props) {
  const { data: principals, isLoading: principalsLoading, isError: principalsError } =
    useConnectedPrincipals(orgId, userId, period);
  const { data: toolAccounts, isLoading: accountsLoading, isError: accountsError } =
    useToolAccounts(orgId);

  const accountRows = toolAccounts ?? [];
  const principalRows: ConnectedPrincipal[] = principals ?? [];
  const totalRows = accountRows.length + principalRows.length;
  const isLoading = principalsLoading || accountsLoading;
  const isError = principalsError || accountsError;

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="type-h4">Connected Tools</CardTitle>
        <CardDescription className="type-caption">
          {isLoading ? (
            <Skeleton className="h-4 w-28" />
          ) : (
            `${totalRows} ${totalRows === 1 ? "tool account" : "tool accounts"}`
          )}
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-2">
        {isLoading ? (
          <Skeleton className="h-10 w-full" />
        ) : isError ? (
          <p className="type-caption text-destructive">Could not load connected tools.</p>
        ) : totalRows === 0 ? (
          <div className="flex items-center gap-2 rounded-lg border border-warning/40 bg-warning/5 p-3 text-sm text-muted-foreground">
            <Plug className="size-4 text-warning" />
            No source connected — your activity is not being counted
          </div>
        ) : (
          <>
            {principalRows.map((p) => (
              <div
                key={`${p.source_type}:${p.identifier}`}
                className="flex items-center justify-between rounded-lg border p-3 text-sm"
              >
                <span className="flex flex-col">
                  <span className="flex items-center gap-2">
                    <Plug className="size-4 text-muted-foreground" />
                    {SOURCE_LABELS[p.source_type] ?? humanizeToolName(p.source_type)}
                  </span>
                  <span className="pl-6 type-caption text-muted-foreground">{p.identifier}</span>
                </span>
                <TierChip tier={p.klass === "billing" ? "invoice" : "runtime"}>
                  {p.klass === "billing" ? "Billing" : "Runtime"}
                </TierChip>
              </div>
            ))}
            {accountRows.map((t) => (
              <div key={t.id} className="flex items-center justify-between rounded-lg border p-3 text-sm">
                <span className="flex items-center gap-2">
                  <Plug className="size-4 text-muted-foreground" />
                  {humanizeToolName(t.toolName)}
                </span>
                <Badge variant={t.connectionState === "active" ? "default" : "secondary"} className="capitalize">
                  {t.connectionState === "active" ? "Active" : t.connectionState.replace(/_/g, " ")}
                </Badge>
              </div>
            ))}
          </>
        )}
      </CardContent>
    </Card>
  );
}
