# frozen_string_literal: true

module Api
  module V1
    class ProjectLookupController < ActionController::API
      include IngestTokenAuthentication
      include ConnectorTokenIdentity

      # GET /api/v1/projects/lookup?git_remote=<encoded_url>
      def show
        git_remote = params[:git_remote]
        if git_remote.blank?
          render json: { error: "Bad Request", message: "git_remote parameter is required" },
                 status: :bad_request
          return
        end

        repository = resolve_repository(git_remote)
        project = repository&.project || resolve_project_fallback(git_remote)

        # repository_id is only meaningful when the resolved repository is the one
        # linked to the resolved project.
        repository_id = repository&.id if repository&.project_id == project&.id

        if project
          render json: {
            data: { project_id: project.id, repository_id: repository_id, name: project.name }
          }, status: :ok
        else
          render json: { error: "Not Found" }, status: :not_found
        end
      end

      private

      private

      def authenticate_by_token!
        @connector = OrganizationConnector.find_by_ingest_token(bearer_token)

        if @connector
          @organization = @connector.organization
          return render json: { error: "Unauthorized" }, status: :unauthorized unless @organization.is_active?

          @ingest_user = resolve_ingest_user
          return
        end

        super
        return if performed?

        @organization = @tool_account.organization
        @ingest_user = @tool_account.user
      end

      def authorize_contribution!
        return if @connector

        super
      end

      # Primary attribution source: a repository row keyed on the normalized remote.
      def resolve_repository(git_remote)
        repository = Repositories::RemoteResolver.new(
          organization_id: @organization&.id,
          user_id: @ingest_user&.id
        ).call(git_remote)

        # Only surface repositories whose project is active (or unlinked) — inactive
        # projects must not resolve, matching the legacy behavior.
        return nil if repository&.project && !repository.project.is_active?

        repository
      end

      # Transitional fallback: resolve via the legacy projects.git_remote_url when no
      # repository row matches (backfill incomplete / edge case). Returns a project
      # with repository_id nil.
      # TODO(AIX-460): remove once projects.git_remote_url is dropped.
      def resolve_project_fallback(git_remote)
        normalized = Project.normalize_git_remote(git_remote)
        resolve_project(normalized)
      end

      # Org projects take priority over the user's personal projects, and an
      # exact remote match takes priority over a host-agnostic path match
      # (which rescues SSH host aliases / host variants the client couldn't
      # canonicalize). Uniqueness is enforced per (org, remote) / (owner, remote),
      # so each branch yields at most one project.
      def resolve_project(normalized)
        org_id = @organization.id
        user_id = @ingest_user&.id

        by_remote(organization_id: org_id, git_remote_url: normalized) ||
          (user_id && by_remote(owner_id: user_id, git_remote_url: normalized)) ||
          project_by_path(Project.active.where(organization_id: org_id), normalized) ||
          (user_id && project_by_path(Project.active.where(owner_id: user_id), normalized))
      end

      def by_remote(**conditions)
        Project.active.find_by(**conditions)
      end

      # Fallback: match by path identity (owner/repo) ignoring host. Fetches all
      # projects whose remote URL ends with the path, then filters in Ruby to confirm
      # an exact path match. Safe because the scope is already bounded to a single org
      # or user, and project count per org is small.
      def project_by_path(scope, normalized)
        path = Project.git_remote_path(normalized)
        return nil if path.blank?

        scope.where("git_remote_url LIKE ?", "%/#{Project.sanitize_sql_like(path)}")
             .find { |p| Project.git_remote_path(p.git_remote_url) == path }
      end
    end
  end
end
