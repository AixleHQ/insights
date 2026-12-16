# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEventExportJob, type: :job do
  subject(:job) { described_class.new }

  let(:organization) { create(:organization) }
  let(:member)       { create(:organization_membership, organization: organization).user }
  let(:owner)        { create(:organization_membership, :owner, organization: organization).user }
  let(:other_user)   { create(:user) }
  let(:written)      { {} }
  let(:filters)      { { "sort_by" => "occurred_at", "direction" => "desc", "tz" => "Europe/Belgrade" } }

  before do
    allow(job).to receive(:jid).and_return("jid-1")
    allow(REDIS).to receive(:setex) { |key, _ttl, value| written[key] = value }
    create(:tool_event, organization: organization, user: member, tool_name: "cursor")
    create(:tool_event, organization: organization, user: other_user, tool_name: "claude_code")
  end

  def stored_csv
    written.find { |key, _| key.end_with?(":data") }&.last
  end

  it "does not raise for the member role and only exports that user's events" do
    expect { job.perform(filters, member.id, organization.id, "member") }.not_to raise_error

    csv = stored_csv
    expect(csv).to include("cursor")
    expect(csv).not_to include("claude_code")
  end

  it "exports every org event for org_admin" do
    job.perform(filters, owner.id, organization.id, "org_admin")

    csv = stored_csv
    expect(csv).to include("cursor")
    expect(csv).to include("claude_code")
  end

  it "applies repository_id=none and exports only null-repository events" do
    project = create(:project, organization: organization)
    repository = create(:repository, :local, organization: organization, project: project)
    create(:tool_event, organization: organization, user: member, tool_name: "windsurf", repository: repository)
    create(:tool_event, organization: organization, user: member, tool_name: "gemini_cli", repository: nil)

    job.perform(filters.merge("repository_id" => "none"), owner.id, organization.id, "org_admin")

    csv = stored_csv
    expect(csv).to include("gemini_cli")
    expect(csv).not_to include("windsurf")
  end

  context "when the hard cap is exceeded" do
    before { stub_const("Api::V1::EventsController::EXPORT_HARD_CAP", 1) }

    it "marks the export failed without writing a CSV or raising" do
      expect { job.perform(filters, owner.id, organization.id, "org_admin") }.not_to raise_error

      expect(stored_csv).to be_nil
      status = written.find { |key, _| key.end_with?(":status") }&.last
      expect(status).to eq("failed")
    end
  end

  it "never writes more than the hard cap even when rows arrive after the count" do
    stub_const("Api::V1::EventsController::EXPORT_HARD_CAP", 1)
    allow_any_instance_of(ActiveRecord::Relation).to receive(:count).and_return(1) # stale count

    job.perform(filters, owner.id, organization.id, "org_admin")

    expect(stored_csv.lines.drop(1).size).to eq(1)
  end
end
