import { useState } from "react";
import { useNavigate } from "react-router-dom";
import { ArrowLeft, Loader2, Plus, Trash2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { cn, parseGitRemoteUrl } from "@/lib/utils";
import { ApiError } from "@/lib/api";
import { AppRoutes } from "@/lib/routes";

export interface ProjectFormData {
  name: string;
  description?: string;
  repository_url?: string;
  git_remote_url?: string;
  /**
   * Extra git remotes to link to the project after creation (create flow only).
   * The first repository is the primary (`git_remote_url`); these become
   * additional linked repositories via POST /projects/:id/repositories.
   */
  additional_git_remote_urls?: string[];
  is_active: boolean;
}

interface ProjectFormProps {
  initialData?: ProjectFormData;
  isEditing?: boolean;
  onSubmit: (data: ProjectFormData) => Promise<void>;
  className?: string;
}

export function ProjectForm({
  initialData,
  isEditing = false,
  onSubmit,
  className,
}: ProjectFormProps) {
  const navigate = useNavigate();
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [formData, setFormData] = useState<ProjectFormData>(
    initialData || {
      name: "",
      description: "",
      repository_url: "",
      git_remote_url: "",
      additional_git_remote_urls: [],
      is_active: true,
    }
  );
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [generalError, setGeneralError] = useState<string | null>(null);

  const validateForm = (): boolean => {
    const newErrors: Record<string, string> = {};

    if (!formData.name.trim()) {
      newErrors.name = "Project name is required";
    } else if (formData.name.length < 2) {
      newErrors.name = "Project name must be at least 2 characters";
    }

    if (formData.repository_url && !isValidUrl(formData.repository_url)) {
      newErrors.repository_url = "Please enter a valid URL";
    }

    if (formData.git_remote_url && formData.git_remote_url.trim() && !parseGitRemoteUrl(formData.git_remote_url)) {
      newErrors.git_remote_url =
        "Doesn't look like a git remote. Expected something like git@github.com:org/repo.git";
    }

    (formData.additional_git_remote_urls ?? []).forEach((remote, index) => {
      if (remote.trim() && !parseGitRemoteUrl(remote)) {
        newErrors[`additional_git_remote_urls.${index}`] =
          "Doesn't look like a git remote. Expected something like git@github.com:org/repo.git";
      }
    });

    setErrors(newErrors);
    return Object.keys(newErrors).length === 0;
  };

  const isValidUrl = (url: string): boolean => {
    try {
      new URL(url);
      return true;
    } catch {
      return false;
    }
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();

    if (!validateForm()) return;

    setIsSubmitting(true);
    setGeneralError(null);
    try {
      const cleaned: ProjectFormData = {
        ...formData,
        additional_git_remote_urls: (formData.additional_git_remote_urls ?? [])
          .map((r) => r.trim())
          .filter(Boolean),
      };
      await onSubmit(cleaned);
    } catch (error) {
      if (error instanceof ApiError && error.status === 422) {
        const data = error.data as { errors?: Record<string, string[]> } | null;
        if (data?.errors) {
          const knownFields = ["name", "description", "repository_url", "git_remote_url", "is_active"];
          const fieldErrors: Record<string, string> = {};
          const unmapped: string[] = [];

          for (const [field, messages] of Object.entries(data.errors)) {
            if (knownFields.includes(field)) {
              fieldErrors[field] = messages[0];
            } else {
              unmapped.push(...messages);
            }
          }

          setErrors(fieldErrors);
          if (unmapped.length > 0) {
            setGeneralError(unmapped.join(". "));
          }
        } else {
          setGeneralError("The server rejected the request. Please check your inputs.");
        }
      } else {
        setGeneralError("Something went wrong. Please try again.");
      }
    } finally {
      setIsSubmitting(false);
    }
  };

  const updateField = <K extends keyof ProjectFormData>(
    field: K,
    value: ProjectFormData[K]
  ) => {
    setFormData((prev) => ({ ...prev, [field]: value }));
    if (errors[field]) {
      setErrors((prev) => ({ ...prev, [field]: "" }));
    }
  };

  const gitRemoteParsed = formData.git_remote_url?.trim()
    ? parseGitRemoteUrl(formData.git_remote_url)
    : null;

  const additionalRemotes = formData.additional_git_remote_urls ?? [];

  const addRemoteRow = () => {
    setFormData((prev) => ({
      ...prev,
      additional_git_remote_urls: [...(prev.additional_git_remote_urls ?? []), ""],
    }));
  };

  const updateRemoteRow = (index: number, value: string) => {
    setFormData((prev) => {
      const next = [...(prev.additional_git_remote_urls ?? [])];
      next[index] = value;
      return { ...prev, additional_git_remote_urls: next };
    });
    const key = `additional_git_remote_urls.${index}`;
    if (errors[key]) {
      setErrors((prev) => ({ ...prev, [key]: "" }));
    }
  };

  const removeRemoteRow = (index: number) => {
    setFormData((prev) => ({
      ...prev,
      additional_git_remote_urls: (prev.additional_git_remote_urls ?? []).filter((_, i) => i !== index),
    }));
    setErrors((prev) => {
      const next = { ...prev };
      delete next[`additional_git_remote_urls.${index}`];
      return next;
    });
  };

  return (
    <div className={cn("space-y-6", className)}>
      <div className="flex items-center gap-4">
        <Button variant="ghost" size="icon" onClick={() => navigate(AppRoutes.projects.root)} aria-label="Back to projects">
          <ArrowLeft className="size-4" />
        </Button>
        <div>
          <h1 className="type-h3">
            {isEditing ? "Edit Project" : "New Project"}
          </h1>
          <p className="text-sm text-muted-foreground">
            {isEditing
              ? "Update your project settings"
              : "Create a new project to track AI tool usage"}
          </p>
        </div>
      </div>

      <form onSubmit={handleSubmit}>
        <Card>
          <CardHeader>
            <CardTitle className="type-body-lg">Project Details</CardTitle>
            <CardDescription>
              Basic information about your project
            </CardDescription>
          </CardHeader>
          <CardContent className="space-y-4">
            <div className="space-y-2">
              <Label htmlFor="name">
                Project Name <span className="text-destructive">*</span>
              </Label>
              <Input
                id="name"
                placeholder="my-project"
                value={formData.name}
                onChange={(e) => updateField("name", e.target.value)}
                className={cn(errors.name && "border-destructive")}
                aria-invalid={!!errors.name}
              />
              {errors.name && (
                <p className="text-xs text-destructive">{errors.name}</p>
              )}
            </div>

            <div className="space-y-2">
              <Label htmlFor="description">Description</Label>
              <Input
                id="description"
                placeholder="A brief description of the project"
                value={formData.description || ""}
                onChange={(e) => updateField("description", e.target.value)}
              />
            </div>

            <div className="space-y-2">
              <Label htmlFor="repository_url">Repository URL</Label>
              <Input
                id="repository_url"
                placeholder="https://github.com/org/repo"
                value={formData.repository_url || ""}
                onChange={(e) => updateField("repository_url", e.target.value)}
                className={cn(errors.repository_url && "border-destructive")}
                aria-invalid={!!errors.repository_url}
              />
              {errors.repository_url && (
                <p className="text-xs text-destructive">{errors.repository_url}</p>
              )}
            </div>

            <div className="space-y-2">
              <Label htmlFor="git_remote_url">Git remote URL (for auto CLI attribution)</Label>
              <Input
                id="git_remote_url"
                placeholder="git@github.com:org/repo.git"
                value={formData.git_remote_url || ""}
                onChange={(e) => updateField("git_remote_url", e.target.value)}
                className={cn(errors.git_remote_url && "border-destructive")}
                aria-invalid={!!errors.git_remote_url}
              />
              {errors.git_remote_url && (
                <p className="text-xs text-destructive">{errors.git_remote_url}</p>
              )}
              {!errors.git_remote_url && gitRemoteParsed && (
                <p className="type-caption text-muted-foreground" data-testid="git-remote-preview">
                  Tracks repository{" "}
                  <code className="font-mono text-foreground">{gitRemoteParsed.fullName}</code>. A repository is created
                  for this project and per-repository usage is shown once the CLI syncs.
                </p>
              )}
              {!gitRemoteParsed && (
                <p className="type-caption text-muted-foreground">
                  Paste the output of <code className="font-mono">git remote get-url origin</code> from the repository where
                  developers run the CLI. When the CLI runs inside that repo, events are auto-attributed to this project.
                </p>
              )}
            </div>

            {!isEditing && (
              <div className="space-y-2">
                <div className="flex items-center justify-between">
                  <Label>Additional repositories</Label>
                  <Button type="button" variant="ghost" size="sm" onClick={addRemoteRow}>
                    <Plus className="mr-1 size-3.5" />
                    Add repository
                  </Button>
                </div>
                {additionalRemotes.length === 0 ? (
                  <p className="type-caption text-muted-foreground">
                    Optionally track more repositories in this project. Each one shows up in the per-repository breakdown.
                  </p>
                ) : (
                  <div className="space-y-3">
                    {additionalRemotes.map((remote, index) => {
                      const errorKey = `additional_git_remote_urls.${index}`;
                      const rowError = errors[errorKey];
                      const parsed = remote.trim() ? parseGitRemoteUrl(remote) : null;
                      return (
                        <div key={index} className="space-y-1">
                          <div className="flex items-center gap-2">
                            <Input
                              aria-label={`Additional git remote URL ${index + 1}`}
                              placeholder="git@github.com:org/another-repo.git"
                              value={remote}
                              onChange={(e) => updateRemoteRow(index, e.target.value)}
                              className={cn(rowError && "border-destructive")}
                              aria-invalid={!!rowError}
                            />
                            <Button
                              type="button"
                              variant="ghost"
                              size="icon"
                              onClick={() => removeRemoteRow(index)}
                              aria-label={`Remove additional repository ${index + 1}`}
                            >
                              <Trash2 className="size-4" />
                            </Button>
                          </div>
                          {rowError && <p className="text-xs text-destructive">{rowError}</p>}
                          {!rowError && parsed && (
                            <p className="type-caption text-muted-foreground">
                              Links <code className="font-mono text-foreground">{parsed.fullName}</code> to this project.
                            </p>
                          )}
                        </div>
                      );
                    })}
                  </div>
                )}
              </div>
            )}

            <div className="flex items-center justify-between rounded-lg border p-3">
              <div className="space-y-0.5">
                <Label htmlFor="is_active" className="cursor-pointer">
                  Active
                </Label>
                <p className="type-caption text-muted-foreground">
                  Enable event tracking for this project
                </p>
              </div>
              <Switch
                id="is_active"
                checked={formData.is_active}
                onCheckedChange={(checked) => updateField("is_active", checked)}
              />
            </div>
          </CardContent>
        </Card>

        {generalError && (
          <p className="mt-4 text-sm text-destructive" role="alert">{generalError}</p>
        )}

        <div className="mt-6 flex items-center justify-end gap-2">
          <Button
            type="button"
            variant="outline"
            onClick={() => navigate(AppRoutes.projects.root)}
            disabled={isSubmitting}
          >
            Cancel
          </Button>
          <Button type="submit" disabled={isSubmitting}>
            {isSubmitting && <Loader2 className="mr-2 size-4 animate-spin" />}
            {isEditing ? "Save Changes" : "Create Project"}
          </Button>
        </div>
      </form>
    </div>
  );
}
