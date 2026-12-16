# frozen_string_literal: true

module Partner
  class FlowDeploymentPolicy < ApplicationPolicy
    def claim?
      !record.disabled?
    end
  end
end
