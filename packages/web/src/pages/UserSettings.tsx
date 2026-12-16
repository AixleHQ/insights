import { useRef, useState } from "react";
import { Routes, Route, Link, Navigate, useLocation } from "react-router-dom";
import { User, Settings2, Shield, Wrench, Loader2 } from "lucide-react";
import { useAuth } from "@/contexts/AuthContext";
import { useImpersonation } from "@/contexts/ImpersonationContext";
import { useOrg } from "@/contexts/OrgContext";
import { useTheme, type Theme } from "@/contexts/ThemeContext";
import {
  useCurrentUser,
  useUpdateCurrentUser,
  useUploadAvatar,
  useDeleteAvatar,
  useUserOrganizations,
  useUpdateUserSetting,
  useRetentionPolicy,
} from "@/hooks/useApi";
import { getApiErrorMessage } from "@/lib/api";
import { formatRetentionLabel, retentionOrder } from "@/lib/retention-utils";
import { cn } from "@/lib/utils";
import { AppRoutes } from "@/lib/routes";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { AvatarWithBadge } from "@/components/ui/avatar-with-badge";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { SettingsToolsSection } from "./SettingsToolsSection";

const navItems = [
  { title: "Profile", href: AppRoutes.profile.root, icon: User },
  { title: "Preferences", href: AppRoutes.profile.settings, icon: Settings2 },
  { title: "Security", href: AppRoutes.profile.settingsSecurity, icon: Shield },
  { title: "Tools", href: AppRoutes.profile.tools, icon: Wrench },
];

function UserSettingsNav() {
  const location = useLocation();

  return (
    <nav className="flex flex-col gap-1">
      {navItems.map((item) => {
        const isActive = location.pathname === item.href;
        return (
          <Link
            key={item.href}
            to={item.href}
            className={cn(
              "flex items-center gap-2 rounded-md px-3 py-2 text-sm font-medium transition-colors",
              isActive
                ? "bg-primary/10 text-primary"
                : "text-muted-foreground hover:bg-muted hover:text-foreground"
            )}
          >
            <item.icon className="size-4" />
            {item.title}
          </Link>
        );
      })}
    </nav>
  );
}

