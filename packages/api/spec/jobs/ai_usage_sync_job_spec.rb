# frozen_string_literal: true

require "rails_helper"

RSpec.describe AiUsageSyncJob, type: :job do
  subject(:job) { described_class.new }

  let(:organization) { create(:organization) }

  def find_synced_event(external_id)
    ToolEvent.find_by("organization_id = ? AND metadata->>'external_id' = ?", organization.id, external_id)
  end

  describe "#perform — Anthropic provider" do
    let(:connector) do
      create(:organization_connector,
        organization: organization,
        connector_type: "anthropic",
        access_token: "sk-ant-admin-test",
        is_active: true)
    end

    let(:sample_usage) do
      [
        {
          external_id: "anthropic-claude-sonnet-4-6-2026-04-08",
          model: "claude-sonnet-4-6",
          tokens_in: 50_000,
          tokens_out: 15_000,
          cache_read_tokens: 5_000,
          cache_write_tokens: 2_000,
          occurred_at: Time.parse("2026-04-08T00:00:00Z")
        }
      ]
    end

    before do
      connector
      allow(Oauth::AnthropicProvider).to receive(:new).and_call_original
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return(sample_usage)
      # Default: no owner resolved (service/shared key). Resolved-email cases override this.
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:api_key_email_map).and_return({})
    end

    it "creates a ToolEvent for each usage entry" do
      expect {
        job.perform(organization.id, "anthropic")
      }.to change(ToolEvent, :count).by(1)
    end

    it "sets tool_name to anthropic_api" do
      job.perform(organization.id, "anthropic")

      expect(find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08").tool_name).to eq("anthropic_api")
    end

    it "sets the correct model, tokens, and occurred_at" do
      job.perform(organization.id, "anthropic")

      event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
      expect(event).to have_attributes(ingest_channel: "provider_sync", schema_version: "v2")
      expect(event.model).to eq("claude-sonnet-4-6")
      expect(event.tokens_in).to eq(50_000)
      expect(event.tokens_out).to eq(15_000)
      expect(event.occurred_at).to be_within(1.second).of(Time.parse("2026-04-08T00:00:00Z"))
    end

    it "stores the cache token breakdown in dedicated columns (AIX-752)" do
      job.perform(organization.id, "anthropic")

      event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
      expect(event.cache_read_tokens).to eq(5_000)
      expect(event.cache_write_tokens).to eq(2_000)
    end

    it "prices cache tokens at cache rate, not the full input rate (AIX-752)" do
      job.perform(organization.id, "anthropic")

      event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
      expect(event.cost_usd.to_f).to be_within(0.001).of(0.384)
    end

    it "stores external_id and reconciled flag in metadata" do
      job.perform(organization.id, "anthropic")

      event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
      expect(event.metadata["external_id"]).to eq("anthropic-claude-sonnet-4-6-2026-04-08")
      expect(event.metadata["reconciled"]).to be true
    end

    context "when the usage entry carries an api_key_id but the owner can't be resolved" do
      let(:sample_usage) do
        [
          {
            external_id: "anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08",
            model: "claude-sonnet-4-6",
            api_key_id: "apikey_xyz789",
            tokens_in: 50_000,
            tokens_out: 15_000,
            cache_read_tokens: 5_000,
            cache_write_tokens: 2_000,
            occurred_at: Time.parse("2026-04-08T00:00:00Z")
          }
        ]
      end

      it "falls back to carrying the api_key_id as metadata.external_user_id (manual mapping)" do
        job.perform(organization.id, "anthropic")

        event = find_synced_event("anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08")
        expect(event.metadata["external_user_id"]).to eq("apikey_xyz789")
        expect(event.metadata["anthropic_api_key_id"]).to eq("apikey_xyz789")
        # The key id is never written to the event's user_id.
        expect(event.user_id).to be_nil
      end
    end

    context "when the api key owner resolves to a member email (AIX-828)" do
      let(:sample_usage) do
        [
          {
            external_id: "anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08",
            model: "claude-sonnet-4-6",
            api_key_id: "apikey_xyz789",
            tokens_in: 50_000,
            tokens_out: 15_000,
            cache_read_tokens: 5_000,
            cache_write_tokens: 2_000,
            occurred_at: Time.parse("2026-04-08T00:00:00Z")
          }
        ]
      end

      before do
        allow_any_instance_of(Oauth::AnthropicProvider)
          .to receive(:api_key_email_map)
          .and_return({ "apikey_xyz789" => "dev@example.com" })
      end

      it "stamps metadata.email and never the api_key_id as an identity" do
        job.perform(organization.id, "anthropic")

        event = find_synced_event("anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08")
        expect(event.metadata["email"]).to eq("dev@example.com")
        expect(event.metadata["anthropic_api_key_id"]).to eq("apikey_xyz789")
        # Resolved by email, so the key id is NOT reused as external_user_id.
        expect(event.metadata).not_to have_key("external_user_id")
      end

      context "when the owner is an org member (AIX-830 reopen)" do
        let(:member) { create(:user, email: "dev@example.com") }

        before { create(:organization_membership, user: member, organization: organization) }

        # The usage date is months in the past — outside the AttributionJob's 7-day lookback,
        # like an initial 90-day backfill on a new org. The sync itself must attribute it.
        it "binds the event to the member instead of leaving it Unattributed" do
          job.perform(organization.id, "anthropic")

          event = find_synced_event("anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08")
          expect(event.user_id).to eq(member.id)
          expect(event.metadata["correlation_method"]).to eq("email")
        end

        it "still marks the connector synced when the attribution pass fails" do
          allow(Ai::CorrelationService).to receive(:correlate_unattributed).and_raise(StandardError, "boom")

          job.perform(organization.id, "anthropic")

          expect(connector.reload.status).not_to eq("error")
          expect(find_synced_event("anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08")).to be_present
        end
      end

      it "leaves the event unattributed when the owner email is not an org member" do
        job.perform(organization.id, "anthropic")

        event = find_synced_event("anthropic-apikey_xyz789-claude-sonnet-4-6-2026-04-08")
        expect(event.user_id).to be_nil
      end
    end

    context "when the usage entry has no api_key_id (Workbench / pooled)" do
      it "does not stamp external_user_id" do
        job.perform(organization.id, "anthropic")

        event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
        expect(event.metadata).not_to have_key("external_user_id")
        expect(event.metadata).not_to have_key("anthropic_api_key_id")
      end
    end

    it "calculates cost_usd via ModelPricingService" do
      job.perform(organization.id, "anthropic")

      expect(find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08").cost_usd).to be > 0
    end

    it "uses 90-day window on initial sync (no last_sync_at)" do
      connector.update!(last_sync_at: nil)
      provider = instance_double(Oauth::AnthropicProvider)
      allow(provider).to receive(:fetch_usage).and_return(sample_usage)
      allow(provider).to receive(:api_key_email_map).and_return({})
      allow(Oauth::AnthropicProvider).to receive(:new).and_return(provider)

      travel_to Time.zone.now do
        job.perform(organization.id, "anthropic")

        expect(provider).to have_received(:fetch_usage)
          .with(start_date: 90.days.ago.to_date, end_date: Date.today)
      end
    end

    context "billing projection window (AIX-886)" do
      before { allow(BillingProjectionJob).to receive_messages(perform_async: nil, enqueue_debounced: nil) }

      it "projects the whole 90-day backfill after an initial sync, not the default 35 days" do
        connector.update!(last_sync_at: nil)

        job.perform(organization.id, "anthropic")

        expect(BillingProjectionJob).to have_received(:perform_async).with(organization.id, 90)
        expect(BillingProjectionJob).not_to have_received(:enqueue_debounced)
      end

      it "keeps the debounced default-window projection on a recurring sync" do
        connector.update!(last_sync_at: 1.hour.ago)

        job.perform(organization.id, "anthropic")

        expect(BillingProjectionJob).to have_received(:enqueue_debounced).with(organization.id)
        expect(BillingProjectionJob).not_to have_received(:perform_async)
      end

      it "keeps the default window when the initial sync returned no data" do
        connector.update!(last_sync_at: nil)
        allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return([])

        job.perform(organization.id, "anthropic")

        expect(BillingProjectionJob).to have_received(:enqueue_debounced).with(organization.id)
      end
    end

    it "uses 7-day window on recurring sync (has last_sync_at)" do
      connector.update!(last_sync_at: 1.hour.ago)
      provider = instance_double(Oauth::AnthropicProvider)
      allow(provider).to receive(:fetch_usage).and_return(sample_usage)
      allow(provider).to receive(:api_key_email_map).and_return({})
      allow(Oauth::AnthropicProvider).to receive(:new).and_return(provider)

      travel_to Time.zone.now do
        job.perform(organization.id, "anthropic")

        expect(provider).to have_received(:fetch_usage)
          .with(start_date: 7.days.ago.to_date, end_date: Date.today)
      end
    end

    it "does not create a duplicate ToolEvent when the same job runs twice" do
      job.perform(organization.id, "anthropic")

      expect {
        job.perform(organization.id, "anthropic")
      }.not_to change(ToolEvent, :count)
    end

    it "updates the existing event's sync fields on re-sync" do
      job.perform(organization.id, "anthropic")

      event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
      updated_usage = sample_usage.map do |usage|
        usage.merge(tokens_in: usage[:tokens_in] * 10, tokens_out: usage[:tokens_out] * 10)
      end
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return(updated_usage)

      job.perform(organization.id, "anthropic")

      event.reload
      expect(event.tokens_in).to eq(500_000)
      expect(event.tokens_out).to eq(150_000)
      expect(event.tokens_total).to eq(650_000)
      expect(event.cost_usd).to be > 0
    end

    it "detects a cache-token-only change and updates the existing event (AIX-752)" do
      job.perform(organization.id, "anthropic")

      event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
      updated_usage = sample_usage.map { |usage| usage.merge(cache_read_tokens: 9_000) }
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return(updated_usage)

      job.perform(organization.id, "anthropic")

      event.reload
      expect(event.cache_read_tokens).to eq(9_000)
    end

    context "when model is unknown" do
      let(:sample_usage) do
        [
          {
            external_id: "anthropic-claude-unknown-model-2026-04-08",
            model: "claude-unknown-model",
            tokens_in: 1_000,
            tokens_out: 500,
            occurred_at: Time.parse("2026-04-08T00:00:00Z")
          }
        ]
      end

      it "falls back to default pricing without raising" do
        expect {
          job.perform(organization.id, "anthropic")
        }.not_to raise_error

        expect(find_synced_event("anthropic-claude-unknown-model-2026-04-08").cost_usd).to be > 0
      end
    end

    it "does not create any ToolEvents when fetch_usage returns nil" do
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return(nil)

      expect {
        job.perform(organization.id, "anthropic")
      }.not_to change(ToolEvent, :count)
    end

    it "marks the connector errored without raising when the Admin key is dead (ConnectorAuthError, AIX-858)" do
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage)
        .and_raise(Oauth::ConnectorAuthError, "Anthropic usage report returned HTTP 401 — invalid or revoked Admin API key")

      expect {
        job.perform(organization.id, "anthropic")
      }.not_to raise_error

      connector.reload
      expect(connector.status).to eq("error")
      expect(connector.last_error).to match(/HTTP 401/)
      expect(connector.auth_revoked?).to be(true)
    end

    it "does not mark a generic failure as key revoked" do
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage)
        .and_raise(StandardError, "HTTP 500 upstream timeout")

      job.perform(organization.id, "anthropic")

      connector.reload
      expect(connector.status).to eq("error")
      expect(connector.auth_revoked?).to be(false)
    end

    it "does not create any ToolEvents when no active Anthropic connector exists" do
      connector.update!(is_active: false)

      expect {
        job.perform(organization.id, "anthropic")
      }.not_to change(ToolEvent, :count)
    end
  end

  describe "#perform — OpenAI provider" do
    let(:connector) do
      create(:organization_connector,
        organization: organization,
        connector_type: "openai",
        access_token: "sk-admin-test",
        is_active: true)
    end

    let(:sample_usage) do
      [
        {
          external_id: "openai-gpt-4o-2026-04-08",
          model: "gpt-4o",
          tokens_in: 50_000,
          tokens_out: 15_000,
          cache_read_tokens: 8_000,
          occurred_at: Time.utc(2026, 4, 8)
        }
      ]
    end

    before do
      connector
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage).and_return(sample_usage)
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_costs).and_return({})
    end

    it "creates a ToolEvent for each usage entry" do
      expect {
        job.perform(organization.id, "openai")
      }.to change(ToolEvent, :count).by(1)
    end

    it "sets tool_name to openai_api" do
      job.perform(organization.id, "openai")

      expect(find_synced_event("openai-gpt-4o-2026-04-08").tool_name).to eq("openai_api")
    end

    it "sets the correct model, tokens, and occurred_at" do
      job.perform(organization.id, "openai")

      event = find_synced_event("openai-gpt-4o-2026-04-08")
      expect(event.model).to eq("gpt-4o")
      expect(event.tokens_in).to eq(50_000)
      expect(event.tokens_out).to eq(15_000)
      expect(event.occurred_at).to be_within(1.second).of(Time.utc(2026, 4, 8))
    end

    it "stores external_id and reconciled flag in metadata" do
      job.perform(organization.id, "openai")

      event = find_synced_event("openai-gpt-4o-2026-04-08")
      expect(event.metadata["external_id"]).to eq("openai-gpt-4o-2026-04-08")
      expect(event.metadata["reconciled"]).to be true
    end

    it "stores cache_read_tokens and never sets cache_write_tokens (AIX-752)" do
      job.perform(organization.id, "openai")

      event = find_synced_event("openai-gpt-4o-2026-04-08")
      expect(event.cache_read_tokens).to eq(8_000)
      expect(event.cache_write_tokens).to eq(0)
    end

    it "calculates cost_usd via ModelPricingService" do
      job.perform(organization.id, "openai")

      expect(find_synced_event("openai-gpt-4o-2026-04-08").cost_usd).to be > 0
    end

    it "uses 90-day window on initial sync (no last_sync_at)" do
      connector.update!(last_sync_at: nil)
      provider = instance_double(Oauth::OpenaiProvider)
      allow(provider).to receive(:fetch_usage).and_return(sample_usage)
      allow(provider).to receive(:fetch_costs).and_return({})
      allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider)

      travel_to Time.zone.now do
        job.perform(organization.id, "openai")

        expect(provider).to have_received(:fetch_usage)
          .with(start_date: 90.days.ago.to_date, end_date: Date.today)
      end
    end

    it "uses 7-day window on recurring sync (has last_sync_at)" do
      connector.update!(last_sync_at: 1.hour.ago)
      provider = instance_double(Oauth::OpenaiProvider)
      allow(provider).to receive(:fetch_usage).and_return(sample_usage)
      allow(provider).to receive(:fetch_costs).and_return({})
      allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider)

      travel_to Time.zone.now do
        job.perform(organization.id, "openai")

        expect(provider).to have_received(:fetch_usage)
          .with(start_date: 7.days.ago.to_date, end_date: Date.today)
      end
    end

    it "does not create a duplicate ToolEvent when the same job runs twice" do
      job.perform(organization.id, "openai")

      expect {
        job.perform(organization.id, "openai")
      }.not_to change(ToolEvent, :count)
    end

    it "updates the existing event's sync fields on re-sync" do
      job.perform(organization.id, "openai")

      event = find_synced_event("openai-gpt-4o-2026-04-08")
      updated_usage = sample_usage.map do |usage|
        usage.merge(tokens_in: usage[:tokens_in] * 10, tokens_out: usage[:tokens_out] * 10)
      end
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage).and_return(updated_usage)

      job.perform(organization.id, "openai")

      event.reload
      expect(event.tokens_in).to eq(500_000)
      expect(event.tokens_out).to eq(150_000)
      expect(event.tokens_total).to eq(650_000)
      expect(event.cost_usd).to be > 0
    end

    context "when model is unknown" do
      let(:sample_usage) do
        [
          {
            external_id: "openai-gpt-unknown-model-2026-04-08",
            model: "gpt-unknown-model",
            tokens_in: 1_000,
            tokens_out: 500,
            occurred_at: Time.utc(2026, 4, 8)
          }
        ]
      end

      it "falls back to default pricing without raising" do
        expect {
          job.perform(organization.id, "openai")
        }.not_to raise_error

        expect(find_synced_event("openai-gpt-unknown-model-2026-04-08").cost_usd).to be > 0
      end
    end

    it "does not create any ToolEvents when fetch_usage returns nil" do
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage).and_return(nil)

      expect {
        job.perform(organization.id, "openai")
      }.not_to change(ToolEvent, :count)
    end

    it "marks the connector errored when fetch_usage fails (returns nil)" do
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage).and_return(nil)

      job.perform(organization.id, "openai")

      connector.reload
      expect(connector.status).to eq("error")
      expect(connector.last_error).to be_present
    end

    it "marks the connector errored without raising when the admin key is dead (ConnectorAuthError, AIX-858)" do
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage)
        .and_raise(Oauth::ConnectorAuthError, "OpenAI usage/completions returned HTTP 401 — invalid or revoked admin key")

      expect {
        job.perform(organization.id, "openai")
      }.not_to raise_error

      connector.reload
      expect(connector.status).to eq("error")
      expect(connector.last_error).to match(/HTTP 401/)
    end

    it "marks the connector synced after a successful run" do
      job.perform(organization.id, "openai")

      expect(connector.reload.status).to eq("connected")
      expect(connector.last_sync_at).to be_present
    end

    it "marks the connector synced when fetch_usage returns empty (no usage in period)" do
      allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage).and_return([])

      expect {
        job.perform(organization.id, "openai")
      }.not_to change(ToolEvent, :count)

      expect(connector.reload.status).to eq("connected")
    end

    it "does not call fetch_costs when fetch_usage returns empty" do
      provider_double = instance_double(Oauth::OpenaiProvider)
      allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider_double)
      allow(provider_double).to receive(:fetch_usage).and_return([])
      expect(provider_double).not_to receive(:fetch_costs)

      job.perform(organization.id, "openai")
    end

    it "does not create any ToolEvents when no active OpenAI connector exists" do
      connector.update!(is_active: false)

      expect {
        job.perform(organization.id, "openai")
      }.not_to change(ToolEvent, :count)
    end

    context "cost source — API vs ModelPricingService" do
      let(:usage_date) { Date.new(2026, 4, 8) }
      let(:provider_double) { instance_double(Oauth::OpenaiProvider) }

      before do
        connector
        allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider_double)
        allow(provider_double).to receive(:fetch_usage).and_return([
          {
            external_id: "openai-gpt-4o-2026-04-08",
            model: "gpt-4o",
            tokens_in: 50_000,
            tokens_out: 15_000,
            occurred_at: Time.utc(2026, 4, 8)
          }
        ])
      end

      context "when the costs endpoint returns a matching cost" do
        before do
          allow(provider_double).to receive(:fetch_costs)
            .and_return({ [ "gpt-4o", nil, nil, usage_date ] => 0.05 })
        end

        it "uses the API cost directly" do
          expect(ModelPricingService).not_to receive(:calculate_cost)

          job.perform(organization.id, "openai")

          expect(find_synced_event("openai-gpt-4o-2026-04-08").cost_usd).to eq(0.05)
        end
      end

      context "when the API cost is 0.0 (zero is a valid authoritative value)" do
        before do
          allow(provider_double).to receive(:fetch_costs)
            .and_return({ [ "gpt-4o", nil, nil, usage_date ] => 0.0 })
        end

        it "stores 0.0 and does not fall back to ModelPricingService" do
          expect(ModelPricingService).not_to receive(:calculate_cost)

          job.perform(organization.id, "openai")

          expect(find_synced_event("openai-gpt-4o-2026-04-08").cost_usd).to eq(0.0)
        end
      end

      context "when the costs hash has no matching entry" do
        before do
          allow(provider_double).to receive(:fetch_costs).and_return({})
        end

        it "falls back to ModelPricingService" do
          job.perform(organization.id, "openai")

          expect(find_synced_event("openai-gpt-4o-2026-04-08").cost_usd).to be > 0
        end
      end

      context "when some entries have API cost and some do not" do
        before do
          allow(provider_double).to receive(:fetch_usage).and_return([
            {
              external_id: "openai-gpt-4o-2026-04-08",
              model: "gpt-4o",
              tokens_in: 50_000,
              tokens_out: 15_000,
              occurred_at: Time.utc(2026, 4, 8)
            },
            {
              external_id: "openai-gpt-4o-mini-2026-04-08",
              model: "gpt-4o-mini",
              tokens_in: 10_000,
              tokens_out: 3_000,
              occurred_at: Time.utc(2026, 4, 8)
            }
          ])
          allow(provider_double).to receive(:fetch_costs)
            .and_return({ [ "gpt-4o", nil, nil, usage_date ] => 0.07 })
        end

        it "uses API cost for the matched entry and ModelPricingService for the other" do
          job.perform(organization.id, "openai")

          gpt4o_event = find_synced_event("openai-gpt-4o-2026-04-08")
          mini_event  = find_synced_event("openai-gpt-4o-mini-2026-04-08")

          expect(gpt4o_event.cost_usd).to eq(0.07)
          expect(mini_event.cost_usd).to be > 0
        end
      end
    end

    context "OpenAI user/project attribution (AIX-720)" do
      let(:provider_double) { instance_double(Oauth::OpenaiProvider) }
      let(:project) { create(:project, organization: organization) }

      before do
        connector
        allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider_double)
        allow(provider_double).to receive(:fetch_costs).and_return({})
        allow(provider_double).to receive(:fetch_usage).and_return([
          {
            external_id: "openai-proj_X-user_A-gpt-4o-2026-04-08",
            model: "gpt-4o",
            openai_user_id: "user_A",
            openai_project_id: "proj_X",
            tokens_in: 50_000,
            tokens_out: 15_000,
            occurred_at: Time.utc(2026, 4, 8)
          }
        ])
      end

      it "carries the OpenAI user id as metadata.external_user_id for the correlation ladder" do
        job.perform(organization.id, "openai")

        event = find_synced_event("openai-proj_X-user_A-gpt-4o-2026-04-08")
        expect(event.metadata["external_user_id"]).to eq("user_A")
        expect(event.metadata["openai_project_id"]).to eq("proj_X")
      end

      it "resolves the OpenAI project id to our Project via ProjectSetting" do
        ProjectSetting.set(project, Billing::OpenaiProjectResolver::SETTING_KEY, "proj_X")

        job.perform(organization.id, "openai")

        event = find_synced_event("openai-proj_X-user_A-gpt-4o-2026-04-08")
        expect(event.project_id).to eq(project.id)
      end

      it "leaves project_id nil when no ProjectSetting maps the OpenAI project" do
        job.perform(organization.id, "openai")

        event = find_synced_event("openai-proj_X-user_A-gpt-4o-2026-04-08")
        expect(event.project_id).to be_nil
      end
    end

    context "when fetch_usage raises PermissionDeniedError (403 on usage endpoint)" do
      let(:provider_double) { instance_double(Oauth::OpenaiProvider) }

      before do
        connector
        allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider_double)
        allow(provider_double).to receive(:fetch_usage)
          .and_raise(Oauth::PermissionDeniedError, "OpenAI admin key lacks permissions (403).")
      end

      it "does not create any ToolEvents" do
        expect { job.perform(organization.id, "openai") }.not_to change(ToolEvent, :count)
      end

      it "does not update connector status or last_sync_at" do
        previous_status  = connector.status
        previous_sync_at = connector.last_sync_at

        job.perform(organization.id, "openai")

        connector.reload
        expect(connector.status).to eq(previous_status)
        expect(connector.last_sync_at).to eq(previous_sync_at)
      end

      it "does not call mark_error! on the connector" do
        expect(connector).not_to receive(:mark_error!)

        job.perform(organization.id, "openai")
      end

      it "logs a warning mentioning permission denied" do
        expect(Rails.logger).to receive(:warn).with(/permission denied/i).at_least(:once)

        job.perform(organization.id, "openai")
      end
    end

    context "when fetch_costs raises PermissionDeniedError (403 on costs endpoint)" do
      let(:provider_double) { instance_double(Oauth::OpenaiProvider) }

      before do
        connector
        allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider_double)
        allow(provider_double).to receive(:fetch_usage).and_return([
          {
            external_id: "openai-gpt-4o-2026-04-08",
            model: "gpt-4o",
            tokens_in: 50_000,
            tokens_out: 15_000,
            occurred_at: Time.utc(2026, 4, 8)
          }
        ])
        allow(provider_double).to receive(:fetch_costs)
          .and_raise(Oauth::PermissionDeniedError, "OpenAI admin key lacks permissions (403).")
      end

      it "does not create any ToolEvents" do
        expect { job.perform(organization.id, "openai") }.not_to change(ToolEvent, :count)
      end

      it "does not update connector status or last_sync_at" do
        previous_status  = connector.status
        previous_sync_at = connector.last_sync_at

        job.perform(organization.id, "openai")

        connector.reload
        expect(connector.status).to eq(previous_status)
        expect(connector.last_sync_at).to eq(previous_sync_at)
      end

      it "does not call mark_error! on the connector" do
        expect(connector).not_to receive(:mark_error!)

        job.perform(organization.id, "openai")
      end

      it "logs a warning mentioning permission denied" do
        expect(Rails.logger).to receive(:warn).with(/permission denied/i).at_least(:once)

        job.perform(organization.id, "openai")
      end
    end

    context "integration — WebMock wiring (no doubles)" do
      let(:usage_url) { "https://api.openai.com/v1/organization/usage/completions" }
      let(:costs_url) { "https://api.openai.com/v1/organization/costs" }
      let(:usage_date) { Date.new(2026, 4, 8) }

      before do
        connector
        # Override the outer describe-level allow_any_instance_of stubs so real methods run
        # and WebMock can intercept the HTTP calls.
        allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_usage).and_call_original
        allow_any_instance_of(Oauth::OpenaiProvider).to receive(:fetch_costs).and_call_original

        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(
            status: 200,
            body: {
              "data" => [
                {
                  "start_time" => Time.utc(2026, 4, 8).to_i,
                  "results" => [
                    { "model" => "gpt-4o", "input_tokens" => 1_000, "output_tokens" => 500, "input_cached_tokens" => 0 }
                  ]
                }
              ],
              "has_more" => false,
              "next_page" => nil
            }.to_json,
            headers: { "Content-Type" => "application/json" }
          )

        stub_request(:get, costs_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(
            status: 200,
            body: {
              "data" => [
                {
                  "start_time" => Time.utc(2026, 4, 8).to_i,
                  "results" => [
                    { "model" => "gpt-4o", "amount" => { "value" => 0.042, "currency" => "usd" } }
                  ]
                }
              ],
              "has_more" => false,
              "next_page" => nil
            }.to_json,
            headers: { "Content-Type" => "application/json" }
          )
      end

      it "calls both completions and costs URLs and stores the API cost" do
        job.perform(organization.id, "openai")

        expect(WebMock).to have_requested(:get, /organization\/usage\/completions/).once
        expect(WebMock).to have_requested(:get, /organization\/costs/).once

        event = find_synced_event("openai-gpt-4o-2026-04-08")
        expect(event).to be_present
        expect(event.cost_usd).to eq(0.042)
        expect(event.tool_name).to eq("openai_api")
      end
    end

    context "re-sync updates cost_usd when API value becomes available" do
      let(:usage_date) { Date.new(2026, 4, 8) }
      let(:provider_double) { instance_double(Oauth::OpenaiProvider) }

      before do
        connector
        allow(Oauth::OpenaiProvider).to receive(:new).and_return(provider_double)
        allow(provider_double).to receive(:fetch_usage).and_return([
          {
            external_id: "openai-gpt-4o-2026-04-08",
            model: "gpt-4o",
            tokens_in: 50_000,
            tokens_out: 15_000,
            occurred_at: Time.utc(2026, 4, 8)
          }
        ])
      end

      it "updates cost_usd on re-sync when API cost differs from initial estimate" do
        # First sync: no API cost, ModelPricingService provides estimate
        allow(provider_double).to receive(:fetch_costs).and_return({})
        job.perform(organization.id, "openai")

        event = find_synced_event("openai-gpt-4o-2026-04-08")
        estimated_cost = event.cost_usd
        expect(estimated_cost).to be > 0

        # Second sync: API now returns authoritative cost
        allow(provider_double).to receive(:fetch_costs)
          .and_return({ [ "gpt-4o", nil, nil, usage_date ] => 0.05 })
        job.perform(organization.id, "openai")

        expect(event.reload.cost_usd).to eq(0.05)
        expect(event.reload.cost_usd).not_to eq(estimated_cost)
      end
    end

    describe "disconnect + reconnect (AIX-842)" do
      it "does not duplicate already-synced events when the connector is reconnected with a new id" do
        job.perform(organization.id, "openai")
        expect(ToolEvent.where(tool_name: "openai_api").count).to eq(1)

        # Disconnect destroys the connector row; events keep the old connector_id in metadata.
        connector.destroy!

        # Reconnect mints a new connector with a different id and syncs the same usage.
        new_connector = create(:organization_connector,
          organization: organization,
          connector_type: "openai",
          access_token: "sk-admin-test",
          is_active: true)

        expect {
          job.perform(organization.id, "openai")
        }.not_to change { ToolEvent.where(tool_name: "openai_api").count }

        # The event is re-adopted by the new connector rather than duplicated.
        event = find_synced_event("openai-gpt-4o-2026-04-08")
        expect(event.metadata["connector_id"]).to eq(new_connector.id.to_s)
      end
    end
  end

  describe "#perform — OpenRouter provider" do
    let(:connector) do
      create(:organization_connector,
        organization: organization,
        connector_type: "openrouter",
        access_token: "or-test",
        is_active: true,
        last_sync_at: last_sync_at)
    end
    let(:last_sync_at) { nil }
    let(:sample_activity) do
      [
        {
          external_id: "openrouter:2026-04-29:endpoint-123:openai/gpt-4.1",
          model: "openai/gpt-4.1",
          tokens_in: 50,
          tokens_out: 125,
          cost_usd: 0.015,
          occurred_at: Time.zone.parse("2026-04-29 23:59:59 UTC"),
          metadata: {
            provider: "openai",
            routed_model: "openai/gpt-4.1",
            model_permaslug: "openai/gpt-4.1-2025-04-14",
            provider_name: "OpenAI",
            endpoint_id: "endpoint-123",
            requests: 5,
            reasoning_tokens: 25,
            byok_usage_inference: 0.012,
            aggregation_level: "daily_endpoint_model",
            synced_from: "activity_api",
            usage_date: "2026-04-29"
          }
        }
      ]
    end
    let(:external_id) { "openrouter:2026-04-29:endpoint-123:openai/gpt-4.1" }
    let(:provider_double) { instance_double(Oauth::OpenrouterProvider) }

    before do
      connector
      allow(Oauth::OpenrouterProvider).to receive(:new).and_return(provider_double)
      allow(provider_double).to receive(:fetch_activity).and_return(sample_activity)
    end

    it "creates a ToolEvent for each OpenRouter activity row" do
      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        expect {
          job.perform(organization.id, "openrouter")
        }.to change(ToolEvent, :count).by(1)
      end
    end

    it "maps provider, model, token counts, and API-provided cost onto the event" do
      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      event = find_synced_event(external_id)
      expect(event.tool_name).to eq("openrouter_api")
      expect(event.model).to eq("openai/gpt-4.1")
      expect(event.tokens_in).to eq(50)
      expect(event.tokens_out).to eq(125)
      expect(event.cost_usd).to eq(0.015)
      expect(event.metadata).to include(
        "provider" => "openai",
        "routed_model" => "openai/gpt-4.1",
        "provider_name" => "OpenAI",
        "endpoint_id" => "endpoint-123",
        "aggregation_level" => "daily_endpoint_model",
        "synced_from" => "activity_api"
      )
    end

    it "uses a 29-day window on initial sync (no last_sync_at)" do
      connector.update!(last_sync_at: nil)

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")

        expect(provider_double).to have_received(:fetch_activity)
          .with(start_date: 29.days.ago.to_date, end_date: Date.yesterday)
      end
    end

    it "uses a 7-day window on recurring sync (has last_sync_at)" do
      connector.update!(last_sync_at: 1.hour.ago)

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")

        expect(provider_double).to have_received(:fetch_activity)
          .with(start_date: 7.days.ago.to_date, end_date: Date.yesterday)
      end
    end

    it "returns all results when provider spans multiple dates (multi-date)" do
      multi_day_activity = [
        sample_activity.first,
        sample_activity.first.merge(
          external_id: "openrouter:2026-04-28:endpoint-123:openai/gpt-4.1",
          occurred_at: Time.zone.parse("2026-04-28 23:59:59 UTC"),
          metadata: sample_activity.first[:metadata].merge(usage_date: "2026-04-28")
        )
      ]
      allow(provider_double).to receive(:fetch_activity).and_return(multi_day_activity)

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        expect {
          job.perform(organization.id, "openrouter")
        }.to change(ToolEvent, :count).by(2)
      end
    end

    it "does not create any ToolEvents when provider returns an empty array" do
      allow(provider_double).to receive(:fetch_activity).and_return([])

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        expect {
          job.perform(organization.id, "openrouter")
        }.not_to change(ToolEvent, :count)
      end
    end

    it "does not create a duplicate ToolEvent when the same job runs twice" do
      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      expect {
        travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end
      }.not_to change(ToolEvent, :count)
    end

    it "updates the existing event when the synced usage changes" do
      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      updated_activity = [
        sample_activity.first.merge(tokens_in: 75, tokens_out: 150, cost_usd: 0.025)
      ]
      allow(provider_double).to receive(:fetch_activity).and_return(updated_activity)

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      event = find_synced_event(external_id).reload
      expect(event.tokens_in).to eq(75)
      expect(event.tokens_out).to eq(150)
      expect(event.tokens_total).to eq(225)
      expect(event.cost_usd).to eq(0.025)
    end

    it "marks the connector synced after a successful run" do
      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      expect(connector.reload.status).to eq("connected")
      expect(connector.last_sync_at).to be_present
    end

    it "skips polling and does not create ToolEvents when webhook is active" do
      connector.update!(webhook_active: true)

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        expect {
          job.perform(organization.id, "openrouter")
        }.not_to change(ToolEvent, :count)
      end

      expect(provider_double).not_to have_received(:fetch_activity)
    end

    it "clears a manual-sync testing state back to connected when webhook is active (AIX-793)" do
      connector.update!(webhook_active: true)
      connector.mark_testing!

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      expect(connector.reload.status).to eq("connected")
      expect(provider_double).not_to have_received(:fetch_activity)
    end

    it "does not duplicate events that were created before BatchConnectorUpsert (lazy backfill)" do
      pre_existing = ToolEvent.create!(
        organization_id: organization.id,
        tool_name:       "openrouter_api",
        event_type:      "completion",
        model:           "openai/gpt-4.1",
        tokens_in:       50,
        tokens_out:      125,
        cost_usd:        0.015,
        occurred_at:     Time.zone.parse("2026-04-29 23:59:59 UTC"),
        metadata:        { "external_id" => external_id, "reconciled" => true },
        **ToolEvents::CanonicalColumns.for(ingest_channel: "provider_sync")
      )

      expect {
        travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end
      }.not_to change(ToolEvent, :count)

      dedup = ConnectorEventDedup.find_by(
        organization_id: organization.id,
        tool_name:       "openrouter_api",
        unique_key:      "external_id",
        unique_value:    external_id
      )
      expect(dedup).to be_present
      expect(dedup.tool_event_id).to eq(pre_existing.id)
    end

    it "stores a friendly management-key error when OpenRouter activity sync is forbidden" do
      allow(provider_double).to receive(:fetch_activity)
        .and_raise(StandardError, 'HTTP 403: {"error":{"message":"Only management keys can fetch activity for an account","code":403}}')

      travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
        job.perform(organization.id, "openrouter")
      end

      expect(connector.reload.status).to eq("error")
      expect(connector.last_error).to eq(
        "OpenRouter usage sync requires a management key. Reconnect this integration with a management key to fetch activity data."
      )
    end

    context "when per-key activity resolves an owner (AIX-830)" do
      let(:attributed_activity) do
        [
          {
            external_id: "openrouter:2026-04-29:h_alice:endpoint-123:openai/gpt-4.1",
            model: "openai/gpt-4.1",
            tokens_in: 50,
            tokens_out: 125,
            cost_usd: 0.015,
            occurred_at: Time.zone.parse("2026-04-29 23:59:59 UTC"),
            metadata: {
              provider: "openai",
              endpoint_id: "endpoint-123",
              aggregation_level: "daily_key_endpoint_model",
              synced_from: "activity_api",
              usage_date: "2026-04-29",
              openrouter_api_key_hash: "h_alice",
              email: "member@example.com"
            }
          }
        ]
      end

      before { allow(provider_double).to receive(:fetch_activity).and_return(attributed_activity) }

      it "carries metadata.email so the event is attributable, not pooled" do
        travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end

        event = find_synced_event("openrouter:2026-04-29:h_alice:endpoint-123:openai/gpt-4.1")
        expect(event.metadata["email"]).to eq("member@example.com")
        expect(event.metadata["openrouter_api_key_hash"]).to eq("h_alice")
        # The endpoint id is kept for audit but never written as a user identity.
        expect(event.metadata).not_to have_key("external_user_id")
      end

      it "binds the event to the org member owning the key (AIX-830 reopen)" do
        member = create(:user, email: "member@example.com")
        create(:organization_membership, user: member, organization: organization)

        travel_to Time.zone.parse("2026-05-20 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end

        event = find_synced_event("openrouter:2026-04-29:h_alice:endpoint-123:openai/gpt-4.1")
        expect(event.user_id).to eq(member.id)
      end

      it "reaps the pre-existing legacy aggregate event for the same day (no double count)" do
        legacy = ToolEvent.create!(
          organization_id: organization.id,
          tool_name:       "openrouter_api",
          event_type:      "completion",
          model:           "openai/gpt-4.1",
          tokens_in:       50,
          tokens_out:      125,
          cost_usd:        0.015,
          occurred_at:     Time.zone.parse("2026-04-29 23:59:59 UTC"),
          metadata:        {
            "external_id" => "openrouter:2026-04-29:endpoint-123:openai/gpt-4.1",
            "connector_id" => connector.id,
            "usage_date" => "2026-04-29",
            "aggregation_level" => "daily_endpoint_model",
            "reconciled" => true
          },
          **ToolEvents::CanonicalColumns.for(ingest_channel: "provider_sync")
        )

        travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end

        expect(ToolEvent.exists?(legacy.id)).to be(false)
        expect(find_synced_event("openrouter:2026-04-29:h_alice:endpoint-123:openai/gpt-4.1")).to be_present
      end

      def create_legacy_aggregate(cost:, tokens_in:, tokens_out:)
        ToolEvent.create!(
          organization_id: organization.id,
          tool_name:       "openrouter_api",
          event_type:      "completion",
          model:           "openai/gpt-4.1",
          tokens_in:       tokens_in,
          tokens_out:      tokens_out,
          cost_usd:        cost,
          occurred_at:     Time.zone.parse("2026-04-29 23:59:59 UTC"),
          metadata:        {
            "external_id" => "openrouter:2026-04-29:endpoint-123:openai/gpt-4.1",
            "connector_id" => connector.id,
            "usage_date" => "2026-04-29",
            "aggregation_level" => "daily_endpoint_model",
            "reconciled" => true
          },
          **ToolEvents::CanonicalColumns.for(ingest_channel: "provider_sync")
        )
      end

      it "keeps the spend of deleted or unlisted keys as a remainder on the legacy aggregate" do
        legacy = create_legacy_aggregate(cost: 0.05, tokens_in: 200, tokens_out: 500)

        2.times do
          travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
            job.perform(organization.id, "openrouter")
          end
        end

        legacy.reload
        expect(legacy.cost_usd.to_d).to eq(BigDecimal("0.035"))
        expect(legacy.tokens_in).to eq(140)
        expect(legacy.tokens_out).to eq(350)
        expect(legacy.metadata["legacy_remainder"]).to be(true)
        total = ToolEvent.where(tool_name: "openrouter_api").sum(:cost_usd)
        expect(total.to_d).to eq(BigDecimal("0.05"))
      end

      it "keeps the legacy aggregate when the per-key upsert fails" do
        legacy = create_legacy_aggregate(cost: 0.015, tokens_in: 50, tokens_out: 125)
        allow(ToolEvents::BatchConnectorUpsert).to receive(:call).and_raise(StandardError, "boom")

        travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end

        expect(ToolEvent.exists?(legacy.id)).to be(true)
        expect(legacy.reload.cost_usd.to_d).to eq(BigDecimal("0.015"))
        expect(find_synced_event("openrouter:2026-04-29:h_alice:endpoint-123:openai/gpt-4.1")).to be_nil
      end

      it "never reaps a legacy event that was already attributed to a user" do
        member = create(:user)
        attributed_legacy = ToolEvent.create!(
          organization_id: organization.id,
          user_id:         member.id,
          tool_name:       "openrouter_api",
          event_type:      "completion",
          model:           "openai/gpt-4.1",
          tokens_in:       50,
          tokens_out:      125,
          cost_usd:        0.015,
          occurred_at:     Time.zone.parse("2026-04-29 23:59:59 UTC"),
          metadata:        {
            "external_id" => "openrouter:2026-04-29:endpoint-999:openai/gpt-4.1",
            "connector_id" => connector.id,
            "usage_date" => "2026-04-29",
            "reconciled" => true
          },
          **ToolEvents::CanonicalColumns.for(ingest_channel: "provider_sync")
        )

        travel_to Time.zone.parse("2026-04-30 12:00:00 UTC") do
          job.perform(organization.id, "openrouter")
        end

        expect(ToolEvent.exists?(attributed_legacy.id)).to be(true)
      end
    end
  end

  describe "#perform — Gemini provider" do
    let(:connector) do
      create(:organization_connector,
        organization: organization,
        connector_type: "gemini",
        access_token: "AIza-test123",
        is_active: true)
    end
    before { connector }

    it "creates no ToolEvents" do
      expect {
        job.perform(organization.id, "gemini")
      }.not_to change(ToolEvent, :count)
    end

    it "marks the connector synced after a successful run" do
      job.perform(organization.id, "gemini")

      connector.reload
      expect(connector.status).to eq("connected")
      expect(connector.last_sync_at).to be_present
    end

    it "does not create any ToolEvents when the Gemini connector is inactive" do
      connector.update!(is_active: false)

      expect {
        job.perform(organization.id, "gemini")
      }.not_to change(ToolEvent, :count)
    end

    it "does not update connector status when connector is inactive" do
      connector.update!(is_active: false)
      previous_status = connector.status
      previous_sync_at = connector.last_sync_at

      job.perform(organization.id, "gemini")

      connector.reload
      expect(connector.status).to eq(previous_status)
      expect(connector.last_sync_at).to eq(previous_sync_at)
    end

    it "logs via GeminiProvider that there is no usage API" do
      allow(Rails.logger).to receive(:info)
      job.perform(organization.id, "gemini")
      expect(Rails.logger).to have_received(:info).with(/no historical usage API/)
    end

    it "still marks the connector synced when GeminiProvider#fetch_usage returns nil" do
      job.perform(organization.id, "gemini")

      connector.reload
      expect(connector.status).to eq("connected")
      expect(connector.last_sync_at).to be_present
    end
  end

  describe "Oauth::OpenrouterProvider#fetch_activity — rate limit retry" do
    let(:connector) do
      create(:organization_connector,
        organization: organization,
        connector_type: "openrouter",
        access_token: "or-test",
        is_active: true,
        last_sync_at: nil)
    end
    let(:provider) { Oauth::OpenrouterProvider.new(connector) }
    let(:faraday_conn) { instance_double(Faraday::Connection) }

    before do
      stub_const("Oauth::OpenrouterProvider::BASE_RETRY_DELAY", 0)
      allow(provider).to receive(:http_client).and_return(faraday_conn)
      # Isolate the retry/aggregate path from the AIX-830 keys lookup.
      allow(provider).to receive(:api_key_owner_map).and_return({})
    end

    it "retries on 429 and succeeds on the second attempt" do
      success_body = JSON.generate(
        "data" => [
          {
            "model" => "openai/gpt-4.1",
            "model_permaslug" => "openai/gpt-4.1-2025-04-14",
            "endpoint_id" => "ep-1",
            "provider_name" => "OpenAI",
            "usage" => 0.01,
            "byok_usage_inference" => 0.0,
            "requests" => 1,
            "prompt_tokens" => 10,
            "completion_tokens" => 20,
            "reasoning_tokens" => 0
          }
        ]
      )
      fake_429 = instance_double(Faraday::Response, status: 429, success?: false, body: "rate limited")
      fake_200 = instance_double(Faraday::Response, status: 200, success?: true, body: success_body)

      call_count = 0
      allow(faraday_conn).to receive(:get) do
        call_count += 1
        call_count == 1 ? fake_429 : fake_200
      end

      results = provider.fetch_activity(start_date: Date.parse("2026-04-29"), end_date: Date.parse("2026-04-29"))

      expect(results.size).to eq(1)
      expect(results.first[:model]).to eq("openai/gpt-4.1")
      expect(call_count).to eq(2)
    end

    it "raises after exhausting MAX_RETRIES on persistent 429" do
      fake_429 = instance_double(Faraday::Response, status: 429, success?: false, body: "rate limited")
      allow(faraday_conn).to receive(:get).and_return(fake_429)

      expect {
        provider.fetch_activity(start_date: Date.parse("2026-04-29"), end_date: Date.parse("2026-04-29"))
      }.to raise_error(RuntimeError, /HTTP 429/)
    end
  end

  # R1 (AIX-347): Two openrouter connectors in one org — both must be reconciled.
  # Note: usage events share tool_name="openrouter_api" namespace; per-connector dedup
  # requires a separate ticket (see story risks R1).
  describe "#perform — multiple openrouter connectors per org" do
    let(:connector_a) do
      create(:organization_connector, organization: organization, connector_type: "openrouter", is_active: true)
    end
    let(:connector_b) do
      create(:organization_connector, organization: organization, connector_type: "openrouter", is_active: true)
    end
    let(:usage_a) do
      [ { external_id: "or-a-1", model: "gpt-4o", tokens_in: 100, tokens_out: 50, cost_usd: 0.001, occurred_at: 1.day.ago } ]
    end
    let(:usage_b) do
      [ { external_id: "or-b-1", model: "claude-3-5-sonnet", tokens_in: 200, tokens_out: 100, cost_usd: 0.002, occurred_at: 1.day.ago } ]
    end

    before do
      connector_a
      connector_b
      allow_any_instance_of(Oauth::OpenrouterProvider).to receive(:fetch_activity) do |provider_instance|
        if provider_instance.instance_variable_get(:@connector) == connector_a
          usage_a
        else
          usage_b
        end
      end
    end

    it "reconciles both connectors (calls fetch_activity for each)" do
      allow(connector_a).to receive(:webhook_active?).and_return(false)
      allow(connector_b).to receive(:webhook_active?).and_return(false)

      provider_a = instance_double(Oauth::OpenrouterProvider, fetch_activity: usage_a)
      provider_b = instance_double(Oauth::OpenrouterProvider, fetch_activity: usage_b)

      call_count = 0
      allow(Oauth::OpenrouterProvider).to receive(:new) do
        call_count += 1
        call_count == 1 ? provider_a : provider_b
      end

      job.perform(organization.id, "openrouter")

      expect(provider_a).to have_received(:fetch_activity)
      expect(provider_b).to have_received(:fetch_activity)
    end

    it "marks both connectors synced after reconciliation" do
      job.perform(organization.id, "openrouter")

      expect(connector_a.reload.status).to eq("connected")
      expect(connector_b.reload.status).to eq("connected")
    end
  end

  describe "#perform — multiple openai connectors per org" do
    let(:connector_a) do
      create(:organization_connector, organization: organization, connector_type: "openai", is_active: true)
    end
    let(:connector_b) do
      create(:organization_connector, organization: organization, connector_type: "openai", is_active: true)
    end
    let(:usage_a) do
      [ { external_id: "oa-a-1", model: "gpt-4o", tokens_in: 100, tokens_out: 50, occurred_at: 1.day.ago } ]
    end
    let(:usage_b) do
      [ { external_id: "oa-b-1", model: "gpt-4.1-mini", tokens_in: 200, tokens_out: 100, occurred_at: 1.day.ago } ]
    end

    before do
      connector_a
      connector_b
    end

    it "reconciles both connectors (fetch_usage is called for each)" do
      provider_a = instance_double(Oauth::OpenaiProvider, fetch_usage: usage_a, fetch_costs: {})
      provider_b = instance_double(Oauth::OpenaiProvider, fetch_usage: usage_b, fetch_costs: {})
      call_count = 0

      allow(Oauth::OpenaiProvider).to receive(:new) do
        call_count += 1
        call_count == 1 ? provider_a : provider_b
      end

      job.perform(organization.id, "openai")

      expect(provider_a).to have_received(:fetch_usage)
      expect(provider_b).to have_received(:fetch_usage)
    end

    it "marks both connectors synced after reconciliation" do
      provider_a = instance_double(Oauth::OpenaiProvider, fetch_usage: usage_a, fetch_costs: {})
      provider_b = instance_double(Oauth::OpenaiProvider, fetch_usage: usage_b, fetch_costs: {})
      call_count = 0

      allow(Oauth::OpenaiProvider).to receive(:new) do
        call_count += 1
        call_count == 1 ? provider_a : provider_b
      end

      job.perform(organization.id, "openai")

      expect(connector_a.reload.status).to eq("connected")
      expect(connector_b.reload.status).to eq("connected")
    end
  end

  describe "#perform — project-level connectors (AIX-885)" do
    let(:project) { create(:project, organization: organization) }
    let(:anthropic_usage) do
      [ { external_id: "anthropic-claude-sonnet-4-6-2026-04-08", model: "claude-sonnet-4-6",
          tokens_in: 1_000, tokens_out: 500, occurred_at: 1.day.ago } ]
    end
    let(:openrouter_usage) do
      [ { external_id: "openrouter:2026-04-29:endpoint-123:openai/gpt-4.1", model: "openai/gpt-4.1",
          tokens_in: 50, tokens_out: 125, cost_usd: 0.015, occurred_at: 1.day.ago } ]
    end

    before do
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return(anthropic_usage)
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:api_key_email_map).and_return({})
      allow_any_instance_of(Oauth::OpenrouterProvider).to receive(:fetch_activity).and_return(openrouter_usage)
    end

    context "with an Anthropic connector attached only to the project" do
      let!(:connector) do
        create(:project_connector, project: project, connector_type: "anthropic",
          access_token: "sk-ant-admin-test", status: "testing")
      end

      it "creates usage events attributed to the project" do
        expect { job.perform(organization.id, "anthropic") }.to change(ToolEvent, :count).by(1)

        event = find_synced_event("anthropic-claude-sonnet-4-6-2026-04-08")
        expect(event).to have_attributes(tool_name: "anthropic_api", project_id: project.id)
        expect(event.metadata["connector_id"]).to eq(connector.id)
      end

      it "marks the project connector synced" do
        job.perform(organization.id, "anthropic")

        expect(connector.reload).to have_attributes(status: "connected", last_error: nil)
        expect(connector.last_sync_at).to be_present
      end

      it "is picked up by the scheduled all-organizations run" do
        expect { job.perform }.to change(ToolEvent, :count).by(1)
      end

      it "marks the project connector errored when the provider returns no data" do
        allow_any_instance_of(Oauth::AnthropicProvider).to receive(:fetch_usage).and_return(nil)

        job.perform(organization.id, "anthropic")

        expect(connector.reload.status).to eq("error")
        expect(connector.last_error).to include("usage sync failed")
      end

      it "moves a requested connector out of testing when the run never reaches it" do
        allow_any_instance_of(described_class).to receive(:connectors_to_sync).and_raise(StandardError, "db hiccup")

        job.perform(organization.id, "anthropic", connector.id)

        expect(connector.reload.status).to eq("error")
        expect(connector.last_error).to eq(AiUsageSyncJob::INCOMPLETE_SYNC_ERROR)
      end

      it "skips soft-disabled project connectors" do
        connector.update!(is_active: false)

        expect { job.perform(organization.id, "anthropic") }.not_to change(ToolEvent, :count)
      end
    end

    context "when the same OpenRouter usage row exists at both org and project level" do
      let!(:org_connector) do
        create(:organization_connector, organization: organization, connector_type: "openrouter",
          access_token: "or-org", is_active: true)
      end
      let!(:project_connector) do
        create(:project_connector, project: project, connector_type: "openrouter", access_token: "or-project")
      end

      # OpenRouter's external_id is date:endpoint:model with no account component, so two keys
      # produce colliding ids. The project connector must not overwrite the org connector's row.
      it "keeps a separate event per connector and attributes only the project one" do
        expect { job.perform(organization.id, "openrouter") }.to change(ToolEvent, :count).by(2)

        events = ToolEvent.where(organization_id: organization.id, tool_name: "openrouter_api")
        by_connector = events.index_by { |e| e.metadata["connector_id"] }
        expect(by_connector[project_connector.id].project_id).to eq(project.id)
        expect(by_connector[org_connector.id].project_id).to be_nil
      end

      it "is idempotent across re-syncs" do
        job.perform(organization.id, "openrouter")

        expect { job.perform(organization.id, "openrouter") }.not_to change(ToolEvent, :count)
      end
    end

    context "when narrowed to one project connector" do
      let!(:org_connector) do
        create(:organization_connector, organization: organization, connector_type: "anthropic",
          access_token: "sk-ant-admin-org", is_active: true)
      end
      let!(:connector) do
        create(:project_connector, project: project, connector_type: "anthropic", access_token: "sk-ant-admin-test")
      end

      it "syncs only that connector" do
        job.perform(organization.id, "anthropic", connector.id)

        expect(connector.reload.last_sync_at).to be_present
        expect(org_connector.reload.last_sync_at).to be_nil
      end
    end

    it "does not sync project connectors that belong to another organization" do
      other_project = create(:project, organization: create(:organization))
      other = create(:project_connector, project: other_project, connector_type: "anthropic", access_token: "sk-ant-admin-x")

      job.perform(organization.id, "anthropic")

      expect(other.reload.last_sync_at).to be_nil
    end
  end
end
