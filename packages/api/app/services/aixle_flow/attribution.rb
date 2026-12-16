# frozen_string_literal: true

module AixleFlow
  # Resolves the person and project of one Flow chunk, once per chunk.
  #
  # - user.email -> a non-viewer member of the connector's organization
  #   (case-insensitive), else nil (Untracked). Viewers are untracked (PRD US 6 / 7). An
  #   Untracked chunk is logged with the reason (no address / not a member), never the address.
  # - insights.project.id -> an active project of this organization, else ignored.
  # - otherwise vcs.repository.url.full -> a repository linked to an active project.
  class Attribution
    UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    TRACKED_ROLES = %w[owner member].freeze

    def self.call(connector:, resource_attributes:)
      new(connector:, resource_attributes:).call
    end

    def initialize(connector:, resource_attributes:)
      @connector = connector
      @organization = connector.organization
      @attributes = resource_attributes
    end

    def call
      project_id = explicit_project_id
      repository = project_id ? nil : linked_repository

      {
        user_id: user_id,
        project_id: project_id || repository&.project_id,
        repository_id: repository&.id
      }
    end

    private

    def user_id
      email = @attributes["user.email"]
      return log_untracked("missing") unless email.is_a?(String) && email.strip.present?

      id = User.joins(:organization_memberships)
               .where(organization_memberships: { organization_id: @organization.id, role: TRACKED_ROLES })
               .where("LOWER(users.email) = ?", email.strip.downcase)
               .pick(:id)
      id || log_untracked("not_a_tracked_member")
    end

    # Why a chunk is Untracked (FLOW-358 task 09): Flow sent no address, or one that is not
    # an owner or member here. Never the address itself.
    def log_untracked(reason)
      Rails.logger.info(
        "[AixleFlow] event=chunk_untracked connector_id=#{@connector.id} " \
        "flow_session_id=#{@attributes['aixle_flow.session.id'].to_s.first(64).inspect} user_email=#{reason}"
      )
      nil
    end

    def explicit_project_id
      id = @attributes["insights.project.id"]
      return nil unless id.is_a?(String) && id.match?(UUID_FORMAT)

      @organization.projects.active.where(id: id.downcase).pick(:id)
    end

    def linked_repository
      url = @attributes["vcs.repository.url.full"]
      return nil unless url.is_a?(String) && url.strip.present?

      remote = Project.normalize_git_remote(url.strip)
      return nil unless remote&.start_with?("https://")

      repository = Repositories::RemoteResolver.new(organization_id: @organization.id).call(remote)
      repository if repository&.project_id.present? && repository.project&.is_active?
    end
  end
end
