# frozen_string_literal: true

class FlowPairingCode < ApplicationRecord
  class InvalidCode < StandardError; end

  ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ".chars.freeze
  CODE_LENGTH = 8
  TTL = 15.minutes
  LOOKALIKES = { "I" => "1", "L" => "1", "O" => "0" }.freeze

  belongs_to :organization
  belongs_to :issued_by_user, class_name: "User", optional: true
  belongs_to :redeemed_by_flow_deployment, class_name: "FlowDeployment", optional: true

  validates :code_hash, presence: true, uniqueness: true
  validates :expires_at, presence: true

  scope :redeemable, -> { where(redeemed_at: nil).where("expires_at > ?", Time.current) }

  def self.issue!(organization:, user:)
    attempts = 0
    begin
      normalized = Array.new(CODE_LENGTH) { ALPHABET[SecureRandom.random_number(ALPHABET.size)] }.join
      record = create!(
        organization: organization,
        issued_by_user: user,
        code_hash: hash_code(normalized),
        expires_at: TTL.from_now
      )
      [ record, display_format(normalized) ]
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts < 3
      raise
    end
  end

  def self.redeem!(raw_code, deployment:)
    redeem_record!(raw_code, deployment: deployment).organization
  end

  def self.redeem_record!(raw_code, deployment:)
    normalized = normalize(raw_code)
    raise InvalidCode if normalized.nil?

    record = lock.find_by(code_hash: hash_code(normalized))
    raise InvalidCode if record.nil? || record.redeemed_at.present? || record.expires_at <= Time.current
    raise InvalidCode unless record.organization.is_active?

    record.update!(redeemed_at: Time.current, redeemed_by_flow_deployment: deployment)
    record
  end

  def self.normalize(raw_code)
    return nil unless raw_code.is_a?(String)

    normalized = raw_code.upcase.gsub(/[\s-]/, "").gsub(/[ILO]/, LOOKALIKES)
    normalized if normalized.length == CODE_LENGTH && normalized.chars.all? { |char| ALPHABET.include?(char) }
  end

  def self.hash_code(normalized)
    Digest::SHA256.hexdigest(normalized)
  end

  def self.display_format(normalized)
    "#{normalized[0, 4]}-#{normalized[4, 4]}"
  end
end
