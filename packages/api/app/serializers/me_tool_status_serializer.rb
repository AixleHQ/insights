# frozen_string_literal: true

# Per-tool setup status for the authenticated user in the current org (Profile → Tools).
# Input rows are hashes: { tool_name:, account_state:, last_event_at: }.
# Never includes token material.
class MeToolStatusSerializer < BaseSerializer
  TOOLS = {
    "claude_code" => "Claude Code",
    "cursor" => "Cursor",
    "codex" => "Codex",
    "gemini_cli" => "Gemini CLI",
    "kiro" => "Kiro"
  }.freeze

  attribute(:tool_name) { |row| row[:tool_name] }
  attribute(:display_name) { |row| TOOLS.fetch(row[:tool_name]) }
  attribute(:account_state) { |row| row[:account_state] }
  attribute(:last_event_at) { |row| row[:last_event_at]&.iso8601 }
end
