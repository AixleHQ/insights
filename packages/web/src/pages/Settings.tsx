import { useState, useEffect } from "react";
import { Routes, Route, Link, useLocation, Navigate } from "react-router-dom";
import { ModelPricingSettings } from "./ModelPricingSettings";
import {
  Building2,
  Database,
  Shield,
  Bell,
  Loader2,
  Save,
  ChevronLeft,
  ChevronRight,
  X,
  FileSearch,
  DollarSign,
  History,
} from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import {
  useOrganization,
  useUpdateOrganization,
  useRetentionPolicy,
  useUpdateRetentionPolicy,
  useRetentionPreview,
  useRetentionLogs,
  useOrganizationSettings,
  useUpdateOrganizationSetting,
  useDeleteOrganizationSetting,
  useOrganizationAuditLogs,
  useCurrentUser,
  useAlerts,
  type AuditLogFilters,
} from "@/hooks/useApi";
import { formatTokens, formatCost, formatDateTime, formatLongUsDate } from "@/lib/formatters";
import { formatRetentionLabel, retentionOrder } from "@/lib/retention-utils";
import {
  CURATED_DASHBOARD_TIMEZONES,
  resolveDashboardTimezone,
} from "@/lib/display-timezone";
import type { Alert, AlertSeverity } from "@/lib/types";
import { AUDIT_ACTION_LABELS, SCOPE_AUDIT_ACTION_OPTIONS } from "@/lib/audit-actions";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { cn } from "@/lib/utils";
import { AppRoutes } from "@/lib/routes";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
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
import { UnifiedAuditTimelineTab } from "@/components/audit/UnifiedAuditTimelineTab";

// value column is jsonb — may come back as boolean or legacy string "true"/"false"

function parseBoolSetting(value: unknown, defaultVal: boolean): boolean {
  if (value === undefined || value === null) return defaultVal;
  if (value === false || value === "false") return false;
  if (value === true || value === "true") return true;
  return defaultVal;
}

const navItems = [
  { title: "General", href: AppRoutes.settings.root, icon: Building2 },
  { title: "Data & Retention", href: AppRoutes.settings.retention, icon: Database },
  { title: "Alerts", href: AppRoutes.settings.alerts, icon: Bell },
  { title: "Model Pricing", href: AppRoutes.settings.pricing, icon: DollarSign },
  { title: "Security & Audit", href: AppRoutes.settings.security, icon: FileSearch },
];

