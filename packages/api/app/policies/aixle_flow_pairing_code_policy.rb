# frozen_string_literal: true

class AixleFlowPairingCodePolicy < ApplicationPolicy
  def create?
    org_owner?(organization) || global_admin?
  end
end
