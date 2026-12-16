# frozen_string_literal: true

# OTLP authentication. Two token kinds are accepted:
#
# * personal `otel` token (UserToolAccount, tool_name "otel") — the user is always
#   the token owner; the user-id header / resource attribute are ignored and the
#   org role is re-checked on every request (viewer -> 403).
# * org-level `otel` connector token (transition period) — unchanged behaviour:
#   user from the header / attribute, rejected-token tracking on 401.
#
# A personal token of any other ingest tool is not an OTLP credential and falls
# through to the org path, which answers 401.
module OtelTokenAuthentication
  extend ActiveSupport::Concern
  include ConnectorTokenAuthentication

  OTEL_TOOL_NAME = "otel"

  private

  def authenticate_by_connector_token!
    account = UserToolAccount.find_by_ingest_token(bearer_token)
    return super unless account&.tool_name == OTEL_TOOL_NAME

    authenticate_personal_otel_token!(account)
  end

  def authenticate_personal_otel_token!(account)
    @tool_account = account
    @connector = nil
    @organization = account.organization

    return render_unauthorized unless @organization&.is_active?
    return render_unauthorized unless account.active? || account.waiting_for_connection?

    # A token can outlive a downgrade to Viewer: re-check the role per request,
    # before the body is parsed, so nothing is stored.
    unless account.organization_membership&.can_manage_projects?
      return render json: { error: "Forbidden", code: "viewer_cannot_contribute" }, status: :forbidden
    end

    @ingest_user = account.user
  end

  def render_unauthorized
    render json: { error: "Unauthorized" }, status: :unauthorized
  end
end
