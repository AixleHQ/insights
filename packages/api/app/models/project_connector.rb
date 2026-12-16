class ProjectConnector < ApplicationRecord
  AI_PROVIDER_TYPES = %w[openrouter anthropic openai gemini].freeze
  SLACK_TYPES = %w[slack].freeze
  MULTI_INSTANCE_CONNECTOR_TYPES = SLACK_TYPES.freeze
  CONNECTOR_TYPES = (AI_PROVIDER_TYPES + SLACK_TYPES).freeze
  STATUSES = %w[connected testing error disconnected].freeze

  belongs_to :project
  delegate :organization, :organization_id, to: :project

  validates :connector_type, presence: true, inclusion: { in: CONNECTOR_TYPES }
  validates :connector_type, uniqueness: { scope: :project_id, message: "already exists for this project" },
            unless: :multi_instance?
  validates :is_active, inclusion: { in: [ true, false ] }
  validates :status, inclusion: { in: STATUSES }
  validates :connector_scope, inclusion: { in: %w[project] }

  before_validation :assign_scope, on: :create

  encrypts :access_token
  encrypts :refresh_token
  encrypts :webhook_secret

  scope :active, -> { where.not(status: "disconnected") }
  scope :by_type, ->(type) { where(connector_type: type) }

  def token_expired?
    return false if token_expires_at.nil?
    token_expires_at < Time.current
  end

  def multi_instance?
    connector_type.in?(MULTI_INSTANCE_CONNECTOR_TYPES)
  end

  def ai_provider?
    connector_type.in?(AI_PROVIDER_TYPES)
  end

  def slack_webhook?
    connector_type.in?(SLACK_TYPES)
  end

  # Usage is polled by AiUsageSyncJob, which needs an organization to own the events.
  def usage_syncable?
    ai_provider? && organization_id.present?
  end

  # Only org connectors receive the OpenRouter broadcast webhook; project ones are always polled.
  def webhook_active?
    false
  end

  def mark_testing!
    update!(status: "testing", last_error: nil)
  end

  # Leaves last_sync_at alone: it is the usage-sync watermark that picks the initial vs
  # recurring backfill window in AiUsageSyncJob, so only a real sync may advance it.
  def mark_connected!
    update!(status: "connected", last_error: nil, is_active: true)
  end

  # sync_started_at is accepted so AiUsageSyncJob can treat project and org connectors alike;
  # project connectors have no health-snapshot history, so it is ignored here.
  def mark_synced!(sync_started_at: nil)
    update!(status: "connected", last_sync_at: Time.current, last_error: nil, is_active: true)
  end

  def mark_error!(error_message, sync_started_at: nil)
    update!(status: "error", last_error: error_message)
  end

  def mark_disconnected!
    update!(status: "disconnected", is_active: false)
  end

  private

  def assign_scope
    self.connector_scope = "project"
  end
end
