# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockAttributionJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:connector) { create(:organization_connector, :bedrock, organization: organization) }

  def bedrock_event(user_id: user.id, project_id: nil, model: "claude-3-opus", tokens_in: nil, tokens_out: nil, metadata: {})
    attrs = {
      organization: organization, user_id: user_id, project_id: project_id,
      tool_name: "bedrock_api", event_type: "completion", model: model,
      metadata: { "connector_id" => connector.id, "inference_profile_arn" => "arn:aws:bedrock:us-east-1:1:application-inference-profile/x" }.merge(metadata)
    }
    attrs[:tokens_in] = tokens_in if tokens_in
    attrs[:tokens_out] = tokens_out if tokens_out
    create(:tool_event, **attrs)
  end

  before do
    create(:organization_membership, user: user, organization: organization)
  end

  describe "#perform" do
    it "resolves subproduct when missing" do
      event = bedrock_event(project_id: create(:project, organization: organization).id)
      allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
        .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: nil))

      described_class.new.perform(organization.id)

      expect(event.reload.metadata["subproduct"]).to eq("insights")
    end

    describe "model/cost_usd backfill" do
      it "backfills model and cost_usd from the resolved inference-profile model when model is nil" do
        event = bedrock_event(model: nil, tokens_in: 1_000_000, tokens_out: 1_000_000,
                               project_id: create(:project, organization: organization).id,
                               metadata: { "subproduct" => "insights" })
        allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
          .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: "claude-sonnet-4-6"))

        described_class.new.perform(organization.id)

        event.reload
        expect(event.model).to eq("claude-sonnet-4-6")
        expect(event.cost_usd).to eq(18.0)
      end

      it "does not overwrite model/cost_usd when the event already has a model" do
        event = bedrock_event(model: "claude-3-opus", tokens_in: 100, tokens_out: 50,
                               project_id: create(:project, organization: organization).id,
                               metadata: { "subproduct" => "insights" })
        allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
          .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: "claude-sonnet-4-6"))

        described_class.new.perform(organization.id)

        event.reload
        expect(event.model).to eq("claude-3-opus")
      end

      it "leaves model nil when the resolver can't determine one (access denied, unrecognized name)" do
        event = bedrock_event(model: nil, project_id: create(:project, organization: organization).id,
                               metadata: { "subproduct" => "insights" })
        allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
          .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: nil))

        expect { described_class.new.perform(organization.id) }.not_to raise_error
        expect(event.reload.model).to be_nil
      end

      it "backfills model even when subproduct and project_id are already set (only model is missing)" do
        event = bedrock_event(model: nil, tokens_in: 100, tokens_out: 50,
                               project_id: create(:project, organization: organization).id,
                               metadata: { "subproduct" => "insights", "repo_correlation_confidence" => 1.0 })
        allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
          .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: "claude-haiku-4-5"))

        described_class.new.perform(organization.id)

        expect(event.reload.model).to eq("claude-haiku-4-5")
      end

      it "does not call SubproductResolver again when subproduct and model are both already present" do
        bedrock_event(model: "claude-3-opus", project_id: create(:project, organization: organization).id,
                       metadata: { "subproduct" => "insights", "repo_correlation_confidence" => 1.0 })

        expect(BedrockInvocationLogs::SubproductResolver).not_to receive(:call)

        described_class.new.perform(organization.id)
      end

      it "backfills model/cost_usd from a system-default inference profile ARN (no subproduct available)" do
        event = bedrock_event(model: nil, tokens_in: 1_000_000, tokens_out: 1_000_000,
                               project_id: create(:project, organization: organization).id,
                               metadata: { "inference_profile_arn" => "arn:aws:bedrock:us-east-1:1:inference-profile/us.anthropic.claude-opus-4-7" })
        allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
          .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: nil, model: "claude-opus-4-7"))

        described_class.new.perform(organization.id)

        event.reload
        expect(event.model).to eq("claude-opus-4-7")
        expect(event.cost_usd).to be > 0
        expect(event.metadata["subproduct"]).to be_nil
      end
    end

    it "resolves project_id via git-time correlation when missing, above the confidence threshold" do
      project = create(:project, organization: organization)
      event = bedrock_event(metadata: { "subproduct" => "flow" })
      allow(BedrockInvocationLogs::RepoTimeCorrelator).to receive(:call)
        .and_return(BedrockInvocationLogs::RepoTimeCorrelator::Result.new(project_id: project.id, confidence: 0.9))

      described_class.new.perform(organization.id)

      expect(event.reload.project_id).to eq(project.id)
      expect(event.metadata["repo_correlation_confidence"]).to eq(0.9)
      expect(event.metadata["project_attribution_method"]).to eq("repo_time_correlation")
    end

    it "resolves project_id via the connector's subproduct mapping, bypassing repo-time correlation entirely" do
      mapped_project = create(:project, organization: organization)
      create(:bedrock_subproduct_mapping, organization_connector: connector, subproduct: "insights", project: mapped_project)
      event = bedrock_event(metadata: { "subproduct" => "insights" })

      expect(BedrockInvocationLogs::RepoTimeCorrelator).not_to receive(:call)

      described_class.new.perform(organization.id)

      expect(event.reload.project_id).to eq(mapped_project.id)
      expect(event.metadata["project_attribution_method"]).to eq("subproduct_mapping")
      expect(event.metadata).not_to have_key("repo_correlation_confidence")
    end

    it "uses the subproduct just resolved this run (not only a pre-existing one) for the mapping lookup" do
      mapped_project = create(:project, organization: organization)
      create(:bedrock_subproduct_mapping, organization_connector: connector, subproduct: "insights", project: mapped_project)
      event = bedrock_event
      allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
        .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: nil))

      described_class.new.perform(organization.id)

      expect(event.reload.project_id).to eq(mapped_project.id)
      expect(event.metadata["project_attribution_method"]).to eq("subproduct_mapping")
    end

    it "falls back to git-time correlation when the resolved subproduct has no mapping entry" do
      project = create(:project, organization: organization)
      create(:bedrock_subproduct_mapping, organization_connector: connector, subproduct: "insights",
                                           project: create(:project, organization: organization))
      event = bedrock_event(metadata: { "subproduct" => "flow" })
      allow(BedrockInvocationLogs::RepoTimeCorrelator).to receive(:call)
        .and_return(BedrockInvocationLogs::RepoTimeCorrelator::Result.new(project_id: project.id, confidence: 0.9))

      described_class.new.perform(organization.id)

      expect(event.reload.project_id).to eq(project.id)
      expect(event.metadata["project_attribution_method"]).to eq("repo_time_correlation")
    end

    it "does not assign project_id when confidence is below the org's min_attribution_confidence" do
      project = create(:project, organization: organization)
      event = bedrock_event(metadata: { "subproduct" => "flow" })
      allow(BedrockInvocationLogs::RepoTimeCorrelator).to receive(:call)
        .and_return(BedrockInvocationLogs::RepoTimeCorrelator::Result.new(project_id: project.id, confidence: 0.5))

      described_class.new.perform(organization.id)

      expect(event.reload.project_id).to be_nil
      expect(event.metadata["repo_correlation_confidence"]).to eq(0.5)
    end

    it "respects a custom org-level min_attribution_confidence setting" do
      OrganizationSetting.set(organization, "min_attribution_confidence", "0.95")
      project = create(:project, organization: organization)
      event = bedrock_event(metadata: { "subproduct" => "flow" })
      allow(BedrockInvocationLogs::RepoTimeCorrelator).to receive(:call)
        .and_return(BedrockInvocationLogs::RepoTimeCorrelator::Result.new(project_id: project.id, confidence: 0.9))

      described_class.new.perform(organization.id)

      expect(event.reload.project_id).to be_nil
    end

    it "does not reprocess an already-fully-attributed event" do
      bedrock_event(project_id: create(:project, organization: organization).id, metadata: { "subproduct" => "insights", "repo_correlation_confidence" => 1.0 })

      expect(BedrockInvocationLogs::SubproductResolver).not_to receive(:call)
      expect(BedrockInvocationLogs::RepoTimeCorrelator).not_to receive(:call)

      described_class.new.perform(organization.id)
    end

    it "skips events with no user_id (not yet correlated by the generic AttributionJob)" do
      bedrock_event(user_id: nil)

      expect(BedrockInvocationLogs::SubproductResolver).not_to receive(:call)

      described_class.new.perform(organization.id)
    end

    it "skips subproduct resolution gracefully when the connector no longer exists" do
      event = bedrock_event(metadata: { "connector_id" => SecureRandom.uuid })
      allow(BedrockInvocationLogs::RepoTimeCorrelator).to receive(:call)
        .and_return(BedrockInvocationLogs::RepoTimeCorrelator::Result.new(project_id: nil, confidence: 0.0))

      expect { described_class.new.perform(organization.id) }.not_to raise_error
      expect(event.reload.metadata["subproduct"]).to be_nil
    end

    it "processes all organizations when no ID provided" do
      bedrock_event(project_id: create(:project, organization: organization).id)
      allow(BedrockInvocationLogs::SubproductResolver).to receive(:call)
        .and_return(BedrockInvocationLogs::SubproductResolver::Result.new(subproduct: "insights", model: nil))

      stats = described_class.new.perform

      expect(stats[:organizations_processed]).to be >= 1
      expect(stats[:events_updated]).to be >= 1
    end

    it "records per-organization errors without aborting the whole run" do
      failing_org = organization
      bedrock_event(project_id: create(:project, organization: organization).id)
      allow(BedrockInvocationLogs::SubproductResolver).to receive(:call).and_raise(StandardError, "boom")

      stats = described_class.new.perform(failing_org.id)

      expect(stats[:errors]).to include(hash_including(organization_id: failing_org.id))
    end
  end
end
