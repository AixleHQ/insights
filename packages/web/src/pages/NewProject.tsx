import { useNavigate } from "react-router-dom";
import { toast } from "sonner";
import { useOrg } from "@/contexts/OrgContext";
import { useCreateProject, useLinkRepoToProject } from "@/hooks/useApi";
import { ProjectForm, type ProjectFormData } from "@/components/projects";
import { AppRoutes } from "@/lib/routes";
import { parseGitRemoteUrl } from "@/lib/utils";
import { getApiErrorMessage } from "@/lib/api";

export function NewProject() {
  const navigate = useNavigate();
  const { currentOrg } = useOrg();
  const createProject = useCreateProject();
  const linkRepo = useLinkRepoToProject();

  const handleSubmit = async (data: ProjectFormData) => {
    if (!currentOrg) return;

    const project = await createProject.mutateAsync({
      orgId: currentOrg.id,
      data: {
        name: data.name,
        description: data.description || null,
        repository_url: data.repository_url || null,
        git_remote_url: data.git_remote_url || null,
        is_active: data.is_active ?? true,
      },
    });

    // Link any additional repositories. The primary repo is provisioned from
    // git_remote_url by the create endpoint; these become linked repositories.
    // Failures here must not block navigation — the project already exists and
    // repos can be added from the project page.
    const additional = data.additional_git_remote_urls ?? [];
    const failed: string[] = [];
    for (const remote of additional) {
      const parsed = parseGitRemoteUrl(remote);
      if (!parsed) continue;
      try {
        await linkRepo.mutateAsync({
          projectId: project.id,
          data: { git_remote_url: remote, name: parsed.name, full_name: parsed.fullName },
        });
      } catch (error) {
        failed.push(getApiErrorMessage(error, `Could not link ${parsed.fullName}`));
      }
    }

    if (failed.length > 0) {
      toast.error(`Project created, but some repositories were not linked: ${failed.join("; ")}`);
    }

    navigate(AppRoutes.projects.detail(project.id));
  };

  return <ProjectForm onSubmit={handleSubmit} />;
}
