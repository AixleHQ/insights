class OrganizationSetting < ApplicationRecord
  belongs_to :organization

  validates :key, presence: true, uniqueness: { scope: :organization_id }
  # DB enforces NOT NULL; model guard provides a friendly error before hitting the constraint.
  validates :value, exclusion: { in: [ nil ], message: "must be provided" }

  def self.get(organization, key, default: nil)
    setting = find_by(organization: organization, key: key)
    setting.nil? ? default : setting.value
  end

  def self.set(organization, key, value)
    setting = find_or_initialize_by(organization: organization, key: key)
    setting.update!(value: value)
    setting
  end
end
