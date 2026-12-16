import { useOrg } from "@/contexts/OrgContext";
import { useCreateInvitation } from "@/hooks/useApi";
import { getApiErrorMessage } from "@/lib/api";
import { InviteForm } from "@/components/team";
import type { MemberRole } from "@/contexts/OrgContext";

export function TeamInvite() {
  const { currentOrg } = useOrg();
  const createInvitation = useCreateInvitation();

  const handleSubmit = async (
    invites: Array<{ email: string; role: MemberRole }>
  ): Promise<Record<string, string | null>> => {
    if (!currentOrg) {
      return Object.fromEntries(invites.map((inv) => [inv.email, "Organization not found"]));
    }

    const settled = await Promise.allSettled(
      invites.map((invite) =>
        createInvitation
          .mutateAsync({
            orgId: currentOrg.id,
            email: invite.email,
            role: invite.role,
          })
          .then(() => ({ email: invite.email, error: null as string | null }))
          .catch((err: unknown) => ({
            email: invite.email,
            error: getApiErrorMessage(err, "Failed to send invite. Please try again."),
          }))
      )
    );

    return Object.fromEntries(
      settled.map((result) => {
        if (result.status === "fulfilled") {
          return [result.value.email, result.value.error];
        }
        // This branch is unreachable: the .catch above ensures all promises fulfill.
        // Included as a type-safe fallback.
        return [
          result.reason?.email ?? "__unknown__",
          getApiErrorMessage(result.reason, "Failed to send invite. Please try again."),
        ];
      })
    );
  };

  return <InviteForm onSubmit={handleSubmit} />;
}
