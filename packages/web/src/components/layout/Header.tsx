import { useState, useEffect, type ComponentType } from "react";
import { Link, useNavigate } from "react-router-dom";
import { ArrowRight, Search, Command, Moon, Sun, Monitor, LogOut, User } from "lucide-react";
import { useTheme, type Theme } from "@/contexts/ThemeContext";
import { useOrg } from "@/contexts/OrgContext";
import { visibleCommandPaletteNavItems } from "@/lib/nav-items";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { SidebarTrigger } from "@/components/ui/sidebar";
import { Separator } from "@/components/ui/separator";
import { Breadcrumbs } from "./Breadcrumbs";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Command as CommandPrimitive,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
  CommandSeparator,
} from "@/components/ui/command";
import { NotificationPopover } from "@/components/notifications";
import { TimezonePickerPopover } from "./TimezonePickerPopover";
import { useAuth } from "@/contexts/AuthContext";
import { useImpersonation } from "@/contexts/ImpersonationContext";
import { useCurrentUser } from "@/hooks/useApi";
import { AvatarWithBadge } from "@/components/ui/avatar-with-badge";
import { RoleBadge } from "@/components/ui/role-badge";
import { AppRoutes } from "@/lib/routes";

function CommandPalette({
  open,
  onOpenChange,
  onNavigate,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onNavigate: (path: string) => void;
}) {
  const { currentRole } = useOrg();
  const navItems = visibleCommandPaletteNavItems(currentRole);

  const runCommand = (callback: () => void) => {
    onOpenChange(false);
    callback();
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="overflow-hidden p-0 shadow-lg">
        <DialogHeader className="sr-only">
          <DialogTitle>Command Palette</DialogTitle>
          <DialogDescription>Search or run commands</DialogDescription>
        </DialogHeader>
        <CommandPrimitive className="[&_[cmdk-group-heading]]:px-2 [&_[cmdk-group-heading]]:font-medium [&_[cmdk-group-heading]]:text-muted-foreground [&_[cmdk-group]:not([hidden])_~[cmdk-group]]:pt-0 [&_[cmdk-group]]:px-2 [&_[cmdk-input-wrapper]_svg]:size-5 [&_[cmdk-input]]:h-12 [&_[cmdk-item]]:px-2 [&_[cmdk-item]]:py-3 [&_[cmdk-item]_svg]:size-5">
          <CommandInput placeholder="Type a command or search..." />
          <CommandList className="max-h-96">
            <CommandEmpty>No results found.</CommandEmpty>
            <CommandGroup heading="Quick Actions">
              <CommandItem onSelect={() => runCommand(() => onNavigate(AppRoutes.events.root))}>
                <Search className="mr-2 size-4" />
                <span>Search events...</span>
              </CommandItem>
              {currentRole === "owner" && (
                <>
                  <CommandItem onSelect={() => runCommand(() => onNavigate(AppRoutes.projects.new))}>
                    <span className="mr-2">+</span>
                    <span>New project</span>
                  </CommandItem>
                  <CommandItem onSelect={() => runCommand(() => onNavigate(AppRoutes.integrations.root))}>
                    <span className="mr-2">+</span>
                    <span>Add integration</span>
                  </CommandItem>
                </>
              )}
            </CommandGroup>
            <CommandSeparator />
            <CommandGroup heading="Navigation">
              {navItems.map((item) => (
                <CommandItem
                  key={item.href}
                  value={item.title}
                  onSelect={() => runCommand(() => onNavigate(item.href))}
                >
                  <item.icon className="size-4" />
                  <span>{item.title}</span>
                  <ArrowRight className="ml-auto size-4" />
                </CommandItem>
              ))}
            </CommandGroup>
          </CommandList>
        </CommandPrimitive>
      </DialogContent>
    </Dialog>
  );
}

const themeOptions: { value: Theme; label: string; icon: ComponentType<{ className?: string }> }[] = [
  { value: "light", label: "Light", icon: Sun },
  { value: "dark", label: "Dark", icon: Moon },
  { value: "system", label: "System", icon: Monitor },
];

