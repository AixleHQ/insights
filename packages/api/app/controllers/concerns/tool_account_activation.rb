# frozen_string_literal: true

# Auto-activates an ingest tool account on its first accepted event
# (waiting_for_connection -> active). Shared by /ingest and /otel/logs.
module ToolAccountActivation
  extend ActiveSupport::Concern

  private

  def activate_tool_account_if_needed!
    return if @tool_account.nil?
    return unless @tool_account.may_activate_connection?

    @tool_account.activate_connection!
  rescue AASM::InvalidTransition
    # A concurrent request already activated the account — reload to get the
    # current state and continue normally; the transition is idempotent.
    @tool_account.reload
  end
end
