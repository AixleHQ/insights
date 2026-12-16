import { useMemo, useState } from "react";
import { Link, useLocation } from "react-router-dom";
import { AppRoutes } from "@/lib/routes";
import {
  ChevronsUpDown,
  Plus,
  Check,
  Star,
} from "lucide-react";
import { visibleSidebarNavItems } from "@/lib/nav-items";
import { useOrg } from "@/contexts/OrgContext";
import { useCreateOrganization, useCurrentUser } from "@/hooks/useApi";
import { useFavorites, type FavoriteProject } from "@/hooks/useFavorites";
import { expectOrgSwitchTo } from "@/hooks/useOrgNavGuard";
import {
  Sidebar,
  SidebarContent,
  SidebarFooter,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarSeparator,
  useSidebar,
} from "@/components/ui/sidebar";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Label } from "@/components/ui/label";
import { roleIcons, roleColors } from "@/lib/role-display";

function getOrgInitials(name: string | undefined | null) {
  if (!name) return "??";
  return name
    .split(" ")
    .map((word) => word[0])
    .join("")
    .toUpperCase()
    .slice(0, 2);
}

function CreateOrgDialog({
  open,
  onOpenChange,
  onSuccess,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onSuccess: () => void;
}) {
  const [name, setName] = useState("");
  const [description, setDescription] = useState("");
  const createOrg = useCreateOrganization();

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return;

    try {
      await createOrg.mutateAsync({
        name: name.trim(),
        description: description.trim() || undefined,
      });
      setName("");
      setDescription("");
      onOpenChange(false);
      onSuccess();
    } catch (error) {
      console.error("Failed to create organization:", error);
    }
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>Create Organization</DialogTitle>
          <DialogDescription>
            Create a new organization to manage AI tool usage and team members.
          </DialogDescription>
        </DialogHeader>
        <form onSubmit={handleSubmit}>
          <div className="space-y-4 py-4">
            <div className="space-y-2">
              <Label htmlFor="org-name">Organization Name</Label>
              <Input
                id="org-name"
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="Acme Corp"
                required
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="org-description">Description (optional)</Label>
              <Textarea
                id="org-description"
                value={description}
                onChange={(e) => setDescription(e.target.value)}
                placeholder="Our engineering team"
                className="h-24 resize-none"
              />
            </div>
          </div>
          <DialogFooter>
            <Button
              type="button"
              variant="outline"
              onClick={() => onOpenChange(false)}
            >
              Cancel
            </Button>
            <Button
              type="submit"
              disabled={!name.trim() || createOrg.isPending}
            >
              {createOrg.isPending ? "Creating..." : "Create Organization"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function OrgSwitcher() {
  const { currentOrg, memberships, setCurrentOrg, refreshOrganizations } =
    useOrg();
  const { state } = useSidebar();
  const [createDialogOpen, setCreateDialogOpen] = useState(false);
  const { data: me } = useCurrentUser();
  // Creating an organization is Super Admin only (US 9); everyone else joins by invitation.
  const canCreateOrg = Boolean(me?.globalAdmin ?? me?.super_admin);

  if (!currentOrg) return null;

  const currentMembership = memberships.find(
    (m) => m.organization.id === currentOrg.id,
  );
  const currentRole = currentMembership?.role || "member";
  const RoleIcon = roleIcons[currentRole];
  const isCollapsed = state === "collapsed";

  return (
    <>
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <button
            className={`
              group relative flex w-full items-center gap-3 rounded-lg border border-sidebar-border
              bg-sidebar-accent/50 p-2 text-left transition-all duration-200
              hover:bg-sidebar-accent hover:border-sidebar-primary/50
              focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring
              data-[state=open]:bg-sidebar-accent data-[state=open]:border-sidebar-primary/50
              ${isCollapsed ? "justify-center" : ""}
            `}
          >
            {/* Org Avatar/Icon */}
            <div className="relative flex size-9 shrink-0 items-center justify-center rounded-md bg-gradient-to-br from-sidebar-primary to-sidebar-primary/70 text-sidebar-primary-foreground shadow-sm">
              <span className="font-mono-display text-xs font-bold tracking-tight">
                {getOrgInitials(currentOrg.name)}
              </span>
              {/* Active indicator dot */}
              <span className="absolute -right-0.5 -top-0.5 size-2 rounded-full bg-success ring-2 ring-sidebar" />
            </div>

            {/* Org Details - hidden when collapsed */}
            {!isCollapsed && (
              <div className="grid flex-1 gap-0.5 overflow-hidden">
                <span className="text-[10px] font-medium uppercase tracking-wider text-sidebar-foreground/50">
                  Organization
                </span>
                <span className="truncate text-sm font-semibold text-sidebar-foreground">
                  {currentOrg.name}
                </span>
                <span className="flex items-center gap-1 text-xs text-sidebar-foreground/60">
                  <RoleIcon className={`size-3 ${roleColors[currentRole]}`} />
                  <span className="capitalize">{currentRole}</span>
                </span>
              </div>
            )}

            {/* Switch indicator */}
            {!isCollapsed && (
              <div className="flex flex-col items-center justify-center rounded bg-sidebar-accent px-1.5 py-1 transition-colors group-hover:bg-sidebar-primary/20">
                <ChevronsUpDown className="size-4 text-sidebar-foreground/60 transition-colors group-hover:text-sidebar-foreground" />
              </div>
            )}
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent
          className="w-[--radix-dropdown-menu-trigger-width] min-w-72"
          align="start"
          side={isCollapsed ? "right" : "top"}
          sideOffset={4}
        >
          <DropdownMenuLabel className="flex items-center justify-between">
            <span className="text-xs font-medium text-muted-foreground">
              Switch Organization
            </span>
            <span className="rounded-full bg-muted px-2 py-0.5 text-[10px] font-medium text-muted-foreground">
              {memberships.length} total
            </span>
          </DropdownMenuLabel>
          <DropdownMenuSeparator />
          {memberships.map((membership) => {
            const org = membership.organization;
            const RoleIconItem = roleIcons[membership.role];
            const isSelected = org.id === currentOrg.id;

            return (
              <DropdownMenuItem
                key={org.id}
                onClick={() => setCurrentOrg(org)}
                className={`gap-3 p-2.5 ${isSelected ? "bg-accent" : ""}`}
              >
                <div
                  className={`
                  flex size-9 shrink-0 items-center justify-center rounded-md text-xs font-bold
                  ${
                    isSelected
                      ? "bg-gradient-to-br from-primary to-primary/70 text-primary-foreground"
                      : "border border-border bg-muted text-muted-foreground"
                  }
                `}
                >
                  {getOrgInitials(org.name)}
                </div>
                <div className="flex-1 min-w-0">
                  <div className="flex items-center gap-2">
                    <span className="truncate font-medium">{org.name}</span>
                    {isSelected && (
                      <span className="shrink-0 rounded bg-primary/10 px-1.5 py-0.5 text-[10px] font-medium text-primary">
                        Current
                      </span>
                    )}
                  </div>
                  <div className="flex items-center gap-1 text-xs text-muted-foreground">
                    <RoleIconItem
                      className={`size-3 ${roleColors[membership.role]}`}
                    />
                    <span className="capitalize">{membership.role}</span>
                  </div>
                </div>
                {isSelected && (
                  <Check className="size-4 shrink-0 text-primary" />
                )}
              </DropdownMenuItem>
            );
          })}
          {canCreateOrg && (
            <>
              <DropdownMenuSeparator />
              <DropdownMenuItem
                onClick={() => setCreateDialogOpen(true)}
                className="gap-3 p-2.5"
              >
                <div className="flex size-9 items-center justify-center rounded-md border-2 border-dashed border-muted-foreground/30">
                  <Plus className="size-4 text-muted-foreground" />
                </div>
                <div className="flex-1">
                  <span className="font-medium">Create Organization</span>
                  <p className="text-xs text-muted-foreground">
                    Start a new workspace
                  </p>
                </div>
              </DropdownMenuItem>
            </>
          )}
        </DropdownMenuContent>
      </DropdownMenu>

      {canCreateOrg && (
        <CreateOrgDialog
          open={createDialogOpen}
          onOpenChange={setCreateDialogOpen}
          onSuccess={refreshOrganizations}
        />
      )}
    </>
  );
}

export function AppSidebar() {
  const location = useLocation();
  const { currentRole, currentOrg, memberships, setCurrentOrg } = useOrg();
  const { favorites } = useFavorites();

  // Split favorites by the selected organization. Nothing is shown until the org is known.
  const { currentFavorites, otherFavorites } = useMemo(() => {
    if (!currentOrg) return { currentFavorites: [], otherFavorites: [] };
    const memberOrgIds = new Set(memberships.map((m) => m.organization.id));
    const current: FavoriteProject[] = [];
    const other: FavoriteProject[] = [];
    for (const f of favorites) {
      if (f.organization?.id === currentOrg.id) current.push(f);
      else if (!f.organization || memberOrgIds.has(f.organization.id)) other.push(f);
    }
    return { currentFavorites: current, otherFavorites: other };
  }, [favorites, currentOrg, memberships]);

  const switchToOrg = (orgId: string) => {
    if (orgId === currentOrg?.id) return;
    const target = memberships.find((m) => m.organization.id === orgId)?.organization;
    if (!target) return;
    expectOrgSwitchTo(target.id);
    setCurrentOrg(target);
  };

  const visibleNavItems = visibleSidebarNavItems(currentRole);

  const isActive = (href: string) => {
    if (href === "/") return location.pathname === "/";
    return location.pathname === href || location.pathname.startsWith(href + "/");
  };

  return (
    <Sidebar collapsible="icon" variant="sidebar">
      <SidebarHeader>
        <SidebarMenu>
          <SidebarMenuItem>
            <SidebarMenuButton
              size="lg"
              asChild
              className="transition-none group-data-[collapsible=icon]:size-auto! group-data-[collapsible=icon]:h-9! group-data-[collapsible=icon]:w-10! group-data-[collapsible=icon]:px-0.5!"
            >
              <Link
                to={AppRoutes.dashboard}
                className="flex items-center gap-2 group-data-[collapsible=icon]:justify-center group-data-[collapsible=icon]:gap-0"
              >
                <div className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-gradient-to-br from-primary to-primary/70 group-data-[collapsible=icon]:size-7">
                  <span className="font-mono-display text-sm font-bold text-primary-foreground">
                    AI
                  </span>
                </div>
                <div className="grid flex-1 text-left leading-tight group-data-[collapsible=icon]:hidden">
                  <span className="truncate font-semibold tracking-tight">
                    Aixle Insights
                  </span>
                  <span className="truncate text-xs text-sidebar-foreground/60">
                    AI Tool Analytics
                  </span>
                </div>
              </Link>
            </SidebarMenuButton>
          </SidebarMenuItem>
        </SidebarMenu>
      </SidebarHeader>

      <SidebarContent className="pt-4">
        <SidebarGroup>
          <SidebarGroupContent>
            <SidebarMenu>
              {visibleNavItems.map((item) => (
                <SidebarMenuItem key={item.href}>
                  <SidebarMenuButton
                    asChild
                    isActive={isActive(item.href)}
                    tooltip={item.title}
                    className="h-9 group-data-[collapsible=icon]:size-auto! group-data-[collapsible=icon]:h-9! group-data-[collapsible=icon]:w-10! group-data-[collapsible=icon]:justify-center group-data-[collapsible=icon]:px-0.5!"
                  >
                    <Link to={item.href}>
                      <item.icon className="size-4" />
                      <span className="group-data-[collapsible=icon]:hidden">
                        {item.title}
                      </span>
                    </Link>
                  </SidebarMenuButton>
                </SidebarMenuItem>
              ))}
            </SidebarMenu>
          </SidebarGroupContent>
        </SidebarGroup>
      </SidebarContent>

      <SidebarFooter>
        {(currentFavorites.length > 0 || otherFavorites.length > 0) && (
          <>
            {currentFavorites.length > 0 && (
            <SidebarGroup>
              <SidebarGroupLabel>Favorites</SidebarGroupLabel>
              <SidebarGroupContent>
                <SidebarMenu>
                  {currentFavorites.map((p) => (
                    <SidebarMenuItem key={p.id}>
                      <SidebarMenuButton
                        asChild
                        isActive={isActive(AppRoutes.projects.detail(p.id))}
                        tooltip={p.name}
                        className="h-9 group-data-[collapsible=icon]:size-auto! group-data-[collapsible=icon]:h-9! group-data-[collapsible=icon]:w-10! group-data-[collapsible=icon]:justify-center group-data-[collapsible=icon]:px-0.5!"
                      >
                        <Link to={AppRoutes.projects.detail(p.id)}>
                          <Star className="size-4" />
                          <span className="group-data-[collapsible=icon]:hidden">
                            {p.name}
                          </span>
                        </Link>
                      </SidebarMenuButton>
                    </SidebarMenuItem>
                  ))}
                </SidebarMenu>
              </SidebarGroupContent>
            </SidebarGroup>
            )}
            {otherFavorites.length > 0 && (
              <SidebarGroup>
                <SidebarGroupLabel>Favorites · other orgs</SidebarGroupLabel>
                <SidebarGroupContent>
                  <SidebarMenu>
                    {otherFavorites.map((p) => {
                      const orgName = p.organization?.name ?? "Personal";
                      return (
                        <SidebarMenuItem key={p.id}>
                          <SidebarMenuButton
                            asChild
                            isActive={isActive(AppRoutes.projects.detail(p.id))}
                            tooltip={`${p.name} · ${orgName}`}
                            className="h-auto min-h-9 py-1 group-data-[collapsible=icon]:size-auto! group-data-[collapsible=icon]:h-9! group-data-[collapsible=icon]:w-10! group-data-[collapsible=icon]:justify-center group-data-[collapsible=icon]:px-0.5!"
                          >
                            <Link
                              to={AppRoutes.projects.detail(p.id)}
                              onClick={() => p.organization && switchToOrg(p.organization.id)}
                            >
                              <Star className="size-4 shrink-0" />
                              <span className="flex min-w-0 flex-1 flex-col group-data-[collapsible=icon]:hidden">
                                <span className="truncate" title={p.name}>{p.name}</span>
                                <span className="truncate text-xs text-sidebar-foreground/60" title={orgName}>
                                  {orgName}
                                </span>
                              </span>
                            </Link>
                          </SidebarMenuButton>
                        </SidebarMenuItem>
                      );
                    })}
                  </SidebarMenu>
                </SidebarGroupContent>
              </SidebarGroup>
            )}
            <SidebarSeparator />
          </>
        )}
        <SidebarMenu className="pt-3">
          <SidebarMenuItem>
            <OrgSwitcher />
          </SidebarMenuItem>
        </SidebarMenu>
      </SidebarFooter>
    </Sidebar>
  );
}
