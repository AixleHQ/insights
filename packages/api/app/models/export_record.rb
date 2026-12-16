# frozen_string_literal: true

class ExportRecord < ApplicationRecord
  REPORT_TYPES = %w[cost_by_user cost_by_project cost_by_tool token_by_user token_by_tool].freeze
  FORMATS      = %w[csv json].freeze
  # Preset lookback windows for on-demand exports; each maps to a number of days ("all" = no
  # lower bound). Not persisted — the controller resolves the preset to a `from` timestamp and
  # hands it to GenerateExportJob at enqueue time.
  DATE_RANGES  = { "7d" => 7, "30d" => 30, "90d" => 90, "all" => nil }.freeze

  belongs_to :organization
  belongs_to :created_by, class_name: "User"

  has_one_attached :file

  enum :status, {
    pending:    "pending",
    generating: "generating",
    ready:      "ready",
    failed:     "failed"
  }

  validates :report_type, inclusion: { in: REPORT_TYPES }
  validates :format,      inclusion: { in: FORMATS }
  validates :status,      presence: true

  scope :recent_first, -> { order(created_at: :desc) }

  # Resolve a preset key (see DATE_RANGES) to the `from` timestamp for the report window.
  # Unknown or "all" → nil (open-ended, all-time).
  def self.date_range_from(preset)
    days = DATE_RANGES[preset.to_s]
    days ? days.days.ago.beginning_of_day : nil
  end

  def expired?
    expires_at&.past? || false
  end
end