function ProfileSection() {
  const { profile } = useAuth();
  const { isImpersonating } = useImpersonation();
  const { data: currentUser } = useCurrentUser();
  const updateUser = useUpdateCurrentUser();
  const uploadAvatar = useUploadAvatar();
  const deleteAvatar = useDeleteAvatar();
  const fileInputRef = useRef<HTMLInputElement>(null);

  const [isEditing, setIsEditing] = useState(false);
  const [name, setName] = useState("");
  const [avatarPreviewUrl, setAvatarPreviewUrl] = useState("");
  const [error, setError] = useState<string | null>(null);

  // During impersonation, never fall back to the admin's Keycloak profile.
  const identityEmail = isImpersonating
    ? currentUser?.email
    : (currentUser?.email || profile?.email);
  const identityName = isImpersonating
    ? currentUser?.name
    : (currentUser?.name || profile?.name);

  function handleEdit() {
    setName(currentUser?.name ?? "");
    setAvatarPreviewUrl(currentUser?.avatarUrl ?? "");
    setError(null);
    setIsEditing(true);
  }

  function handleCancel() {
    setName(currentUser?.name ?? "");
    setAvatarPreviewUrl(currentUser?.avatarUrl ?? "");
    setError(null);
    setIsEditing(false);
  }

  function handleFileChange(e: React.ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0];
    if (!file) return;
    uploadAvatar.mutate(file, {
      onSuccess: (res) => {
        setAvatarPreviewUrl(res.data.avatarUrl ?? "");
      },
      onError: (err) =>
        setError(getApiErrorMessage(err, "Failed to upload image. Please try again.")),
    });
    e.target.value = "";
  }

  function handleRemoveAvatar() {
    if (updateUser.isPending || uploadAvatar.isPending || deleteAvatar.isPending) return;

    deleteAvatar.mutate(undefined, {
      onSuccess: () => {
        setAvatarPreviewUrl("");
      },
      onError: () => setError("Failed to remove avatar. Please try again."),
    });
  }

  function handleSave() {
    if (uploadAvatar.isPending || deleteAvatar.isPending || updateUser.isPending) return;

    setError(null);
    updateUser.mutate(
      { name: name || undefined },
      {
        onSuccess: () => setIsEditing(false),
        onError: (err: unknown) => {
          const apiError = err as { response?: { data?: { errors?: Record<string, string[]> } } };
          const errors = apiError?.response?.data?.errors;
          if (errors) {
            setError(Object.values(errors).flat().join(", "));
          } else {
            setError("Failed to save changes. Please try again.");
          }
        },
      }
    );
  }

  const displayName = identityName || "—";
  // Live draft while editing so initials match header/sidebar (word initials, not slice(0,2)).
  const avatarName = isEditing ? (name.trim() || identityName) : identityName;

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader className="flex flex-row items-center justify-between space-y-0">
          <div>
            <CardTitle>Profile</CardTitle>
            <CardDescription>Your personal information and account details.</CardDescription>
          </div>
          {isEditing ? (
            <div className="flex gap-2">
              <Button
                variant="outline"
                size="sm"
                onClick={handleCancel}
                disabled={updateUser.isPending || uploadAvatar.isPending || deleteAvatar.isPending}
              >
                Cancel
              </Button>
              <Button
                size="sm"
                onClick={handleSave}
                disabled={updateUser.isPending || uploadAvatar.isPending || deleteAvatar.isPending}
              >
                {updateUser.isPending && <Loader2 className="mr-2 size-4 animate-spin" />}
                Save Changes
              </Button>
            </div>
          ) : (
            <Button variant="outline" size="sm" onClick={handleEdit}>
              Edit
            </Button>
          )}
        </CardHeader>
        <CardContent className="space-y-4">
          {isEditing ? (
            <>
              <div className="flex items-center gap-3">
                <AvatarWithBadge
                  src={avatarPreviewUrl || undefined}
                  name={avatarName}
                  email={identityEmail}
                  size="lg"
                  className="shrink-0"
                />
                <Button
                  type="button"
                  variant="outline"
                  size="sm"
                  onClick={() => fileInputRef.current?.click()}
                  disabled={uploadAvatar.isPending || updateUser.isPending || deleteAvatar.isPending}
                >
                  {uploadAvatar.isPending && <Loader2 className="mr-2 size-4 animate-spin" />}
                  Upload Image
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  size="sm"
                  className="text-destructive border-destructive hover:bg-destructive/10"
                  onClick={handleRemoveAvatar}
                  disabled={deleteAvatar.isPending || updateUser.isPending || uploadAvatar.isPending || (!avatarPreviewUrl && !currentUser?.avatarUrl)}
                >
                  {deleteAvatar.isPending && <Loader2 className="mr-2 size-4 animate-spin" />}
                  Remove
                </Button>
                <input
                  ref={fileInputRef}
                  type="file"
                  accept="image/jpeg,image/png,image/gif,image/webp"
                  className="hidden"
                  onChange={handleFileChange}
                />
              </div>
              <div className="grid grid-cols-2 gap-4">
                <div className="space-y-2">
                  <Label htmlFor="display-name">Display Name</Label>
                  <Input
                    id="display-name"
                    value={name}
                    onChange={(e) => setName(e.target.value)}
                    placeholder="Your name"
                  />
                </div>
                <div className="space-y-2">
                  <Label htmlFor="email">Email</Label>
                  <Input
                    id="email"
                    value={identityEmail || ""}
                    disabled
                    readOnly
                  />
                </div>
              </div>
              {error && <p className="text-sm text-destructive">{error}</p>}
            </>
          ) : (
            <>
              <AvatarWithBadge
                src={currentUser?.avatarUrl || undefined}
                name={avatarName}
                email={identityEmail}
                size="lg"
                className="shrink-0"
              />
              <div className="grid grid-cols-2 gap-4">
                <div className="space-y-1">
                  <p className="type-label">Name</p>
                  <p className="text-sm text-muted-foreground">{displayName}</p>
                </div>
                <div className="space-y-1">
                  <p className="type-label">Email</p>
                  <p className="text-sm text-muted-foreground">{identityEmail || "—"}</p>
                </div>
              </div>
            </>
          )}
        </CardContent>
      </Card>
    </div>
  );
}

const themeOptions: { value: Theme; label: string }[] = [
  { value: "light", label: "Light" },
  { value: "dark", label: "Dark" },
  { value: "system", label: "System" },
];

