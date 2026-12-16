# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::MemberBillingPrincipals do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:organization_membership, organization: organization, user: user) }
  let(:today) { Date.current }

  subject(:service) do
    described_class.new(organization: organization, membership: membership,
                        start_date: today - 30, end_date: today)
  end

  it "always surfaces the member's email as an OTEL runtime principal" do
    result = service.call

    otel = result.find { |p| p[:source_type] == "otel" }
    expect(otel).to include(identifier: user.email, klass: "runtime")
  end

  it "maps a vendor API key tool account to a billing principal" do
    create(:user_tool_account, organization_membership: membership,
                               tool_name: "anthropic_api", external_user_id: "sk-ant-1",
                               connection_state: "active")

    principal = service.call.find { |p| p[:source_type] == "anthropic_api" }
    expect(principal).to include(identifier: "sk-ant-1", klass: "billing")
  end

  it "maps a Bedrock role account to a bedrock_role billing principal" do
    # bedrock_api is a valid tool_name in prod; assert the mapping table directly so the
    # test does not depend on the DB enum (test DB schema drift on this enum in some envs).
    expect(described_class::TOOL_ACCOUNT_MAP["bedrock_api"]).to eq([ "bedrock_role", "billing" ])
  end

  it "derives a runtime OTEL principal from a correlation_method on the member's events" do
    create(:tool_event, organization: organization, user: user, occurred_at: (today - 1).to_time,
                        metadata: { "correlation_method" => "email" })

    otel_runtime = service.call.select { |p| p[:source_type] == "otel" && p[:klass] == "runtime" }
    expect(otel_runtime).to be_present
  end

  it "deduplicates by (source_type, identifier)" do
    create(:tool_event, organization: organization, user: user, occurred_at: (today - 1).to_time,
                        metadata: { "correlation_method" => "email" })

    # The email correlation principal and the baseline otel email principal share the same key.
    otel_email = service.call.select { |p| p[:source_type] == "otel" && p[:identifier] == user.email }
    expect(otel_email.length).to eq(1)
  end
end
