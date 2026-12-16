# frozen_string_literal: true

module Api
  module V1
    class RepositoriesController < BaseController
      before_action :set_project
      before_action :set_repository, only: %i[show update destroy sync]

      # GET /api/v1/projects/:project_id/repositories
      def index
        authorize! @project, to: :show?
        repository_ids = (@project.repositories.pluck(:id) + @project.linked_repositories.pluck(:id)).uniq
        repositories = Repository.where(id: repository_ids)
                                 .includes(:organization_connector)
                                 .order(:name)

        # Allow filtering
        repositories = repositories.private_repos if params[:private] == "true"
        repositories = repositories.public_repos if params[:private] == "false"

        render_collection(repositories, RepositorySerializer,
                          serializer_params: { current_project_id: @project.id })
      end

      # GET /api/v1/projects/:project_id/repositories/:id
      def show
        authorize! @repository
        render_resource(@repository, RepositorySerializer, serializer_params: repo_serializer_params)
      end

      # POST /api/v1/projects/:project_id/repositories
      def create
        if local_repository_params[:git_remote_url].present?
          create_local_repository
        else
          create_connector_repository
        end
      end

      # PATCH /api/v1/projects/:project_id/repositories/:id
      def update
        authorize! @repository

        if @repository.update(repository_update_params)
          render_resource(@repository, RepositorySerializer, serializer_params: repo_serializer_params)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@repository.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/projects/:project_id/repositories/:id
      def destroy
        # Authorize against the project we're unlinking from — for a secondary
        # link the caller need not manage the repo's primary project.
        authorize! @project, to: :update?

        link = ProjectRepository.find_by(project_id: @project.id, repository_id: @repository.id)

        # Secondary (visibility-only) link — remove just the link, keep the repo,
        # its events, and its primary attribution.
        if link && !link.is_primary?
          link.destroy!
          log_unlink("repository.link_removed")
          return render_no_content
        end

        # Primary link with other projects still linked — refuse to orphan them.
        if secondary_links_exist?
          return render json: {
            error: "Conflict",
            errors: { base: [ "Unlink this repository from its other projects before removing it here" ] }
          }, status: :conflict
        end

        tracked = {
          git_remote_url: @repository.git_remote_url,
          external_id: @repository.external_id,
          source: @repository.provider
        }
        @repository.destroy!
        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "repository.unlinked",
          resource: @repository,
          tracked_changes: tracked,
          request: request
        )
        render_no_content
      end

      # POST /api/v1/projects/:project_id/repositories/:id/sync
      def sync
        authorize! @repository, to: :sync?

        connector = @repository.organization_connector
        if connector
          connector.mark_testing!
          ConnectorSyncService.enqueue(connector)
        end

        render_resource(@repository, RepositorySerializer, serializer_params: repo_serializer_params)
      end

      private

      def create_connector_repository
        connector = @project.organization.organization_connectors.find(repository_params[:organization_connector_id])
        @repository = connector.repositories.find_or_initialize_by(external_id: repository_params[:external_id])
        @repository.assign_attributes(repository_params.except(:organization_connector_id))
        @repository.organization_id ||= @project.organization_id
        @repository.owner_id ||= @project.owner_id

        # Repository already owned by a different project — add a visibility-only
        # link to this project instead of moving its primary attribution.
        if @repository.persisted? && @repository.project_id.present? && @repository.project_id != @project.id
          return link_existing_repository
        end

        @repository.project ||= @project

        authorize! @repository

        if @repository.save
          enqueue_sync(@repository)
          render_created(@repository, RepositorySerializer, serializer_params: repo_serializer_params)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@repository.errors)
          }, status: :unprocessable_content
        end
      end

      # Attach a local git remote (no VCS connector) to the project. org/owner are
      # inherited from the project; the normalized remote must be unique per scope.
      def create_local_repository
        normalized = Project.normalize_git_remote(local_repository_params[:git_remote_url])
        existing = Repositories::RemoteResolver.new(
          organization_id: @project.organization_id,
          user_id: @project.owner_id
        ).call(normalized)

        # Remote already tracked as a repository — link it to this project for
        # visibility instead of rejecting it as a duplicate.
        if existing && existing.project_id.present? && existing.project_id != @project.id
          @repository = existing
          return link_existing_repository(source: "local")
        end

        @repository = @project.repositories.new(local_repository_params)
        @repository.organization_id = @project.organization_id
        @repository.owner_id = @project.owner_id

        authorize! @repository

        if @repository.save
          ProjectAuditLog.log(
            project: @project,
            actor: current_user,
            action: "repository.linked",
            resource: @repository,
            tracked_changes: { git_remote_url: @repository.git_remote_url, source: "local" },
            request: request
          )
          render_created(@repository, RepositorySerializer, serializer_params: repo_serializer_params)
        elsif @repository.errors.added?(:git_remote_url, :taken)
          render json: {
            error: "Conflict",
            errors: { git_remote_url: [ "is already linked to another project in this scope" ] }
          }, status: :conflict
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@repository.errors)
          }, status: :unprocessable_content
        end
      rescue ActiveRecord::RecordNotUnique
        render json: {
          error: "Conflict",
          errors: { git_remote_url: [ "is already linked to another project in this scope" ] }
        }, status: :conflict
      end

      # Create (or reuse) a visibility-only link between an already-owned
      # repository and this project. Never moves the repo's primary attribution.
      def link_existing_repository(source: nil)
        authorize! @project, to: :update?

        # Cross-org guard: the repo must belong to this project's scope.
        if @repository.organization_id.present? && @repository.organization_id != @project.organization_id
          return render json: { error: "Not Found" }, status: :not_found
        end

        ProjectRepository.find_or_create_by!(project_id: @project.id, repository_id: @repository.id) do |link|
          link.is_primary = false
        end
        log_link(source: source || @repository.provider)
        render_created(@repository, RepositorySerializer, serializer_params: repo_serializer_params)
      end
      def set_project
        @project = authorized_scope(Project.all).find(params[:project_id])
        reject_inactive_organization!(@project.organization) if @project.organization_id.present?
      end

      def set_repository
        @repository = Repository
                       .where(id: params[:id])
                       .where(id: @project.repositories.select(:id))
                       .or(Repository.where(id: params[:id]).where(id: @project.linked_repositories.select(:id)))
                       .first!
      end

      def repository_params
        params.permit(:organization_connector_id, :external_id, :name, :full_name,
                      :url, :html_url, :clone_url, :default_branch, :is_private, :description)
      end

      def local_repository_params
        params.permit(:git_remote_url, :name, :full_name, :url, :default_branch, :is_private, :description)
      end

      def repository_update_params
        params.permit(:default_branch, :url)
      end

      def enqueue_sync(repository)
        connector = repository.organization_connector
        return unless connector

        # Runs provider sync (e.g. GithubSyncJob) — metadata refresh plus recent commit backfill.
        ConnectorSyncService.enqueue(connector)
      end

      def repo_serializer_params
        { current_project_id: @project.id }
      end

      def secondary_links_exist?
        ProjectRepository.where(repository_id: @repository.id)
                         .where.not(project_id: @project.id)
                         .exists?
      end

      def log_link(source:)
        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "repository.linked",
          resource: @repository,
          tracked_changes: { git_remote_url: @repository.git_remote_url, source: source },
          request: request
        )
      end

      def log_unlink(action)
        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: action,
          resource: @repository,
          tracked_changes: {
            git_remote_url: @repository.git_remote_url,
            external_id: @repository.external_id,
            source: @repository.provider
          },
          request: request
        )
      end
    end
  end
end
