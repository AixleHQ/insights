import { toast } from "sonner";
import { Fragment, useState } from "react";
import { Plug } from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useAixleFlowConnections } from "@/hooks/useAixleFlow";
import { useDeleteConnector } from "@/hooks/useApi";
import { ApiError } from "@/lib/api";
import { formatMediumUsDate, formatTimeAgoLong } from "@/lib/formatters";
import { hasIngestBacklog } from "@/lib/ingestBacklog";
import type { AixleFlowSummary, Connector } from "@/lib/types";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { AixleFlowIngestBacklog } from "./AixleFlowIngestBacklog";
import { AixleFlowSkippedRecords } from "./AixleFlowSkippedRecords";
import { ConnectorRejectionPanel } from "./ConnectorRejectionPanel";
import { EmptyState } from "@/components/ui/empty-state";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

const SHORT_ID_LENGTH = 8;

const DEPLOYMENT_KIND_LABELS: Record<string, string> = {
  hosted: "Hosted",
  self_hosted: "Self-hosted",
};

/** Deployment name when the API provides it (bug #163); otherwise a shortened deployment id. */
function deploymentLabel(flow: AixleFlowSummary | null | undefined): string {
  if (!flow) return "—";
  const kind = flow.deploymentKind ? DEPLOYMENT_KIND_LABELS[flow.deploymentKind] : null;
  const name = flow.deploymentName || (flow.deploymentId ? flow.deploymentId.slice(0, SHORT_ID_LENGTH) : null);
  if (!name) return "—";
  return kind ? `${name} (${kind})` : name;
}

interface AixleFlowConnectionsPanelProps {
  /** Opens the connect sheet (shown in the header and in the empty state). */
  onConnect: () => void;
}

export function AixleFlowConnectionsPanel({ onConnect }: AixleFlowConnectionsPanelProps) {
  const { currentOrg } = useOrg();
  const orgId = currentOrg?.id ?? "";
  const { data: connections, isLoading, refetch } = useAixleFlowConnections(orgId);
  const deleteConnector = useDeleteConnector();
  const [revoking, setRevoking] = useState<Connector | null>(null);

  const handleRevoke = async () => {
    if (!revoking || !orgId) return;
    try {
      await deleteConnector.mutateAsync({ orgId, connectorId: revoking.id });
    } catch (error) {
      // Flow already disconnected it (stale row): refetch so the row leaves the list.
      if (error instanceof ApiError && (error.status === 404 || error.status === 422)) {
        void refetch();
      } else {
        console.error("Failed to revoke Aixle Flow connection:", error);
        toast.error("Couldn't revoke the Aixle Flow connection");
      }
    } finally {
      setRevoking(null);
    }
  };

  return (
    <section className="space-y-3" aria-label="Aixle Flow connections">
      <div className="flex items-center justify-between gap-2">
        <h2 className="type-h4">Aixle Flow</h2>
        <Button size="sm" onClick={onConnect}>
          Connect
        </Button>
      </div>

      {isLoading ? (
        <div className="space-y-2" aria-label="Loading Aixle Flow connections">
          <Skeleton className="h-10 w-full" />
          <Skeleton className="h-10 w-full" />
        </div>
      ) : !connections || connections.length === 0 ? (
        <EmptyState
          icon={<Plug className="size-6" aria-hidden="true" />}
          title="No Aixle Flow companies connected"
          description="Generate a pairing code and enter it in Flow under Integrations → Insights."
          action={
            <Button size="sm" onClick={onConnect}>
              Connect
            </Button>
          }
        />
      ) : (
        <div className="rounded-lg border border-border bg-card">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Company</TableHead>
                <TableHead>Deployment</TableHead>
                <TableHead>Connected</TableHead>
                <TableHead>Last seen</TableHead>
                <TableHead>Last rotated</TableHead>
                <TableHead className="text-right">
                  <span className="sr-only">Actions</span>
                </TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {connections.map((connection) => {
                const flow = connection.aixleFlow;
                const company = flow?.companyName || "Unnamed company";
                return (
                  <Fragment key={connection.id}>
                  <TableRow>
                    <TableCell className="max-w-[16rem] truncate font-medium" title={company}>
                      {company}
                    </TableCell>
                    <TableCell className="whitespace-nowrap">{deploymentLabel(flow)}</TableCell>
                    <TableCell className="whitespace-nowrap">
                      {formatMediumUsDate(flow?.connectedAt)}
                    </TableCell>
                    <TableCell className="whitespace-nowrap">
                      {flow?.lastSeenAt ? formatTimeAgoLong(flow.lastSeenAt) : "Never"}
                    </TableCell>
                    <TableCell className="whitespace-nowrap">
                      {formatMediumUsDate(flow?.lastRotatedAt)}
                    </TableCell>
                    <TableCell className="text-right">
                      <Button
                        variant="outline"
                        size="sm"
                        onClick={() => setRevoking(connection)}
                        aria-label={`Revoke ${company}`}
                      >
                        Revoke
                      </Button>
                    </TableCell>
                  </TableRow>
                  {(connection.rejection || connection.skipped || hasIngestBacklog(connection.ingestBacklog)) && (
                    <TableRow>
                      <TableCell colSpan={6} className="space-y-2">
                        {connection.rejection && <ConnectorRejectionPanel rejection={connection.rejection} />}
                        <AixleFlowIngestBacklog backlog={connection.ingestBacklog} />
                        <AixleFlowSkippedRecords skipped={connection.skipped} />
                      </TableCell>
                    </TableRow>
                  )}
                  </Fragment>
                );
              })}
            </TableBody>
          </Table>
        </div>
      )}

      <AlertDialog
        open={revoking !== null}
        onOpenChange={(open) => {
          if (!open) setRevoking(null);
        }}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Revoke this Aixle Flow connection?</AlertDialogTitle>
            <AlertDialogDescription>
              {revoking?.aixleFlow?.companyName || "This company"} will stop sending usage data to
              Insights immediately. It can reconnect with a new pairing code.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction onClick={handleRevoke}>Revoke</AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </section>
  );
}
