import { useMutation, useQuery } from "@tanstack/react-query";
import { api } from "@/lib/api";
import type { Connector, PairingCode } from "@/lib/types";
import { queryKeys } from "./useApi";

export const AIXLE_FLOW_POLL_INTERVAL_MS = 5_000;

/** POST /aixle_flow/pairing_codes — issues a one-time, single-use pairing code (org from the request header). */
export function useIssuePairingCode() {
  return useMutation({
    mutationFn: async () => {
      const response = await api.post<{ data: PairingCode }>("/aixle_flow/pairing_codes", {});
      return response.data;
    },
  });
}

/**
 * Connected `aixle_flow` connectors only. The list endpoint also returns `disconnected` rows
 * (revoked by the owner or disconnected by Flow); those never reach the UI. A company that
 * reconnects replaces its connection, so rows are de-duplicated per Flow company (newest wins).
 * Shares the connectors list query key, so revoking via useDeleteConnector refreshes it.
 */
export function selectAixleFlowConnections(connectors: Connector[]): Connector[] {
  const byCompany = new Map<string, Connector>();
  for (const connector of connectors) {
    if (connector.connectorType !== "aixle_flow" || connector.status === "disconnected") continue;
    const key = connector.aixleFlow?.companyId ?? connector.id;
    const existing = byCompany.get(key);
    const connectedAt = (c: Connector) => Date.parse(c.aixleFlow?.connectedAt ?? "") || 0;
    if (!existing || connectedAt(connector) >= connectedAt(existing)) byCompany.set(key, connector);
  }
  return [...byCompany.values()];
}

export function useAixleFlowConnections(
  orgId: string,
  { enabled = true, poll = false }: { enabled?: boolean; poll?: boolean } = {},
) {
  return useQuery({
    queryKey: queryKeys.connectors.all(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: Connector[] }>(`/organizations/${orgId}/connectors`);
      return response.data;
    },
    select: selectAixleFlowConnections,
    enabled: !!orgId && enabled,
    refetchInterval: poll ? AIXLE_FLOW_POLL_INTERVAL_MS : false,
  });
}