function SettingsNav() {
  const location = useLocation();

  return (
    <nav className="flex flex-col gap-2">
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

export function GeneralSettings() {
  const { currentOrg, hasRole, setCurrentOrg, refreshOrganizations } = useOrg();
  const isOwner = hasRole("owner");
  const { data: org, isLoading } = useOrganization(currentOrg?.id || "");
  const { data: settings, isLoading: isLoadingSettings } = useOrganizationSettings(currentOrg?.id || "");
  const updateOrg = useUpdateOrganization();
  const updateSetting = useUpdateOrganizationSetting();
  const updateConfidence = useUpdateOrganizationSetting();
  const deleteSetting = useDeleteOrganizationSetting();

  const [formData, setFormData] = useState({
    name: "",
    slug: "",
    description: "",
  });
  const [hasChanges, setHasChanges] = useState(false);
  const [emailDomain, setEmailDomain] = useState("");
  const [confidenceError, setConfidenceError] = useState("");

  const settingValue = (key: string) =>
    (settings as { data: Array<{ key: string; value: string }> })?.data?.find(
      (s) => s.key === key
    )?.value;

  const savedEmailDomain = settingValue("allowed_email_domain") ?? "";
  const savedConfidence = settingValue("min_attribution_confidence") ?? "0.7";
  const [confidenceInput, setConfidenceInput] = useState(savedConfidence);

  // Update form when org data loads
  useEffect(() => {
    if (org) {
      setFormData((prev) => {
        const newData = {
          name: org.name || "",
          slug: org.slug || "",
          description: org.description || "",
        };
        // Only update if data actually changed
        if (prev.name !== newData.name || prev.slug !== newData.slug || prev.description !== newData.description) {
          return newData;
        }
        return prev;
      });
    }
  }, [org]);

  useEffect(() => {
    setEmailDomain(savedEmailDomain);
  }, [savedEmailDomain]);

  useEffect(() => {
    setConfidenceInput(savedConfidence);
  }, [savedConfidence]);

  const handleChange = (field: string, value: string) => {
    setFormData((prev) => ({ ...prev, [field]: value }));
    setHasChanges(true);
  };

  const handleSave = async () => {
    if (!currentOrg) return;
    try {
      await updateOrg.mutateAsync({ id: currentOrg.id, data: formData });
      setHasChanges(false);
    } catch (error) {
      console.error("Failed to save:", error);
    }
  };

  const handleSaveEmailDomain = async () => {
    if (!currentOrg) return;
    try {
      const trimmed = emailDomain.trim().toLowerCase();
      if (!trimmed && savedEmailDomain) {
        await deleteSetting.mutateAsync({ orgId: currentOrg.id, key: "allowed_email_domain" });
      } else if (trimmed) {
        await updateSetting.mutateAsync({
          orgId: currentOrg.id,
          key: "allowed_email_domain",
          value: trimmed,
        });
      }
    } catch (error) {
      console.error("Failed to save email domain:", error);
    }
  };

  const handleSaveConfidence = async () => {
    if (!currentOrg) return;
    const val = parseFloat(confidenceInput);
    if (Number.isNaN(val) || val < 0 || val > 1) {
      setConfidenceError("Must be a number between 0.0 and 1.0");
      return;
    }
    setConfidenceError("");
    try {
      await updateConfidence.mutateAsync({
        orgId: currentOrg.id,
        key: "min_attribution_confidence",
        value: val,
      });
    } catch (error) {
      console.error("Failed to update attribution confidence:", error);
    }
  };

  if (isLoading || isLoadingSettings) {
    return (
      <div className="space-y-6">
        <Skeleton className="h-8 w-48" />
        <Skeleton className="h-[200px]" />
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <div>
        <h2 className="type-h4">General Settings</h2>
        <p className="text-sm text-muted-foreground">
          Manage your organization's basic information
        </p>
      </div>

      <Card>
        <CardHeader className="flex flex-row items-start justify-between">
          <div>
            <CardTitle className="type-body-lg">Organization Details</CardTitle>
            <CardDescription>Your organization's name and identity settings.</CardDescription>
          </div>
          <Button
            size="sm"
            variant="secondary"
            className="border"
            onClick={handleSave}
            disabled={updateOrg.isPending || !hasChanges}
          >
            {updateOrg.isPending && <Loader2 className="mr-2 size-4 animate-spin" />}
            Save Changes
          </Button>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="name">Organization Name</Label>
            <Input
              id="name"
              value={formData.name || org?.name || ""}
              onChange={(e) => handleChange("name", e.target.value)}
            />
          </div>
          <div className="space-y-2">
            <Label htmlFor="slug">URL Slug</Label>
            <Input
              id="slug"
              value={formData.slug || org?.slug || ""}
              onChange={(e) => handleChange("slug", e.target.value)}
            />
            <p className="type-caption text-muted-foreground">
              This is used in URLs and cannot be easily changed
            </p>
          </div>
          <div className="space-y-2">
            <Label htmlFor="description">Description</Label>
            <Input
              id="description"
              value={formData.description}
              onChange={(e) => handleChange("description", e.target.value)}
              placeholder="A brief description of your organization"
            />
          </div>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Organization default timezone</CardTitle>
          <CardDescription>
            Sets the day boundaries and labels every member sees on the project dashboard.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-2">
          <Label htmlFor="dashboard-timezone">Organization default timezone</Label>
          <Select
            value={resolveDashboardTimezone(org?.timezone)}
            disabled={!isOwner || updateSetting.isPending}
            onValueChange={async (tz) => {
              if (!currentOrg) return;
              try {
                await updateSetting.mutateAsync({
                  orgId: currentOrg.id,
                  key: "timezone",
                  value: tz,
                });
                setCurrentOrg({ ...currentOrg, timezone: tz });
                await refreshOrganizations();
              } catch (error) {
                console.error("Failed to save timezone:", error);
              }
            }}
          >
            <SelectTrigger id="dashboard-timezone" className="max-w-sm">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(CURATED_DASHBOARD_TIMEZONES as readonly string[]).includes(
                resolveDashboardTimezone(org?.timezone),
              )
                ? CURATED_DASHBOARD_TIMEZONES.map((tz) => (
                    <SelectItem key={tz} value={tz}>
                      {tz}
                    </SelectItem>
                  ))
                : [
                    resolveDashboardTimezone(org?.timezone),
                    ...CURATED_DASHBOARD_TIMEZONES,
                  ].map((tz) => (
                    <SelectItem key={tz} value={tz}>
                      {tz}
                    </SelectItem>
                  ))}
            </SelectContent>
          </Select>
        </CardContent>
      </Card>

      <Card>
        <CardHeader className="flex flex-row items-start justify-between">
          <div>
            <CardTitle className="type-body-lg">Email Domain Auto-Join</CardTitle>
            <CardDescription>
              Users who register with this email domain will automatically join your organization
            </CardDescription>
          </div>
          <Button
            size="sm"
            variant="secondary"
            className="border"
            onClick={handleSaveEmailDomain}
            disabled={updateSetting.isPending || deleteSetting.isPending || emailDomain.trim().toLowerCase() === savedEmailDomain}
          >
            {updateSetting.isPending && <Loader2 className="mr-2 size-4 animate-spin" />}
            Save Changes
          </Button>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="emailDomain">Allowed Email Domain</Label>
            <div className="relative">
              <span className="absolute left-3 top-1/2 -translate-y-1/2 text-sm text-muted-foreground">@</span>
              <Input
                id="emailDomain"
                className="pl-7"
                value={emailDomain}
                onChange={(e) => setEmailDomain(e.target.value)}
                placeholder="example.com"
              />
            </div>
            <p className="type-caption text-muted-foreground">
              Leave empty to disable auto-join. Only one domain is supported per organization.
            </p>
          </div>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Event Attribution</CardTitle>
          <CardDescription>
            Configure the automatic attribution confidence threshold for this organisation
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="min-attribution-confidence">
              Minimum attribution confidence
            </Label>
            <p className="type-caption text-muted-foreground">
              Events where the best correlation candidate scores below this threshold
              are left unattributed for manual review. Default: 0.7. Range: 0.0 – 1.0.
            </p>
            <div className="flex items-center gap-2">
              <Input
                id="min-attribution-confidence"
                type="number"
                min={0}
                max={1}
                step={0.05}
                value={confidenceInput}
                onChange={(e) => {
                  setConfidenceInput(e.target.value);
                  setConfidenceError("");
                }}
                className="w-28"
              />
              <Button
                size="sm"
                onClick={handleSaveConfidence}
                disabled={updateConfidence.isPending}
              >
                {updateConfidence.isPending ? (
                  <Loader2 className="size-4 animate-spin" />
                ) : (
                  <Save className="mr-2 size-4" />
                )}
                Save
              </Button>
            </div>
            {confidenceError && (
              <p className="text-xs text-destructive">{confidenceError}</p>
            )}
          </div>
        </CardContent>
      </Card>
    </div>
  );
}

export function DataRetentionSettings() {
  const { currentOrg, hasRole } = useOrg();
  const isOwner = hasRole("owner");

  const { data: retentionPolicy, isLoading: isLoadingPolicy } = useRetentionPolicy(currentOrg?.id || "");
  const { data: preview, isLoading: isLoadingPreview } = useRetentionPreview(
    isOwner ? (currentOrg?.id || "") : ""
  );
  const [page, setPage] = useState(1);
  const [pendingChange, setPendingChange] = useState<{
    field: string;
    value: string;
    currentLabel: string;
    newLabel: string;
  } | null>(null);
  const updateRetention = useUpdateRetentionPolicy();
  const { data: logsData, isLoading: isLoadingLogs } = useRetentionLogs(
    isOwner ? (currentOrg?.id || "") : "",
    page
  );

  const applyRetentionChange = async (field: string, value: string) => {
    if (!currentOrg) return;
    try {
      await updateRetention.mutateAsync({ orgId: currentOrg.id, data: { [field]: value } });
    } catch (error) {
      console.error("Failed to update retention:", error);
    }
  };

  const handleRetentionChange = (field: string, currentValue: string, newValue: string) => {
    if (retentionOrder(newValue) < retentionOrder(currentValue)) {
      setPendingChange({
        field,
        value: newValue,
        currentLabel: formatRetentionLabel(currentValue),
        newLabel: formatRetentionLabel(newValue),
      });
    } else {
      applyRetentionChange(field, newValue);
    }
  };

  if (!isOwner) {
    return (
      <div className="space-y-6">
        <div>
          <h2 className="type-h4">Data & Retention</h2>
        </div>
        <Card>
          <CardContent className="flex flex-col items-center justify-center py-12 text-center">
            <Shield className="mb-3 size-10 text-muted-foreground/40" />
            <p className="type-label">Access restricted</p>
            <p className="type-caption text-muted-foreground">
              Only organization owners can view retention history and purge previews.
            </p>
          </CardContent>
        </Card>
      </div>
    );
  }

  const toolEventsRetention = retentionPolicy?.toolEventsRetention ?? "90_days";
  const retentionDays = parseInt(toolEventsRetention.split("_")[0], 10);

  const logs = logsData?.data ?? [];
  const meta = logsData?.meta;

  const statusVariant = (status: string): "default" | "secondary" | "destructive" | "outline" => {
    if (status === "success") return "default";
    if (status === "partial") return "secondary";
    return "destructive";
  };

  const organizationContent = (
    <div className="space-y-6">
      {/* Panel 1 — Active Policy Summary */}
      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Active Policy</CardTitle>
          <CardDescription>Current data retention configuration for your organization</CardDescription>
        </CardHeader>
        <CardContent>
          {isLoadingPolicy ? (
            <Skeleton className="h-5 w-72" />
          ) : (
            <p className="text-sm text-muted-foreground">
              {`Data older than ${retentionDays} days is automatically deleted.`}
            </p>
          )}
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Data Retention</CardTitle>
          <CardDescription>
            Configure how long data is retained
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="grid gap-4 md:grid-cols-2">
            <div className="space-y-2">
              <Label>Raw Event TTL</Label>
              <Select
                value={retentionPolicy?.rawEventTtl || "24_hours"}
                onValueChange={(value) =>
                  handleRetentionChange("raw_event_ttl", retentionPolicy?.rawEventTtl || "24_hours", value)
                }
                disabled={isLoadingPolicy}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="6_hours">6 hours</SelectItem>
                  <SelectItem value="12_hours">12 hours</SelectItem>
                  <SelectItem value="24_hours">24 hours</SelectItem>
                  <SelectItem value="48_hours">48 hours</SelectItem>
                  <SelectItem value="72_hours">72 hours</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>Tool Events</Label>
              <Select
                value={retentionPolicy?.toolEventsRetention || "90_days"}
                onValueChange={(value) =>
                  handleRetentionChange("tool_events_retention", retentionPolicy?.toolEventsRetention || "90_days", value)
                }
                disabled={isLoadingPolicy}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="30_days">30 days</SelectItem>
                  <SelectItem value="60_days">60 days</SelectItem>
                  <SelectItem value="90_days">90 days</SelectItem>
                  <SelectItem value="180_days">6 months</SelectItem>
                  <SelectItem value="365_days">1 year</SelectItem>
                  <SelectItem value="730_days">2 years</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>Hourly Aggregates</Label>
              <Select
                value={retentionPolicy?.hourlyAggregateRetention || "365_days"}
                onValueChange={(value) =>
                  handleRetentionChange("hourly_aggregate_retention", retentionPolicy?.hourlyAggregateRetention || "365_days", value)
                }
                disabled={isLoadingPolicy}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="90_days">90 days</SelectItem>
                  <SelectItem value="180_days">6 months</SelectItem>
                  <SelectItem value="365_days">1 year</SelectItem>
                  <SelectItem value="730_days">2 years</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>Daily Aggregates</Label>
              <Select
                value={retentionPolicy?.dailyAggregateRetention || "forever"}
                onValueChange={(value) =>
                  handleRetentionChange("daily_aggregate_retention", retentionPolicy?.dailyAggregateRetention || "forever", value)
                }
                disabled={isLoadingPolicy}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="365_days">1 year</SelectItem>
                  <SelectItem value="730_days">2 years</SelectItem>
                  <SelectItem value="1095_days">3 years</SelectItem>
                  <SelectItem value="forever">Forever</SelectItem>
                </SelectContent>
              </Select>
            </div>
          </div>
        </CardContent>
      </Card>

      <AlertDialog open={!!pendingChange} onOpenChange={(open) => !open && setPendingChange(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Reduce retention period?</AlertDialogTitle>
            <AlertDialogDescription>
              You are reducing the retention from{" "}
              <strong>{pendingChange?.currentLabel}</strong> to{" "}
              <strong>{pendingChange?.newLabel}</strong>. Data older than the
              new limit may be permanently deleted. This action cannot be undone.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction
              className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
              onClick={() => {
                if (pendingChange) {
                  applyRetentionChange(pendingChange.field, pendingChange.value);
                  setPendingChange(null);
                }
              }}
            >
              Reduce retention
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>

      {/* Panel 2 — Next Purge Preview */}
      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Next Purge Preview</CardTitle>
          <CardDescription>
            Estimated impact of the next scheduled purge run
          </CardDescription>
        </CardHeader>
        <CardContent>
          {isLoadingPreview ? (
            <div className="space-y-2">
              <Skeleton className="h-5 w-48" />
              <Skeleton className="h-5 w-36" />
            </div>
          ) : preview ? (
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-sm">
                <span className="text-muted-foreground">Cutoff date:</span>
                <span className="font-medium">
                  {preview.cutoffDate
                    ? formatLongUsDate(new Date(preview.cutoffDate))
                    : "N/A (retention is forever)"}
                </span>
              </div>
              <div className="flex items-center gap-2 text-sm">
                <span className="text-muted-foreground">Estimated records to delete:</span>
                <span className="font-mono font-medium">
                  {preview.estimatedRecords === null
                    ? "N/A"
                    : formatTokens(preview.estimatedRecords)}
                </span>
              </div>
            </div>
          ) : (
            <p className="text-sm text-muted-foreground">Unable to load preview.</p>
          )}
        </CardContent>
      </Card>

      {/* Panel 3 — Purge History */}
      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Purge History</CardTitle>
          <CardDescription>Log of all past data purge runs for your organization</CardDescription>
        </CardHeader>
        <CardContent className="pb-6 pt-0 px-4">
          {isLoadingLogs ? (
            <div className="space-y-2 px-2">
              {Array.from({ length: 5 }).map((_, i) => (
                <Skeleton key={i} className="h-10 w-full" />
              ))}
            </div>
          ) : logs.length === 0 ? (
            <div className="flex flex-col items-center justify-center py-12 text-center">
              <History className="mb-3 size-10 text-muted-foreground/40" />
              <p className="type-label">No purge history yet</p>
              <p className="type-caption text-muted-foreground">
                Past purge runs will appear here once the retention job has executed.
              </p>
            </div>
          ) : (
            <Table>
              <TableHeader>
                <TableRow className="border-b border-border/50 bg-muted/80">
                  <TableHead className="text-muted-foreground type-caption font-medium">Date run</TableHead>
                  <TableHead className="text-muted-foreground type-caption font-medium">Policy</TableHead>
                  <TableHead className="text-muted-foreground type-caption font-medium">Retention window</TableHead>
                  <TableHead className="text-muted-foreground type-caption font-medium">Records deleted</TableHead>
                  <TableHead className="text-muted-foreground type-caption font-medium">Status</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {logs.map((log) => (
                  <TableRow key={log.id}>
                    <TableCell className="whitespace-nowrap text-xs text-muted-foreground">
                      {formatDateTime(log.jobRunAt)}
                    </TableCell>
                    <TableCell>
                      <Badge variant="outline" className="text-xs capitalize text-muted-foreground">
                        {log.retentionPolicyType}
                      </Badge>
                    </TableCell>
                    <TableCell className="text-sm text-muted-foreground">
                      {log.retentionDaysApplied} days
                    </TableCell>
                    <TableCell className="font-mono text-sm text-muted-foreground">
                      {formatTokens(log.recordsDeleted)}
                    </TableCell>
                    <TableCell>
                      <Badge
                        variant={statusVariant(log.status)}
                        className={`text-xs capitalize${log.status === "success" ? " border-success/30 bg-success/15 text-success" : ""}`}
                      >
                        {log.status}
                      </Badge>
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>

      {meta && meta.total_pages > 1 && (
        <div className="flex items-center justify-between">
          <p className="text-sm text-muted-foreground">
            Page {meta.current_page} of {meta.total_pages} ({meta.total_count} entries)
          </p>
          <div className="flex gap-2">
            <Button
              size="sm"
              variant="outline"
              disabled={page <= 1}
              onClick={() => setPage((p) => p - 1)}
            >
              <ChevronLeft className="size-4" />
              Previous
            </Button>
            <Button
              size="sm"
              variant="outline"
              disabled={page >= meta.total_pages}
              onClick={() => setPage((p) => p + 1)}
            >
              Next
              <ChevronRight className="size-4" />
            </Button>
          </div>
        </div>
      )}
    </div>
  );

  // Unified Timeline for retention is not implemented — do not show a stub tab.
  // (Security settings still exposes the real UnifiedAuditTimelineTab.)
  return (
    <div className="space-y-6">
      <div>
        <h2 className="type-h4">Data & Retention</h2>
        <p className="text-sm text-muted-foreground">
          Active retention policy, upcoming purge preview, and history of past purge runs
        </p>
      </div>
      {organizationContent}
    </div>
  );
}

export function AlertSettings() {
  const { currentOrg } = useOrg();
  const { data: settings, isLoading: isLoadingSettings } = useOrganizationSettings(currentOrg?.id || "");
  const { data: retentionPolicy, isLoading: isLoadingRetention } = useRetentionPolicy(currentOrg?.id || "");
  const { data: alertsData, isLoading: isLoadingAlerts, isError: isErrorAlerts } = useAlerts(currentOrg?.id || "");
  const updateRetentionPolicy = useUpdateRetentionPolicy();
  const updateSetting = useUpdateOrganizationSetting();

  const getSetting = (key: string) =>
    (settings as { data: Array<{ key: string; value: unknown }> })?.data?.find(
      (s) => s.key === key
    )?.value;

  const riskCritical = parseBoolSetting(getSetting("alert_risk_critical"), true);
  const riskHigh = parseBoolSetting(getSetting("alert_risk_high"), true);
  const usageSpike = parseBoolSetting(getSetting("alert_usage_spike"), true);

  // Alert History filters
  const [alertTypeFilter, setAlertTypeFilter] = useState<string>("all");
  const [alertStatusFilter, setAlertStatusFilter] = useState<string>("all");

  const allAlerts: Alert[] = (alertsData as Alert[] | undefined) ?? [];

  const filteredAlerts = allAlerts.filter((a) => {
    const matchesType = alertTypeFilter === "all" || a.severity === alertTypeFilter;
    const matchesStatus =
      alertStatusFilter === "all"
        ? true
        : alertStatusFilter === "unread"
        ? !a.is_read
        : a.is_read;
    return matchesType && matchesStatus;
  });

  const severityAlertVariant = (severity: AlertSeverity): "default" | "secondary" | "destructive" | "outline" => {
    if (severity === "critical" || severity === "error") return "destructive";
    if (severity === "warning") return "secondary";
    return "outline";
  };

  // Cost/token thresholds are stored on the retention policy record
  const [costDollars, setCostDollars] = useState("");
  const [tokenThreshold, setTokenThreshold] = useState("");
  const [thresholdDirty, setThresholdDirty] = useState(false);

  useEffect(() => {
    if (retentionPolicy && !thresholdDirty) {
      setCostDollars(
        retentionPolicy.costThresholdCents != null
          ? String(retentionPolicy.costThresholdCents / 100)
          : ""
      );
      setTokenThreshold(
        retentionPolicy.tokenThreshold != null
          ? String(retentionPolicy.tokenThreshold)
          : ""
      );
    }
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [retentionPolicy]);

  const handleSaveThresholds = () => {
    if (!currentOrg) return;
    updateRetentionPolicy.mutate({
      orgId: currentOrg.id,
      data: {
        cost_threshold_cents: costDollars !== "" ? Math.round(parseFloat(costDollars) * 100) : null,
        token_threshold: tokenThreshold !== "" ? parseInt(tokenThreshold, 10) : null,
        alert_enabled: true,
      },
    });
    setThresholdDirty(false);
  };

  const updateAlertSetting = async (key: string, value: unknown) => {
    if (!currentOrg) return;
    try {
      await updateSetting.mutateAsync({ orgId: currentOrg.id, key, value });
    } catch (error) {
      console.error("Failed to update setting:", error);
    }
  };

  if (isLoadingSettings || isLoadingRetention) {
    return (
      <div className="space-y-6">
        <Skeleton className="h-8 w-48" />
        <Skeleton className="h-[300px]" />
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <div>
        <h2 className="type-h4">Alert Settings</h2>
        <p className="text-sm text-muted-foreground">
          Configure when and how you receive alerts
        </p>
      </div>

      <Card>
        <CardHeader className="flex flex-row items-start justify-between">
          <div>
            <CardTitle className="type-body-lg">Cost &amp; Token Thresholds</CardTitle>
            <CardDescription>
              Get notified when usage exceeds these limits.
              {retentionPolicy?.costThresholdCents != null && (
                <> Current: <span className="text-foreground font-mono">{formatCost(retentionPolicy.costThresholdCents / 100)}</span> / {retentionPolicy.tokenThreshold != null ? <span className="text-foreground font-mono">{formatTokens(retentionPolicy.tokenThreshold)} tokens</span> : "no token limit"}.</>
              )}
            </CardDescription>
          </div>
          <Button
            size="sm"
            variant="secondary"
            className="border"
            onClick={handleSaveThresholds}
            disabled={!thresholdDirty || updateRetentionPolicy.isPending}
          >
            {updateRetentionPolicy.isPending ? "Saving…" : "Save thresholds"}
          </Button>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="flex gap-4 flex-wrap">
            <div className="flex-1 space-y-2">
              <Label htmlFor="costThreshold">Cost Threshold (USD)</Label>
              <Input
                id="costThreshold"
                type="number"
                min={0}
                step={0.01}
                placeholder="e.g. 500"
                value={costDollars}
                onChange={(e) => { setCostDollars(e.target.value); setThresholdDirty(true); }}
              />
            </div>
            <div className="flex-1 space-y-2">
              <Label htmlFor="tokenThreshold">Token Threshold</Label>
              <Input
                id="tokenThreshold"
                type="number"
                min={0}
                placeholder="e.g. 1000000"
                value={tokenThreshold}
                onChange={(e) => { setTokenThreshold(e.target.value); setThresholdDirty(true); }}
              />
            </div>
          </div>
          {updateRetentionPolicy.isError && (
            <p className="text-sm text-destructive">Failed to save. Please try again.</p>
          )}
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Risk Alerts</CardTitle>
          <CardDescription>
            Notifications for security-related events
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-6">
          <div className="flex items-center justify-between">
            <div>
              <Label>Critical Risk Events</Label>
              <p className="type-caption text-muted-foreground">
                Immediate alert for critical findings
              </p>
            </div>
            <Switch
              aria-label="Critical Risk Events"
              checked={riskCritical}
              onCheckedChange={(checked) =>
                updateAlertSetting("alert_risk_critical", checked)
              }
            />
          </div>
          <div className="flex items-center justify-between">
            <div>
              <Label>High Risk Events</Label>
              <p className="type-caption text-muted-foreground">
                Alert for high-risk content detected
              </p>
            </div>
            <Switch
              aria-label="High Risk Events"
              checked={riskHigh}
              onCheckedChange={(checked) =>
                updateAlertSetting("alert_risk_high", checked)
              }
            />
          </div>
          <div className="flex items-center justify-between">
            <div>
              <Label>Usage Spikes</Label>
              <p className="type-caption text-muted-foreground">
                Unusual increases in tool usage
              </p>
            </div>
            <Switch
              aria-label="Usage Spikes"
              checked={usageSpike}
              onCheckedChange={(checked) =>
                updateAlertSetting("alert_usage_spike", checked)
              }
            />
          </div>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="type-body-lg">Alert History</CardTitle>
          <CardDescription>
            A history of fired alerts across your organization, projects, and members.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="flex flex-wrap gap-2">
            <Select value={alertTypeFilter} onValueChange={setAlertTypeFilter}>
              <SelectTrigger className="w-36">
                <SelectValue placeholder="All types" />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">All types</SelectItem>
                <SelectItem value="critical">Critical</SelectItem>
                <SelectItem value="error">Error</SelectItem>
                <SelectItem value="warning">Warning</SelectItem>
                <SelectItem value="info">Info</SelectItem>
              </SelectContent>
            </Select>
            <Select value={alertStatusFilter} onValueChange={setAlertStatusFilter}>
              <SelectTrigger className="w-36">
                <SelectValue placeholder="All statuses" />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">All statuses</SelectItem>
                <SelectItem value="unread">Unread</SelectItem>
                <SelectItem value="read">Read</SelectItem>
              </SelectContent>
            </Select>
          </div>

          {isLoadingAlerts ? (
            <div className="space-y-2">
              {Array.from({ length: 3 }).map((_, i) => (
                <Skeleton key={i} className="h-10 w-full" />
              ))}
            </div>
          ) : isErrorAlerts ? (
            <div className="flex flex-col items-center justify-center rounded-lg border border-dashed py-12 text-center">
              <svg xmlns="http://www.w3.org/2000/svg" width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" className="mb-3 text-muted-foreground">
                <path d="M21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16z" />
                <path d="m2 2 20 20" />
              </svg>
              <p className="type-label">Alert history isn&apos;t available yet</p>
              <p className="type-caption text-muted-foreground">
                This feature is coming soon.
              </p>
            </div>
          ) : filteredAlerts.length === 0 ? (
            <div className="flex flex-col items-center justify-center rounded-lg border border-dashed py-12 text-center">
              <svg xmlns="http://www.w3.org/2000/svg" width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" className="mb-3 text-muted-foreground">
                <path d="M21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16z" />
                <path d="m2 2 20 20" />
              </svg>
              {allAlerts.length > 0 ? (
                <>
                  <p className="type-label">No alerts match the current filters</p>
                  <p className="type-caption text-muted-foreground">
                    Try adjusting the filters above to see your alerts.
                  </p>
                </>
              ) : (
                <>
                  <p className="type-label">No alerts fired yet</p>
                  <p className="type-caption text-muted-foreground">
                    Alerts will appear here when your configured thresholds are triggered.
                  </p>
                </>
              )}
            </div>
          ) : (
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Severity</TableHead>
                  <TableHead>Title</TableHead>
                  <TableHead>Date</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {filteredAlerts.map((alert) => (
                  <TableRow key={alert.id}>
                    <TableCell>
                      <Badge variant={severityAlertVariant(alert.severity)} className="capitalize text-xs">
                        {alert.severity}
                      </Badge>
                    </TableCell>
                    <TableCell className="text-sm">{alert.title}</TableCell>
                    <TableCell className="whitespace-nowrap text-xs text-muted-foreground">
                      {formatDateTime(alert.created_at)}
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>
    </div>
  );
}

export function SecuritySettings() {
  const { currentOrg, hasRole } = useOrg();
  const { data: me } = useCurrentUser();
  const canViewUnified = hasRole("owner") || Boolean(me?.globalAdmin ?? me?.super_admin);

  const [page, setPage] = useState(1);
  const [actionFilter, setActionFilter] = useState("all");
  const [fromDate, setFromDate] = useState("");
  const [toDate, setToDate] = useState("");
  const [appliedFromDate, setAppliedFromDate] = useState("");
  const [appliedToDate, setAppliedToDate] = useState("");

  const activeFilters: AuditLogFilters = {
    page,
    per_page: 20,
    ...(actionFilter !== "all" ? { log_action: actionFilter } : {}),
    ...(appliedFromDate ? { from_date: appliedFromDate } : {}),
    ...(appliedToDate ? { to_date: appliedToDate } : {}),
  };

  const { data, isLoading } = useOrganizationAuditLogs(currentOrg?.id || "", activeFilters);

  const logs = data?.data ?? [];
  const meta = data?.meta;

  const handleActionChange = (value: string) => {
    setActionFilter(value);
    setPage(1);
  };

  const applyDateFilters = () => {
    setAppliedFromDate(fromDate);
    setAppliedToDate(toDate);
    setPage(1);
  };

  const clearFilters = () => {
    setActionFilter("all");
    setFromDate("");
    setToDate("");
    setAppliedFromDate("");
    setAppliedToDate("");
    setPage(1);
  };

  const hasActiveFilters =
    actionFilter !== "all" || !!appliedFromDate || !!appliedToDate;

  return (
    <div className="space-y-6">
      <div>
        <h2 className="type-h4">Security & Audit Log</h2>
        <p className="text-sm text-muted-foreground">
          Track all security-relevant actions taken within your organization
        </p>
      </div>

      <Tabs defaultValue="org">
        <TabsList>
          <TabsTrigger value="org">Organization</TabsTrigger>
          {canViewUnified && (
            <TabsTrigger value="unified">Unified Timeline</TabsTrigger>
          )}
        </TabsList>

        <TabsContent value="org" className="mt-4 space-y-4">
          <Card>
            <CardHeader>
              <CardTitle className="type-body-lg">Filter By</CardTitle>
            </CardHeader>
            <CardContent>
              <div className="flex flex-wrap items-end gap-3">
                <div className="flex-1 min-w-36 space-y-1.5">
                  <Label className="type-caption text-muted-foreground">Actions</Label>
                  <Select value={actionFilter} onValueChange={handleActionChange}>
                    <SelectTrigger className="w-full">
                      <SelectValue placeholder="All actions" />
                    </SelectTrigger>
                    <SelectContent>
                      {SCOPE_AUDIT_ACTION_OPTIONS.map((opt) => (
                        <SelectItem key={opt.value} value={opt.value}>
                          {opt.label}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="flex-1 min-w-36 space-y-1.5">
                  <Label htmlFor="org-audit-from-date" className="type-caption text-muted-foreground">From</Label>
                  <Input
                    id="org-audit-from-date"
                    type="date"
                    value={fromDate}
                    onChange={(e) => setFromDate(e.target.value)}
                  />
                </div>
                <div className="flex-1 min-w-36 space-y-1.5">
                  <Label htmlFor="org-audit-to-date" className="type-caption text-muted-foreground">To</Label>
                  <Input
                    id="org-audit-to-date"
                    type="date"
                    value={toDate}
                    onChange={(e) => setToDate(e.target.value)}
                  />
                </div>
                <div className="flex gap-2">
                  <Button size="sm" variant="secondary" className="border" onClick={applyDateFilters}>
                    Apply dates
                  </Button>
                  {hasActiveFilters && (
                    <Button size="sm" variant="ghost" onClick={clearFilters}>
                      <X className="mr-1 size-3" />
                      Clear
                    </Button>
                  )}
                </div>
              </div>
            </CardContent>
          </Card>

          <Card className="border-0 shadow-none">
            <CardContent className="p-0">
              {isLoading ? (
                <div className="space-y-2 p-4">
                  {Array.from({ length: 5 }).map((_, i) => (
                    <Skeleton key={i} className="h-10 w-full" />
                  ))}
                </div>
              ) : logs.length === 0 ? (
                <div className="flex flex-col items-center justify-center py-12 text-center">
                  <Shield className="mb-3 size-10 text-muted-foreground" />
                  <p className="text-sm text-muted-foreground">No audit log entries found</p>
                </div>
              ) : (
                <Table>
                  <TableHeader>
                    <TableRow className="border-b border-border/50 bg-muted/80">
                      <TableHead className="text-muted-foreground type-caption font-medium">Date</TableHead>
                      <TableHead className="text-muted-foreground type-caption font-medium">Actor</TableHead>
                      <TableHead className="text-muted-foreground type-caption font-medium">Action</TableHead>
                      <TableHead className="text-muted-foreground type-caption font-medium">Target</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {logs.map((log) => (
                      <TableRow key={log.id}>
                        <TableCell className="whitespace-nowrap text-xs text-muted-foreground">
                          {formatDateTime(log.createdAt)}
                        </TableCell>
                        <TableCell className="text-sm">
                          {log.actor ? (
                            <span>{log.actor.name || log.actor.email}</span>
                          ) : (
                            <span className="type-caption text-muted-foreground">System</span>
                          )}
                        </TableCell>
                        <TableCell>
                          <Badge
                            variant="outline"
                            className={cn("font-mono text-xs", log.action.startsWith("impersonation") ? "border-warning/40 bg-warning/10 text-warning" : "text-muted-foreground")}
                          >
                            {AUDIT_ACTION_LABELS[log.action] ?? log.action}
                          </Badge>
                        </TableCell>
                        <TableCell className="text-sm text-muted-foreground">
                          {log.action.startsWith("impersonation") ? (
                            (typeof log.metadata?.target_name === "string" && log.metadata.target_name)
                              ? log.metadata.target_name
                              : typeof log.metadata?.target_email === "string"
                                ? log.metadata.target_email
                                : (log.resourceType ?? <span className="opacity-50">—</span>)
                          ) : (
                            log.resourceType ?? <span className="opacity-50">—</span>
                          )}
                        </TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              )}
            </CardContent>
          </Card>

          {meta && meta.total_pages > 1 && (
            <div className="flex items-center justify-between">
              <p className="text-sm text-muted-foreground">
                Page {meta.current_page} of {meta.total_pages} ({meta.total_count} entries)
              </p>
              <div className="flex gap-2">
                <Button
                  size="sm"
                  variant="outline"
                  disabled={page <= 1}
                  onClick={() => setPage((p) => p - 1)}
                >
                  <ChevronLeft className="size-4" />
                  Previous
                </Button>
                <Button
                  size="sm"
                  variant="outline"
                  disabled={page >= meta.total_pages}
                  onClick={() => setPage((p) => p + 1)}
                >
                  Next
                  <ChevronRight className="size-4" />
                </Button>
              </div>
            </div>
          )}
        </TabsContent>

        {canViewUnified && (
          <TabsContent value="unified" className="mt-4">
            <UnifiedAuditTimelineTab orgId={currentOrg?.id ?? ""} />
          </TabsContent>
        )}
      </Tabs>
    </div>
  );
}

export function Settings() {
  return (
    <div className="flex flex-col gap-8 pt-8 md:flex-row">
      <aside className="w-full md:w-72 shrink-0">
        <div className="mb-6">
          <h1 className="type-h2">Settings</h1>
          <p className="text-sm text-muted-foreground">
            Manage your organization settings and preferences
          </p>
        </div>
        <SettingsNav />
      </aside>
      <div className="flex-1 pt-2">
        <Routes>
          <Route index element={<GeneralSettings />} />
          <Route path="alerts" element={<AlertSettings />} />
          <Route path="pricing" element={<ModelPricingSettings />} />
          <Route path="security" element={<SecuritySettings />} />
          <Route path="*" element={<Navigate to={AppRoutes.settings.root} replace />} />
        </Routes>
      </div>
    </div>
  );
}
