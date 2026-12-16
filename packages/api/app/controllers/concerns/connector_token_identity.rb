# frozen_string_literal: true

module ConnectorTokenIdentity
  extend ActiveSupport::Concern

  USER_ID_HEADER = "X-Aixle-Insights-User-Id"
  UUID_FORMAT = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  private

  def bearer_token
    header = request.headers["Authorization"]
    return nil unless header&.start_with?("Bearer ")

    header.delete_prefix("Bearer ").strip.presence
  end

  def resolve_ingest_user
    raw = raw_ingest_user_id
    return nil if raw.blank?

    unless raw.to_s.match?(UUID_FORMAT)
      log_unresolved_user("malformed")
      return nil
    end

    membership = @organization.organization_memberships.find_by(user_id: raw)
    if membership.nil?
      log_unresolved_user("not_a_member")
      return nil
    end

    # FR-23: an org viewer's OTLP usage is stored unattributed. Single-source: no fallthrough
    # to the other claim, so a caller cannot choose which claim wins.
    if membership.role == "viewer"
      log_unresolved_user("viewer")
      return nil
    end

    membership.user
  end

  def raw_ingest_user_id
    request.headers[USER_ID_HEADER].presence || resource_attribute_user_id
  end

  def resource_attribute_user_id
    nil
  end

  def log_unresolved_user(reason)
    Rails.logger.info(
      "[ConnectorIngest] event=user_unresolved reason=#{reason} " \
      "organization_id=#{@organization.id} connector_id=#{@connector&.id}"
    )
  end

  def accessible_projects
    @accessible_projects ||= begin
      scope = Project.active.where(organization_id: @organization.id)
      @ingest_user ? scope.or(Project.active.where(owner_id: @ingest_user.id)) : scope
    end
  end
end
