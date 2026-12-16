# frozen_string_literal: true

class OrganizationWithMembershipSerializer < OrganizationSerializer
  attribute :user_role do |org|
    params[:user]&.role_in(org)
  end

  attribute :welcomed_at do |org|
    params[:user]&.organization_memberships&.find_by(organization: org)&.welcomed_at
  end
end
