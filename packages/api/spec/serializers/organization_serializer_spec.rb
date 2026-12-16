# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizationSerializer, type: :serializer do
  let(:organization) { create(:organization) }

  it "defaults timezone to UTC when unset" do
    data = described_class.new(organization).serialize
    expect(data[:timezone] || data["timezone"]).to eq("UTC")
  end

  it "serializes a stored IANA timezone" do
    OrganizationSetting.set(organization, "timezone", "America/New_York")
    organization.reload
    data = described_class.new(organization).serialize
    expect(data[:timezone] || data["timezone"]).to eq("America/New_York")
  end
end
