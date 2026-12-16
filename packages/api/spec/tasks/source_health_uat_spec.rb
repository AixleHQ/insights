# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "source_health:uat_seed" do
  before(:all) { Rails.application.load_tasks }

  let!(:owner) { create(:user) }
  let!(:member) { create(:user) }

  def run(name)
    Rake::Task[name].reenable
    Rake::Task[name].invoke
  end

  before do
    stub_const("ENV", ENV.to_h.merge("UAT_OWNER_EMAIL" => owner.email, "UAT_MEMBER_EMAIL" => member.email))
  end

  def states(org)
    Billing::SourceHealth.new(organization: org, start_date: 7.days.ago, end_date: Date.current).call
                         .to_h { |r| [ r[:label], r[:state] ] }
  end

  it "seeds one connector per derived state, idempotently, and cleans up" do
    2.times { run("source_health:uat_seed") }
    org = Organization.find_by!(slug: "uat-50-source-health")

    expect(org.organization_connectors.count).to eq(5)
    expect(states(org)).to eq(
      "[#50-uat] data pending" => "data_pending",
      "[#50-uat] key revoked" => "key_revoked",
      "[#50-uat] no usage" => "no_usage_detected",
      "[#50-uat] healthy" => "healthy",
      "[#50-uat] legacy error" => "error"
    )
    expect(org.organization_connectors.where(connector_type: %w[openai anthropic gemini openrouter])
              .pluck(:is_active).uniq).to eq([ false ])
    expect(org.organization_memberships.pluck(:role)).to match_array(%w[owner member])

    run("source_health:uat_cleanup")
    expect(Organization.find_by(slug: "uat-50-source-health")).to be_nil
    expect(ToolEvent.where(organization_id: org.id)).to be_empty
  end
end
