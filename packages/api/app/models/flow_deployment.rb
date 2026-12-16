# frozen_string_literal: true

class FlowDeployment < ApplicationRecord
  KINDS = %w[hosted self_hosted].freeze

  validates :name, presence: true
  validates :kind, inclusion: { in: KINDS }
  validates :secret_hash, presence: true

  scope :enabled, -> { where(disabled_at: nil) }

  def self.register!(name:, kind:)
    raw_secret = generate_secret
    deployment = create!(name: name, kind: kind, secret_hash: hash_secret(raw_secret))
    [ deployment, raw_secret ]
  end

  def self.authenticate(id, raw_secret)
    return nil unless id.to_s.match?(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/) && raw_secret.present?

    deployment = enabled.find_by(id: id)
    deployment if deployment&.secret_matches?(raw_secret)
  end

  def self.generate_secret
    SecureRandom.urlsafe_base64(32)
  end

  def self.hash_secret(raw_secret)
    Digest::SHA256.hexdigest(raw_secret.to_s)
  end

  def secret_matches?(raw_secret)
    candidate = self.class.hash_secret(raw_secret)
    matches = ActiveSupport::SecurityUtils.secure_compare(candidate, secret_hash)
    return true if matches
    return false unless previous_secret_hash.present? && previous_secret_expires_at&.future?

    ActiveSupport::SecurityUtils.secure_compare(candidate, previous_secret_hash)
  end

  def rotate_secret!(grace: 24.hours)
    raw_secret = self.class.generate_secret
    update!(
      previous_secret_hash: secret_hash,
      previous_secret_expires_at: grace.from_now,
      secret_hash: self.class.hash_secret(raw_secret)
    )
    raw_secret
  end

  def disabled?
    disabled_at.present?
  end

  def disable!
    update!(disabled_at: Time.current)
  end

  def enable!
    update!(disabled_at: nil)
  end
end
