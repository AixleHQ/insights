import { useState, useMemo } from "react";
import { Navigate, useNavigate } from "react-router-dom";
import {
  Users,
  X,
  MoreHorizontal,
  Filter,
} from "lucide-react";
import { useOrg, type MemberRole } from "@/contexts/OrgContext";
import { useAuth } from "@/contexts/AuthContext";
import {
  useOrganizationMembers,
  useUpdateMemberRole,
  useRemoveMember,
  useMemberRemovalPreview,
  type MemberRemovalPreview,
  useInvitations,
  useRevokeInvitation,
  useCurrentUser,
} from "@/hooks/useApi";
import { AppRoutes } from "@/lib/routes";
import { formatCost, formatCount, formatTimeAgoLong } from "@/lib/formatters";
import { cn, formatDistanceToNow } from "@/lib/utils";
import { Button } from "@/components/ui/button";
import { SearchBar } from "@/components/ui/search-bar";
import { SortButton, type SortDirection } from "@/components/ui/sort-button";
import {
  Table,
  TableBody,
  TableHead,
  TableHeader,
  TableRow,
  TableCell,
} from "@/components/ui/table";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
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
import { AvatarWithBadge } from "@/components/ui/avatar-with-badge";
import { MemberRowSkeleton, InvitationRowSkeleton } from "@/components/ui/skeletons";
import { RoleBadge } from "@/components/ui/role-badge";
import { CliStatusBadge } from "@/components/ui/CliStatusBadge";
import { InviteModal } from "@/components/team/InviteModal";

type MemberSortField = "name" | "role" | "last_active_at" | "total_events" | "total_cost";

type MemberData = {
  id: string;
  /** User UUID — matches GET /users/me `id` and the OIDC `sub` claim. */
  userId: string;
  email: string;
  name?: string;
  avatar_url?: string;
  role: MemberRole;
  joined_at?: string;
  last_active_at?: string;
  total_tokens?: number | null;
  total_events?: number | null;
  total_cost?: number | null;
  cli_connected?: boolean;
};

/** True when this table row is the signed-in user. Prefer UUID; email is a case-insensitive fallback. */
function isOwnMemberRow(
  member: Pick<MemberData, "userId" | "email">,
  currentUserId?: string,
  currentUserEmail?: string,
): boolean {
  if (currentUserId && member.userId === currentUserId) return true;
  if (currentUserEmail && member.email.toLowerCase() === currentUserEmail.toLowerCase()) return true;
  return false;
}

const roleOrder: Record<MemberRole, number> = {
  owner: 3,
  member: 2,
  viewer: 1,
};

function formatLastActive(dateStr?: string | null): string {
  if (!dateStr) return "Never";
  const label = formatDistanceToNow(dateStr);
  return label === "unknown" ? "Never" : label;
}

