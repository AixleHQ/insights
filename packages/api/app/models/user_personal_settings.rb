class UserPersonalSettings < ApplicationRecord
  # Dashboard timezone is org-level (AIX-750); column drop is a follow-up two-step deploy.
  self.ignored_columns += [ "timezone" ]

  # Structured per-user preferences — distinct from key/value UserSetting (user_settings table)
  belongs_to :user
  validates :user_id, presence: true, uniqueness: true
  validates :cost_threshold_cents, numericality: { greater_than_or_equal_to: 0, allow_nil: true }
  validates :token_threshold, numericality: { greater_than_or_equal_to: 0, allow_nil: true }
  validates :monthly_budget_cents, numericality: { greater_than_or_equal_to: 0, allow_nil: true }
end
