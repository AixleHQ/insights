# frozen_string_literal: true

class FlowPairingCodeSerializer < BaseSerializer
  attributes :code

  attribute :expires_at do |issued|
    issued.expires_at.iso8601
  end
end