export function Members() {
  const navigate = useNavigate();
  const { currentOrg, currentMembership, currentRole } = useOrg();
  const { profile } = useAuth();
  const { data: currentUser } = useCurrentUser();
  const [search, setSearch] = useState("");
  const [roleFilter, setRoleFilter] = useState<MemberRole | "all">("all");
  const [sortField, setSortField] = useState<MemberSortField>("name");
  const [sortDirection, setSortDirection] = useState<SortDirection>("asc");
  const [inviteOpen, setInviteOpen] = useState(false);
  const [activeTab, setActiveTab] = useState<"team" | "pending">("team");

  // Figma Members toolbar has no range control — keep the default window for Events/Cost.
  const { data: membersData, isLoading } = useOrganizationMembers(currentOrg?.id || "", {
    range: "30d",
  });
  const { data: invitationsData, isLoading: invitationsLoading } = useInvitations(currentOrg?.id || "", "pending");
  const updateMemberRole = useUpdateMemberRole();
  const removeMember = useRemoveMember();
  const revokeInvitation = useRevokeInvitation();

  const members: MemberData[] = useMemo(() => {
    return membersData?.map((m) => ({
      id: m.id,
      userId: m.user.id,
      email: m.user.email,
      name: m.user.name || undefined,
      avatar_url: m.user.avatarUrl ?? undefined,
      role: m.role as MemberRole,
      joined_at: m.createdAt,
      last_active_at: m.last_active_at || undefined,
      total_tokens: m.total_tokens,
      total_events: m.total_events,
      total_cost: m.total_cost,
      cli_connected: m.cli_connected,
    })) ?? [];
  }, [membersData]);

  const filteredMembers = useMemo(() => {
    const result = members.filter((m) => {
      const matchesSearch =
        m.email.toLowerCase().includes(search.toLowerCase()) ||
        m.name?.toLowerCase().includes(search.toLowerCase());
      const matchesRole = roleFilter === "all" || m.role === roleFilter;
      return matchesSearch && matchesRole;
    });

    result.sort((a, b) => {
      let comparison = 0;
      switch (sortField) {
        case "name":
          comparison = (a.name || a.email).localeCompare(b.name || b.email);
          break;
        case "role":
          comparison = (roleOrder[a.role] || 0) - (roleOrder[b.role] || 0);
          break;
        case "last_active_at":
          comparison =
            new Date(a.last_active_at || 0).getTime() -
            new Date(b.last_active_at || 0).getTime();
          break;
        case "total_events":
        case "total_cost": {
          // Hidden (null) totals sort last in both directions.
          const av = a[sortField];
          const bv = b[sortField];
          if (av == null || bv == null) {
            if (av == null && bv == null) return 0;
            return av == null ? 1 : -1;
          }
          comparison = av - bv;
          break;
        }
      }
      return sortDirection === "asc" ? comparison : -comparison;
    });

    return result;
  }, [members, search, roleFilter, sortField, sortDirection]);

  const activeCount = members.length;
  const ownerCount = useMemo(() => members.filter((m) => m.role === "owner").length, [members]);
  const filteredPending = useMemo(() => {
    const pendingInvitations = invitationsData || [];
    return pendingInvitations.filter((inv) => {
      const matchesSearch = inv.email.toLowerCase().includes(search.toLowerCase());
      const matchesRole = roleFilter === "all" || inv.role === roleFilter;
      return matchesSearch && matchesRole;
    });
  }, [invitationsData, search, roleFilter]);

  // Owner-only guard — after all hooks
  if (currentRole !== "owner") {
    return <Navigate to={AppRoutes.profile.root} replace />;
  }

  const handleRoleChange = async (id: string, newRole: MemberRole) => {
    if (!currentOrg) return;
    try {
      await updateMemberRole.mutateAsync({ orgId: currentOrg.id, memberId: id, role: newRole });
    } catch (error) {
      console.error("Failed to change role:", error);
    }
  };

  const handleRemove = async (id: string) => {
    if (!currentOrg) return;
    try {
      await removeMember.mutateAsync({ orgId: currentOrg.id, memberId: id });
    } catch (error) {
      console.error("Failed to remove member:", error);
    }
  };

  const handleSort = (field: MemberSortField) => {
    if (sortField === field) {
      setSortDirection((prev) => (prev === "asc" ? "desc" : "asc"));
    } else {
      setSortField(field);
      setSortDirection("asc");
    }
  };

  const handleRevokeInvitation = async (invitationId: string) => {
    if (!currentOrg) return;
    try {
      await revokeInvitation.mutateAsync({ orgId: currentOrg.id, invitationId });
    } catch (error) {
      console.error("Failed to revoke invitation:", error);
    }
  };

  return (
    <div className="space-y-6">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h1 className="type-h1">Members</h1>
          <p className="mt-1 type-body text-muted-foreground">
            {formatCount(activeCount)} active member{activeCount !== 1 && "s"}
          </p>
        </div>
        <Button onClick={() => setInviteOpen(true)}>
          Add Member
        </Button>
      </div>

      <div className="flex items-center justify-between gap-2">
        <SearchBar
          placeholder="Search"
          value={search}
          onChange={setSearch}
          shortcutHint="⌘K"
          className="w-full sm:max-w-xs"
        />
        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <Button
              variant="outline"
              size="icon"
              className={cn(
                "size-9 shrink-0",
                roleFilter !== "all" && "border-primary/50 bg-primary/5"
              )}
              aria-label="Filter by seat type"
            >
              <Filter className="size-4" />
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent align="end" className="w-44">
            <DropdownMenuRadioGroup
              value={roleFilter}
              onValueChange={(v) => setRoleFilter(v as MemberRole | "all")}
            >
              <DropdownMenuRadioItem value="all">All Seat Types</DropdownMenuRadioItem>
              <DropdownMenuRadioItem value="owner">Owner</DropdownMenuRadioItem>
              <DropdownMenuRadioItem value="member">Member</DropdownMenuRadioItem>
              <DropdownMenuRadioItem value="viewer">Viewer</DropdownMenuRadioItem>
            </DropdownMenuRadioGroup>
          </DropdownMenuContent>
        </DropdownMenu>
      </div>

      <div className="flex w-fit gap-1" role="tablist" aria-label="Member lists">
        <Button
          variant="ghost"
          size="sm"
          role="tab"
          aria-selected={activeTab === "team"}
          className={cn(
            "h-8 rounded-lg px-4 text-sm text-muted-foreground",
            activeTab === "team" && "border border-border font-medium text-foreground"
          )}
          onClick={() => setActiveTab("team")}
        >
          Team Members
        </Button>
        <Button
          variant="ghost"
          size="sm"
          role="tab"
          aria-selected={activeTab === "pending"}
          className={cn(
            "h-8 rounded-lg px-4 text-sm text-muted-foreground",
            activeTab === "pending" && "border border-border font-medium text-foreground"
          )}
          onClick={() => setActiveTab("pending")}
        >
          Pending Invitations
        </Button>
      </div>

      {activeTab === "team" && (
      <div className="overflow-x-auto">
        <Table className="min-w-[720px]">
          <TableHeader>
            <TableRow className="border-b border-border/50 hover:bg-transparent">
              <TableHead className="w-[220px] px-4 type-caption font-medium font-mono-display text-muted-foreground">
                <SortButton field="name" currentField={sortField} currentDirection={sortDirection} onSort={handleSort}>
                  Name
                </SortButton>
              </TableHead>
              <TableHead className="hidden md:table-cell px-4 type-caption font-medium font-mono-display text-muted-foreground">
                Email
              </TableHead>
              <TableHead className="w-[110px] px-4 type-caption font-medium font-mono-display text-muted-foreground">
                <SortButton field="role" currentField={sortField} currentDirection={sortDirection} onSort={handleSort}>
                  Seat Type
                </SortButton>
              </TableHead>
              <TableHead className="hidden sm:table-cell w-[120px] px-4 type-caption font-medium font-mono-display text-muted-foreground">
                CLI
              </TableHead>
              <TableHead className="hidden md:table-cell w-[120px] px-4 type-caption font-medium font-mono-display text-muted-foreground">
                <SortButton field="last_active_at" currentField={sortField} currentDirection={sortDirection} onSort={handleSort}>
                  Last Active
                </SortButton>
              </TableHead>
              <TableHead className="hidden sm:table-cell w-[90px] px-4 text-right type-caption font-medium font-mono-display text-muted-foreground">
                <SortButton
                  field="total_events"
                  currentField={sortField}
                  currentDirection={sortDirection}
                  onSort={handleSort}
                  align="end"
                >
                  Events
                </SortButton>
              </TableHead>
              <TableHead className="hidden sm:table-cell w-[100px] px-4 text-right type-caption font-medium font-mono-display text-muted-foreground">
                <SortButton
                  field="total_cost"
                  currentField={sortField}
                  currentDirection={sortDirection}
                  onSort={handleSort}
                  align="end"
                >
                  Cost
                </SortButton>
              </TableHead>
              <TableHead className="w-[50px] px-4" />
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading ? (
              Array.from({ length: 5 }).map((_, i) => <MemberRowSkeleton key={i} />)
            ) : filteredMembers.length === 0 ? (
              <TableRow>
                <TableCell colSpan={8} className="h-24 text-center">
                  <div className="flex flex-col items-center gap-2">
                    <Users className="size-8 text-muted-foreground" />
                    <p className="text-muted-foreground">
                      {search || roleFilter !== "all" ? "No members found" : "No team members yet"}
                    </p>
                  </div>
                </TableCell>
              </TableRow>
            ) : (
              filteredMembers.map((member) => (
                <MemberTableRow
                  key={member.id}
                  member={member}
                  currentUserId={currentUser?.id ?? profile?.sub}
                  currentUserEmail={currentUser?.email ?? profile?.email}
                  currentUserRole={currentMembership?.role}
                  orgId={currentOrg?.id || ""}
                  ownerCount={ownerCount}
                  onRoleChange={handleRoleChange}
                  onRemove={handleRemove}
                  isRemoving={removeMember.isPending}
                  onRowClick={() => navigate(AppRoutes.members.detail(member.id))}
                />
              ))
            )}
          </TableBody>
        </Table>
      </div>
      )}

      {activeTab === "pending" && (
        <div className="overflow-x-auto">
          <Table className="table-fixed">
            <TableHeader>
              <TableRow className="border-b border-border/50 hover:bg-transparent">
                <TableHead className="px-4 type-caption font-medium font-mono-display text-muted-foreground">
                  Email
                </TableHead>
                <TableHead className="w-[200px] px-4 type-caption font-medium font-mono-display text-muted-foreground">
                  Seat Type
                </TableHead>
                <TableHead className="w-[220px] px-4 type-caption font-medium font-mono-display text-muted-foreground">
                  Invitation Sent
                </TableHead>
                <TableHead className="w-12 px-4" />
              </TableRow>
            </TableHeader>
            <TableBody>
              {invitationsLoading ? (
                Array.from({ length: 5 }).map((_, i) => <InvitationRowSkeleton key={i} />)
              ) : filteredPending.length === 0 ? (
                <TableRow>
                  <TableCell colSpan={4} className="h-24 text-center">
                    <p className="text-muted-foreground">
                      {search || roleFilter !== "all" ? "No invitations found" : "No pending invitations"}
                    </p>
                  </TableCell>
                </TableRow>
              ) : (
                filteredPending.map((inv) => (
                  <TableRow key={inv.id} className="group border-b border-border/50 hover:bg-muted/50">
                    <TableCell className="px-4 py-6 type-body text-muted-foreground">{inv.email}</TableCell>
                    <TableCell className="px-4 py-6">
                      <RoleBadge role={inv.role} className="capitalize" />
                    </TableCell>
                    <TableCell className="px-4 py-6 type-body tabular-nums text-muted-foreground">
                      {formatTimeAgoLong(inv.createdAt)}
                    </TableCell>
                    <TableCell className="px-4 py-6" onClick={(e) => e.stopPropagation()}>
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-8 opacity-100 md:opacity-0 md:group-hover:opacity-100 md:group-focus-within:opacity-100 md:focus-visible:opacity-100 transition-opacity text-muted-foreground hover:text-destructive"
                        onClick={() => handleRevokeInvitation(inv.id)}
                        disabled={revokeInvitation.isPending}
                        aria-label="Revoke invitation"
                      >
                        <X className="size-4" />
                      </Button>
                    </TableCell>
                  </TableRow>
                ))
              )}
            </TableBody>
          </Table>
        </div>
      )}

      <InviteModal
        orgId={currentOrg?.id || ""}
        open={inviteOpen}
        onOpenChange={setInviteOpen}
      />
    </div>
  );
}

