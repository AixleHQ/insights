# frozen_string_literal: true

module Partner
  class ProjectSerializer
    include Alba::Resource

    attributes :id, :name

    def serialize
      serializable_hash
    end
  end
end
