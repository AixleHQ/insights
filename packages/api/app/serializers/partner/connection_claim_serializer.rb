# frozen_string_literal: true

module Partner
  class ConnectionClaimSerializer
    include Alba::Resource

    attribute(:connection_id) { |claim| claim.connector.id }
    attribute(:secret) { |claim| claim.secret }
    attribute :organization do |claim|
      { id: claim.organization.id, name: claim.organization.name }
    end

    def serialize
      serializable_hash
    end
  end
end