// ---------------------------------------------------------------------------
// MemberTableRow
// ---------------------------------------------------------------------------

interface MemberTableRowProps {
  member: MemberData;
  orgId: string;
  currentUserId?: string;
  currentUserEmail?: string;
  currentUserRole?: MemberRole;
  ownerCount: number;
  onRoleChange: (id: string, role: MemberRole) => void;
  onRemove: (id: string) => void;
  isRemoving: boolean;
  onRowClick: () => void;
}

function MemberTableRow({
  member,
  orgId,
  currentUserId,
  currentUserEmail,
  currentUserRole,
  ownerCount,
  onRoleChange,
  onRemove,
  isRemoving,
  onRowClick,
}: MemberTableRowProps) {
  const [removeOpen, setRemoveOpen] = useState(false);
  const { data: removalPreview, isLoading: previewLoading } = useMemberRemovalPreview(
    orgId,
    member.id,
    removeOpen
  );
  const isCurrentUserOwner = currentUserRole === "owner";
  const isSelf = isOwnMemberRow(member, currentUserId, currentUserEmail);
  const isLastOwner = member.role === "owner" && ownerCount === 1;
  const canManage = isCurrentUserOwner && !isSelf && !isLastOwner;

  return (
    <>
      <TableRow
        className="group cursor-pointer border-b border-border/50 hover:bg-muted/50"
        onClick={onRowClick}
      >
        <TableCell className="py-4 px-4">
          <div className="flex items-center gap-3">
            <AvatarWithBadge
              src={member.avatar_url}
              name={member.name}
              email={member.email}
              size="md"
              className="shrink-0"
            />
            <span className="min-w-0">
              <span className="block truncate type-body text-foreground">
                {member.name || member.email.split("@")[0]}
              </span>
              <span className="mt-0.5 block truncate type-body text-muted-foreground md:hidden">
                {member.email}
              </span>
            </span>
          </div>
        </TableCell>
        <TableCell className="hidden md:table-cell py-4 px-4 type-body text-muted-foreground">
          <span className="truncate">{member.email}</span>
        </TableCell>
        <TableCell className="py-4 px-4">
          <RoleBadge role={member.role} className="type-body capitalize" />
        </TableCell>
        <TableCell className="hidden sm:table-cell py-4 px-4">
          <CliStatusBadge connected={member.cli_connected} className="type-body" />
        </TableCell>
        <TableCell className="hidden md:table-cell py-4 px-4 type-body tabular-nums text-muted-foreground">
          {formatLastActive(member.last_active_at)}
        </TableCell>
        <TableCell className="hidden sm:table-cell py-4 px-4 text-right type-body tabular-nums text-foreground">
          {member.total_events == null ? "—" : formatCount(member.total_events)}
        </TableCell>
        <TableCell className="hidden sm:table-cell py-4 px-4 text-right type-body tabular-nums text-foreground">
          {member.total_cost == null ? "—" : formatCost(member.total_cost)}
        </TableCell>
        <TableCell className="py-4 px-4" onClick={(e) => e.stopPropagation()}>
          {canManage && (
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button
                  variant="ghost"
                  size="icon"
                  className="size-8 opacity-100 md:opacity-0 md:group-hover:opacity-100 md:group-focus-within:opacity-100 md:focus-visible:opacity-100 transition-opacity"
                  aria-label="Actions"
                >
                  <MoreHorizontal className="size-4" />
                  <span className="sr-only">Actions</span>
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end">
                {member.role === "owner" && (
                  <>
                    <DropdownMenuItem onClick={() => onRoleChange(member.id, "member")}>
                      Change to Member
                    </DropdownMenuItem>
                    <DropdownMenuItem onClick={() => onRoleChange(member.id, "viewer")}>
                      Change to Viewer
                    </DropdownMenuItem>
                  </>
                )}
                {member.role === "member" && (
                  <>
                    <DropdownMenuItem onClick={() => onRoleChange(member.id, "owner")}>
                      Promote to Owner
                    </DropdownMenuItem>
                    <DropdownMenuItem onClick={() => onRoleChange(member.id, "viewer")}>
                      Change to Viewer
                    </DropdownMenuItem>
                  </>
                )}
                {member.role === "viewer" && (
                  <>
                    <DropdownMenuItem onClick={() => onRoleChange(member.id, "member")}>
                      Change to Member
                    </DropdownMenuItem>
                    <DropdownMenuItem onClick={() => onRoleChange(member.id, "owner")}>
                      Promote to Owner
                    </DropdownMenuItem>
                  </>
                )}
                <DropdownMenuSeparator />
                <DropdownMenuItem
                  className="text-destructive"
                  onClick={() => setRemoveOpen(true)}
                >
                  Remove
                </DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          )}
        </TableCell>
      </TableRow>

      <AlertDialog open={removeOpen} onOpenChange={setRemoveOpen}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Remove {member.name || member.email}?</AlertDialogTitle>
            <AlertDialogDescription asChild>
              <div className="space-y-3 text-sm text-muted-foreground">
                <p>
                  This will remove them from the organization. They will lose access to all
                  projects, events, and data. This action cannot be undone.
                </p>
                <RemovalPreviewDetails
                  preview={removalPreview}
                  isLoading={previewLoading}
                />
              </div>
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => onRemove(member.id)}
              disabled={isRemoving || previewLoading}
              className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
            >
              Remove
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}

function RemovalPreviewDetails({
  preview,
  isLoading,
}: {
  preview?: MemberRemovalPreview;
  isLoading: boolean;
}) {
  if (isLoading) {
    return <p>Checking project ownership…</p>;
  }

  const projects = preview?.sole_owner_projects ?? [];
  if (projects.length === 0) return null;

  const newOwnerLabel =
    preview?.new_owner?.name || preview?.new_owner?.email || "another organization owner";
  const soleOwnerLead =
    `They are the sole owner of ${projects.length === 1 ? "this project" : "these projects"}:`;

  return (
    <div className="rounded-md border border-border bg-muted/40 p-3 text-foreground">
      <p className="font-medium">{soleOwnerLead}</p>
      <ul className="mt-2 list-disc space-y-1 pl-5">
        {projects.map((project) => (
          <li key={project.id}>{project.name}</li>
        ))}
      </ul>
      <p className="mt-2">
        <span className="font-medium">{newOwnerLabel}</span> will become the new owner
        {projects.length === 1 ? " of this project" : " of these projects"}.
      </p>
    </div>
  );
}

