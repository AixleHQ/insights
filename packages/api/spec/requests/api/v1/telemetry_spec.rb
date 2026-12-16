# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Telemetry', type: :request do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: 'member') }

  describe 'POST /api/v1/organizations/:organization_id/telemetry/ingest' do
    let(:valid_params) do
      {
        tool_name: 'claude_code',
        event_type: 'chat',
        model: 'claude-3-sonnet',
        tokens_in: 100,
        tokens_out: 500,
        cost_usd: 0.05,
        duration_ms: 1500,
        occurred_at: Time.current.iso8601
      }
    end

    before do
      # Mock RawEventStore and Temporal::Client for testing
      allow(RawEventStore).to receive(:ensure_bucket_exists!).and_return(nil)
      allow(RawEventStore).to receive(:store).and_return('events/test-key.json')
      allow(Temporal::Client).to receive(:start_workflow).and_return({ workflow_id: 'test-workflow-id' })
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true)
    end

    it 'accepts and queues a telemetry event' do
      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                         user: user,
                         organization: organization,
                         params: valid_params

      expect(response).to have_http_status(:accepted)
      expect(json_data[:accepted]).to eq(true)
      expect(json_data[:workflowId]).to be_present
    end

    context 'with a body user_id (FR-22)' do
      let(:other_member) { create(:user) }

      before { create(:organization_membership, user: other_member, organization: organization) }

      [ :other_member, :outsider, :malformed, :null, :owner ].each do |kind|
        it "ignores a #{kind} body user_id and stores the token owner's id" do
          claimed = { other_member: other_member.id, outsider: SecureRandom.uuid, malformed: 'not-a-uuid',
                      null: nil, owner: user.id }[kind]

          authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                             user: user, organization: organization, params: valid_params.merge(user_id: claimed)

          expect(response).to have_http_status(:accepted)
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            expect(kwargs[:args][:event][:user_id]).to eq(user.id)
          end
        end
      end

      it 'stores the direct-insert fallback row under the token owner when Temporal is down' do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'temporal unavailable')

        expect do
          authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                             user: user, organization: organization,
                             params: valid_params.merge(user_id: other_member.id)
        end.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.user_id).to eq(user.id)
      end
    end

    context 'when the caller is an org viewer' do
      let!(:membership) { create(:organization_membership, :viewer, user: user, organization: organization) }

      it 'returns 403 (not 422) and stores nothing' do
        expect do
          authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                             user: user, organization: organization, params: valid_params
        end.not_to change(ToolEvent, :count)

        expect(response).to have_http_status(:forbidden)
        expect(Temporal::Client).not_to have_received(:start_workflow)
        expect(RawEventStore).not_to have_received(:store)
      end
    end

    it 'returns 403 for a non-member' do
      outsider = create(:user)
      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                         user: outsider, organization: organization, params: valid_params

      expect(response).to have_http_status(:forbidden)
    end

    it 'falls back to direct insert when Temporal fails' do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'Connection failed')

      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                         user: user,
                         organization: organization,
                         params: valid_params

      expect(response).to have_http_status(:accepted)
      expect(json_data[:accepted]).to eq(true)
      expect(ToolEvent.last.tool_name).to eq('claude_code')
      expect(ToolEvent.last).to have_attributes(ingest_channel: 'other', schema_version: 'v2', principal_resolution: 'native')
    end

    it 'falls back to direct insert without starting a workflow when Temporal is not accepting' do
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false)

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                           user: user,
                           organization: organization,
                           params: valid_params
      }.to change(ToolEvent, :count).by(1)

      expect(response).to have_http_status(:accepted)
      expect(json_data[:accepted]).to eq(true)
      expect(json_data[:workflowId]).to be_nil
      expect(Temporal::Client).not_to have_received(:start_workflow)
    end

    it 'falls back to direct insert instead of starting a workflow with a blank raw_key' do
      allow(RawEventStore).to receive(:store).and_raise(StandardError, 'storage down')

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                           user: user,
                           organization: organization,
                           params: valid_params
      }.to change(ToolEvent, :count).by(1)

      expect(response).to have_http_status(:accepted)
      expect(json_data[:workflowId]).to be_nil
      expect(Temporal::Client).not_to have_received(:start_workflow)
    end

    it 'returns 403 for non-members' do
      non_member = create(:user)

      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                         user: non_member,
                         organization: organization,
                         params: valid_params

      expect_forbidden
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/telemetry/batch' do
    let(:batch_params) do
      {
        events: [
          { tool_name: 'claude_code', event_type: 'chat', tokens_in: 100, tokens_out: 200 },
          { tool_name: 'cursor', event_type: 'completion', tokens_in: 50, tokens_out: 150 }
        ]
      }
    end

    before do
      allow(RawEventStore).to receive(:ensure_bucket_exists!).and_return(nil)
      allow(RawEventStore).to receive(:store).and_return('events/test-key.json')
      allow(Temporal::Client).to receive(:start_workflow).and_return({ workflow_id: 'test-workflow-id' })
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true)
    end

    it 'stores every batch event under the token owner, ignoring body user_ids (FR-22)' do
      other_member = create(:user)
      create(:organization_membership, user: other_member, organization: organization)
      events = [
        { tool_name: 'claude_code', event_type: 'chat', user_id: other_member.id },
        { tool_name: 'claude_code', event_type: 'chat' }
      ]
      user_ids = []
      allow(Temporal::Client).to receive(:start_workflow) do |_workflow, **kwargs|
        user_ids << kwargs[:args][:event][:user_id]
        { workflow_id: 'wf' }
      end

      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                         user: user, organization: organization, params: { events: events }

      expect(response).to have_http_status(:accepted)
      expect(json_data[:accepted]).to eq(2)
      expect(user_ids).to eq([ user.id, user.id ])
    end

    it 'accepts a batch of events' do
      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                         user: user,
                         organization: organization,
                         params: batch_params

      expect(response).to have_http_status(:accepted)
      expect(json_data[:total]).to eq(2)
      expect(json_data[:accepted]).to eq(2)
    end

    it 'sends every event to direct insert when Temporal is not accepting, still returning 202 with accepted == total' do
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false)

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                           user: user,
                           organization: organization,
                           params: batch_params
      }.to change(ToolEvent, :count).by(2)

      expect(response).to have_http_status(:accepted)
      expect(json_data[:total]).to eq(2)
      expect(json_data[:accepted]).to eq(2)
      expect(json_data[:failed]).to eq(0)
      expect(Temporal::Client).not_to have_received(:start_workflow)
    end

    it 'falls back for events with a blank raw_key without starting workflows' do
      allow(RawEventStore).to receive(:store).and_raise(StandardError, 'storage down')

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                           user: user,
                           organization: organization,
                           params: batch_params
      }.to change(ToolEvent, :count).by(2)

      expect(json_data[:accepted]).to eq(2)
      expect(Temporal::Client).not_to have_received(:start_workflow)
    end

    it 'returns bad request when no events provided' do
      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                         user: user,
                         organization: organization,
                         params: { events: [] }

      expect_bad_request
    end

    context 'when the caller is an org viewer' do
      let!(:membership) { create(:organization_membership, :viewer, user: user, organization: organization) }

      it 'returns 403 for a valid batch and starts no workflow' do
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                           user: user, organization: organization, params: batch_params

        expect(response).to have_http_status(:forbidden)
        expect(Temporal::Client).not_to have_received(:start_workflow)
      end

      it 'returns 403, not 400, for an empty events array' do
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                           user: user, organization: organization, params: { events: [] }

        expect(response).to have_http_status(:forbidden)
      end

      it 'returns 403, not 400, for an oversized events array' do
        stub_const('ENV', ENV.to_hash.merge('TELEMETRY_MAX_BATCH_SIZE' => '1'))
        authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                           user: user, organization: organization, params: batch_params

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  # AIX-370 (OWASP A09-1). Both assertions matter together: the client must not
  # receive the exception text, and the server log must still retain it. Asserting
  # only the first would pass just as well if the detail were silently discarded.
  describe 'exception text is never echoed to the client' do
    let(:sensitive_message) do
      'PG::UniqueViolation: duplicate key value violates constraint on internal_audit_log_9f8a'
    end

    before do
      allow(RawEventStore).to receive(:ensure_bucket_exists!).and_return(nil)
      allow(RawEventStore).to receive(:store).and_return('events/test-key.json')
      # Force the Temporal path to fall back, then make the direct insert blow up —
      # fallback_direct_insert is the one call in #ingest with no rescue of its own.
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true)
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'temporal unavailable')
      allow_any_instance_of(Organization).to receive(:tool_events).and_raise(StandardError, sensitive_message)
    end

    it 'keeps ingest failure detail in the log and out of the response' do
      logged = []
      allow(Rails.logger).to receive(:error) { |message| logged << message }

      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/ingest",
                         user: user,
                         organization: organization,
                         params: { tool_name: 'claude_code', event_type: 'chat', tokens_in: 1, tokens_out: 1 }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response).to eq({ error: 'Processing failed' })
      expect(response.body).not_to include(sensitive_message)

      expect(logged.find { |m| m.include?('[Telemetry] Ingest failed') }).to include(sensitive_message)
    end

    it 'keeps per-event batch failure detail in the log and out of the response' do
      logged = []
      allow(Rails.logger).to receive(:error) { |message| logged << message }

      authenticated_post "/api/v1/organizations/#{organization.id}/telemetry/batch",
                         user: user,
                         organization: organization,
                         params: { events: [ { tool_name: 'claude_code', event_type: 'chat' } ] }

      expect(response).to have_http_status(:accepted)
      expect(json_data[:failed]).to eq(1)
      expect(json_data[:results].first[:error]).to eq('Processing failed')
      expect(response.body).not_to include(sensitive_message)

      expect(logged.find { |m| m.include?('[Telemetry] Batch event') }).to include(sensitive_message)
    end
  end
end