function PreferencesSection() {
  const { theme, setTheme } = useTheme();
  const { data: currentUser } = useCurrentUser();
  const { data: orgs, isLoading: orgsLoading } = useUserOrganizations();
  const updateSetting = useUpdateUserSetting();

  const savedDefaultOrgId = currentUser?.settings?.default_org_id ?? "";

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader>
          <CardTitle>Preferences</CardTitle>
          <CardDescription>Customize your experience in Aixle Insights.</CardDescription>
        </CardHeader>
        <CardContent className="space-y-6">
          <div className="space-y-2">
            <Label htmlFor="theme-select">Theme</Label>
            <Select value={theme} onValueChange={(v) => setTheme(v as Theme)}>
              <SelectTrigger id="theme-select" className="w-48">
                <SelectValue placeholder="Select theme" />
              </SelectTrigger>
              <SelectContent>
                {themeOptions.map(({ value, label }) => (
                  <SelectItem key={value} value={value}>
                    {label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <p className="type-caption text-muted-foreground">
              Changes apply immediately and are saved to your account.
            </p>
          </div>

          <div className="space-y-2">
            <Label htmlFor="default-org-select">Default Organization</Label>
            {orgsLoading ? (
              <Skeleton className="h-9 w-48" />
            ) : (
              <Select
                value={savedDefaultOrgId}
                onValueChange={(v) =>
                  updateSetting.mutate({ key: "default_org_id", value: v })
                }
              >
                <SelectTrigger id="default-org-select" className="w-48">
                  <SelectValue placeholder="Select organisation" />
                </SelectTrigger>
                <SelectContent>
                  {(orgs ?? []).map((org) => (
                    <SelectItem key={org.id} value={org.id}>
                      {org.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            )}
            <p className="type-caption text-muted-foreground">
              Used when you log in on a new device or browser.
            </p>
          </div>
        </CardContent>
      </Card>
      <PersonalRetentionPreferenceCard />
    </div>
  );
}

const PERSONAL_RETENTION_OPTIONS = [
  "30_days",
  "60_days",
  "90_days",
  "180_days",
  "365_days",
  "730_days",
] as const;

function PersonalRetentionPreferenceCard() {
  const { currentOrg } = useOrg();
  const { data: orgPolicy, isLoading: orgLoading } = useRetentionPolicy(currentOrg?.id || "");
  const { data: currentUser, isLoading: userLoading } = useCurrentUser();
  const updateSetting = useUpdateUserSetting();

  const orgMax = orgPolicy?.toolEventsRetention ?? "90_days";
  const allowedOptions = PERSONAL_RETENTION_OPTIONS.filter(
    (value) => retentionOrder(value) <= retentionOrder(orgMax)
  );
  const saved = currentUser?.settings?.personal_tool_events_retention ?? "";
  const exceedsCeiling = !!saved && retentionOrder(saved) > retentionOrder(orgMax);

  return (
    <Card>
      <CardHeader>
        <CardTitle>Data Retention Preference</CardTitle>
        <CardDescription>
          Personal retention cannot exceed the org maximum ({formatRetentionLabel(orgMax)}).
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-2">
        {orgLoading || userLoading ? (
          <Skeleton className="h-9 w-48" />
        ) : (
          <>
            <Select
              value={saved || "__inherit__"}
              onValueChange={(v) =>
                updateSetting.mutate({
                  key: "personal_tool_events_retention",
                  value: v === "__inherit__" ? "" : v,
                })
              }
            >
              <SelectTrigger className="w-full sm:max-w-xs">
                <SelectValue placeholder="Use org default" />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="__inherit__">Use org default</SelectItem>
                {allowedOptions.map((value) => (
                  <SelectItem key={value} value={value}>
                    {formatRetentionLabel(value)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {exceedsCeiling && (
              <p className="text-xs text-destructive">
                Current value exceeds org max. Choose a shorter period.
              </p>
            )}
          </>
        )}
      </CardContent>
    </Card>
  );
}

function SecuritySection() {
  const { data: currentUser, isLoading } = useCurrentUser();

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader>
          <CardTitle>Security</CardTitle>
          <CardDescription>Account security information and session details.</CardDescription>
        </CardHeader>
        <CardContent className="space-y-6">
          <div className="space-y-1.5">
            <Label>Email address</Label>
            {isLoading ? (
              <Skeleton className="h-4 w-48" />
            ) : (
              <p className="text-sm text-muted-foreground">{currentUser?.email}</p>
            )}
          </div>

          <div className="space-y-1.5">
            <Label>Last sign-in</Label>
            {isLoading ? (
              <Skeleton className="h-4 w-36" />
            ) : (
              <p className="text-sm text-muted-foreground">
                {currentUser?.lastSignInAt
                  ? new Date(currentUser.lastSignInAt).toLocaleString()
                  : "No sign-in recorded"}
              </p>
            )}
          </div>

          <div className="rounded-md border bg-muted/30 p-4">
            <p className="text-sm text-muted-foreground">
              Password and authentication settings are managed through your identity provider.
              Contact your administrator to change your password or update multi-factor
              authentication.
            </p>
          </div>
        </CardContent>
      </Card>
    </div>
  );
}

export function UserSettings() {
  return (
    <div className="space-y-6">
      <div>
        <h1 className="type-h2">My Profile</h1>
        <p className="text-sm text-muted-foreground">Manage your profile and preferences.</p>
      </div>
      <div className="flex flex-col gap-8 md:flex-row">
        <aside className="w-full md:w-48 shrink-0">
          <UserSettingsNav />
        </aside>
        <div className="flex-1 min-w-0">
          <Routes>
            <Route index element={<ProfileSection />} />
            <Route path="settings" element={<PreferencesSection />} />
            <Route path="settings/security" element={<SecuritySection />} />
            <Route path="tools" element={<SettingsToolsSection />} />
            <Route path="*" element={<Navigate to={AppRoutes.profile.root} replace />} />
          </Routes>
        </div>
      </div>
    </div>
  );
}
