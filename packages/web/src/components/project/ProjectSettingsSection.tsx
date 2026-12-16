import { useState, useEffect } from "react";
import { Loader2, Save, AlertCircle, CheckCircle2 } from "lucide-react";
import {
  useProjectSettings,
  useUpdateProjectSetting,
  useDeleteProjectSetting,
} from "@/hooks/useApi";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Skeleton } from "@/components/ui/skeleton";
import { Alert, AlertDescription } from "@/components/ui/alert";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";

const DOMAIN_RE = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z]{2,})+$/;

type FeedbackState = { type: "error" | "success"; message: string } | null;

const OPENAI_PROJECT_KEY = "openai_project_id";

export function ProjectSettingsSection({ projectId }: { projectId: string }) {
  const { data: settings, isLoading } = useProjectSettings(projectId);
  const updateSetting = useUpdateProjectSetting();
  const deleteSetting = useDeleteProjectSetting();

  const [emailDomain, setEmailDomain] = useState("");
  const [feedback, setFeedback] = useState<FeedbackState>(null);

  const savedEmailDomain =
    settings?.data.find((s) => s.key === "allowed_email_domain")?.value ?? "";

  useEffect(() => {
    setEmailDomain(savedEmailDomain);
  }, [savedEmailDomain]);

  const [openaiProjectId, setOpenaiProjectId] = useState("");
  const [openaiFeedback, setOpenaiFeedback] = useState<FeedbackState>(null);

  const savedOpenaiProjectId =
    settings?.data.find((s) => s.key === OPENAI_PROJECT_KEY)?.value ?? "";

  useEffect(() => {
    setOpenaiProjectId(savedOpenaiProjectId);
  }, [savedOpenaiProjectId]);

  const handleSaveOpenaiProjectId = async () => {
    const trimmed = openaiProjectId.trim();

    setOpenaiFeedback(null);

    try {
      if (!trimmed && savedOpenaiProjectId) {
        await deleteSetting.mutateAsync({ projectId, key: OPENAI_PROJECT_KEY });
      } else if (trimmed) {
        await updateSetting.mutateAsync({
          projectId,
          key: OPENAI_PROJECT_KEY,
          value: trimmed,
        });
      }
      setOpenaiFeedback({ type: "success", message: "Settings saved" });
    } catch (error) {
      console.error("Failed to save OpenAI project id:", error);
      setOpenaiFeedback({ type: "error", message: "Failed to save. Please try again." });
    }
  };

  const handleSaveEmailDomain = async () => {
    const trimmed = emailDomain.trim().toLowerCase();

    if (trimmed && !DOMAIN_RE.test(trimmed)) {
      setFeedback({ type: "error", message: "Enter a valid domain like example.com" });
      return;
    }

    setFeedback(null);

    try {
      if (!trimmed && savedEmailDomain) {
        await deleteSetting.mutateAsync({ projectId, key: "allowed_email_domain" });
      } else if (trimmed) {
        await updateSetting.mutateAsync({
          projectId,
          key: "allowed_email_domain",
          value: trimmed,
        });
      }
      setFeedback({ type: "success", message: "Settings saved" });
    } catch (error) {
      console.error("Failed to save email domain:", error);
      setFeedback({ type: "error", message: "Failed to save. Please try again." });
    }
  };

  if (isLoading) {
    return (
      <Card>
        <CardHeader>
          <Skeleton className="h-5 w-48" />
          <Skeleton className="h-4 w-72" />
        </CardHeader>
        <CardContent>
          <Skeleton className="h-9 w-full" />
        </CardContent>
      </Card>
    );
  }

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader>
          <CardTitle className="text-base">Email Domain Auto-Join</CardTitle>
          <CardDescription>
            Users who register with this email domain will automatically join this project
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="projectEmailDomain">Allowed Email Domain</Label>
            <div className="flex gap-2">
              <div className="relative flex-1">
                <span className="absolute left-3 top-1/2 -translate-y-1/2 text-sm text-muted-foreground">@</span>
                <Input
                  id="projectEmailDomain"
                  className="pl-7"
                  value={emailDomain}
                  onChange={(e) => { setEmailDomain(e.target.value); setFeedback(null); }}
                  placeholder="example.com"
                />
              </div>
              <Button
                onClick={handleSaveEmailDomain}
                disabled={updateSetting.isPending || deleteSetting.isPending || emailDomain.trim().toLowerCase() === savedEmailDomain}
              >
                {(updateSetting.isPending || deleteSetting.isPending) && <Loader2 className="mr-2 size-4 animate-spin" />}
                <Save className="mr-2 size-4" />
                Save
              </Button>
            </div>
            <p className="text-xs text-muted-foreground">
              Leave empty to disable auto-join. Only one domain is supported per project.
            </p>
          </div>

          {feedback && (
            <Alert variant={feedback.type === "error" ? "destructive" : "default"}>
              {feedback.type === "error" ? (
                <AlertCircle className="size-4" />
              ) : (
                <CheckCircle2 className="size-4" />
              )}
              <AlertDescription>{feedback.message}</AlertDescription>
            </Alert>
          )}
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="text-base">OpenAI Project Mapping</CardTitle>
          <CardDescription>
            Attribute OpenAI usage and cost to this project. Paste the OpenAI project id (e.g. proj_abc123) that maps to this project.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="openaiProjectId">OpenAI Project ID</Label>
            <div className="flex gap-2">
              <Input
                id="openaiProjectId"
                className="flex-1"
                value={openaiProjectId}
                onChange={(e) => { setOpenaiProjectId(e.target.value); setOpenaiFeedback(null); }}
                placeholder="proj_abc123"
              />
              <Button
                onClick={handleSaveOpenaiProjectId}
                disabled={updateSetting.isPending || deleteSetting.isPending || openaiProjectId.trim() === savedOpenaiProjectId}
              >
                {(updateSetting.isPending || deleteSetting.isPending) && <Loader2 className="mr-2 size-4 animate-spin" />}
                <Save className="mr-2 size-4" />
                Save mapping
              </Button>
            </div>
            <p className="text-xs text-muted-foreground">
              Leave empty to remove the mapping. Found in the OpenAI dashboard under project settings.
            </p>
          </div>

          {openaiFeedback && (
            <Alert variant={openaiFeedback.type === "error" ? "destructive" : "default"}>
              {openaiFeedback.type === "error" ? (
                <AlertCircle className="size-4" />
              ) : (
                <CheckCircle2 className="size-4" />
              )}
              <AlertDescription>{openaiFeedback.message}</AlertDescription>
            </Alert>
          )}
        </CardContent>
      </Card>
    </div>
  );
}