function UserMenu() {
  const { profile, logout } = useAuth();
  const { data: currentUser } = useCurrentUser();
  const { currentRole } = useOrg();
  const { isImpersonating } = useImpersonation();

  const displayName = isImpersonating
    ? (currentUser?.name || "User")
    : (currentUser?.name || profile?.name || "User");
  const displayEmail = isImpersonating
    ? currentUser?.email
    : (currentUser?.email || profile?.email);
  const avatarSrc = currentUser
    ? currentUser.avatarUrl || undefined
    : isImpersonating
      ? undefined
      : profile?.picture;

  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button variant="ghost" size="icon" className="size-8 rounded-full" aria-label="User menu">
          <AvatarWithBadge
            src={avatarSrc}
            name={displayName}
            email={displayEmail}
            size="md"
            className="shrink-0"
          />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" className="min-w-56">
        <DropdownMenuLabel className="font-normal">
          <div className="flex flex-col gap-1">
            <p className="text-sm font-medium">{displayName}</p>
            {currentRole && <RoleBadge role={currentRole} size="sm" />}
            {displayEmail && (
              <p className="text-xs text-muted-foreground">{displayEmail}</p>
            )}
          </div>
        </DropdownMenuLabel>
        <DropdownMenuSeparator />
        <DropdownMenuItem asChild>
          <Link to={AppRoutes.profile.root}>
            <User className="mr-2 size-4" />
            My Profile
          </Link>
        </DropdownMenuItem>
        <DropdownMenuSeparator />
        <DropdownMenuLabel className="text-xs font-normal text-muted-foreground">Theme</DropdownMenuLabel>
        <ThemeToggleItems />
        <DropdownMenuSeparator />
        <DropdownMenuItem onClick={logout} className="text-destructive">
          <LogOut className="mr-2 size-4" />
          Sign out
        </DropdownMenuItem>
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

function ThemeToggleItems() {
  const { theme, setTheme } = useTheme();

  return (
    <>
      {themeOptions.map(({ value, label, icon: Icon }) => (
        <DropdownMenuItem
          key={value}
          onClick={() => setTheme(value)}
          className={theme === value ? "bg-accent" : ""}
        >
          <Icon className="mr-2 size-4" />
          {label}
        </DropdownMenuItem>
      ))}
    </>
  );
}

export function Header() {
  const navigate = useNavigate();
  const [commandOpen, setCommandOpen] = useState(false);
  const { currentOrg } = useOrg();

  // Keyboard shortcut for command palette
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (e.key === "k" && (e.metaKey || e.ctrlKey)) {
        e.preventDefault();
        setCommandOpen((open) => !open);
      }
    };

    document.addEventListener("keydown", down);
    return () => document.removeEventListener("keydown", down);
  }, []);

  return (
    <>
      <header className="sticky top-0 z-50 flex h-14 shrink-0 items-center gap-2 border-b bg-background/95 px-3 md:px-4 backdrop-blur supports-[backdrop-filter]:bg-background/60">
        <SidebarTrigger className="-ml-1" />
        <Separator orientation="vertical" className="mr-2 h-4 hidden md:block" />

        <div className="hidden md:block">
          <Breadcrumbs />
        </div>

        <div className="ml-auto flex items-center gap-1 md:gap-2">
          <Button
            variant="ghost"
            className="relative h-8 w-8 md:w-64 lg:w-80 justify-center md:justify-start rounded-md bg-muted/50 text-sm font-normal text-muted-foreground shadow-none hover:bg-muted/70"
            onClick={() => setCommandOpen(true)}
          >
            <Search className="size-4 md:mr-2" />
            <span className="hidden md:inline-flex">Search...</span>
            <kbd className="pointer-events-none absolute right-1.5 top-1.5 hidden h-5 select-none items-center gap-1 rounded border bg-muted px-1.5 font-mono text-[10px] font-medium opacity-100 lg:flex">
              <span className="text-xs">
                <Command className="size-3" />
              </span>
              K
            </kbd>
          </Button>

          <NotificationPopover />
          <TimezonePickerPopover orgTimezone={currentOrg?.timezone ?? "UTC"} />
          <UserMenu />
        </div>
      </header>

      <CommandPalette open={commandOpen} onOpenChange={setCommandOpen} onNavigate={navigate} />
    </>
  );
}
