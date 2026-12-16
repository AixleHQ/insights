# frozen_string_literal: true

module Partner
  class SecretSerializer
    include Alba::Resource

    attribute(:secret) { |connector| connector.plaintext_token }

    def serialize
      serializable_hash
    end
  end
end
