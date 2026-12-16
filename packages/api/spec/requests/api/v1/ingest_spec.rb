# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Ingest', type: :request do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let!(:tool_account) { create(:user_tool_account, organization_membership: membership, tool_name: 'cursor') }
  let(:raw_token) { tool_account.plaintext_token }

  let(:valid_payload) do
    {
      event_type: 'completion',
      model: 'claude-3-5-sonnet',
      tokens_in: 100,
      tokens_out: 50,
      cost_usd: 0.002,
      duration_ms: 1200
    }
  end

  before do
    allow(RawEventStore).to receive(:ensure_bucket_exists!).and_return(nil)
    allow(RawEventStore).to receive(:store).and_return('events/test-key.json')
    allow(Temporal::Client).to receive(:start_workflow).and_return({ workflow_id: 'test-workflow-id' })
    allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true)

    # Use a real in-memory cache so Rails.cache.increment works in specs.
    # The default test environment uses :null_store which returns nil from #increment.
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  after do
    Rails.cache = @original_cache
  end

  def ingest_post(payload: valid_payload, token: raw_token)
    headers = { 'Content-Type' => 'application/json' }
    headers['Authorization'] = "Bearer #{token}" if token
    post '/api/v1/ingest/events', params: payload.to_json, headers: headers
  end

  describe 'POST /api/v1/ingest/events' do
    context 'with a valid active token' do
      it 'returns 202 Accepted' do
        ingest_post
        expect(response).to have_http_status(:accepted)
      end

      it 'returns accepted: true in the response body' do
        ingest_post
        expect(json_data[:accepted]).to be true
      end

      it 'returns a workflowId' do
        ingest_post
        expect(json_data[:workflowId]).to be_present
      end

      it 'always uses the account tool_name regardless of payload' do
        ingest_post(payload: valid_payload.merge(tool_name: 'Edit'))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:tool_name]).to eq('cursor')
        end
      end

      it "ignores a body user_id and stores the token owner's id (FR-22)" do
        other_member = create(:user)
        create(:organization_membership, user: other_member, organization: organization)

        ingest_post(payload: valid_payload.merge(user_id: other_member.id))

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:user_id]).to eq(user.id)
        end
      end

      it 'defaults event_type to "other" when not provided' do
        ingest_post(payload: valid_payload.except(:event_type))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:event_type]).to eq('other')
        end
      end
    end

    context 'with a pending ingest setup token' do
      before do
        tool_account.update!(connection_state: 'waiting_for_connection')
      end

      it 'accepts the first event and activates the account' do
        ingest_post

        expect(response).to have_http_status(:accepted)
        expect(tool_account.reload.connection_state).to eq('active')
      end

      it 'returns accepted even when a concurrent request already activated the account' do
        # Simulate race: account is already active by the time activate_connection! fires.
        tool_account.update_column(:connection_state, 'active')

        ingest_post

        expect(response).to have_http_status(:accepted)
        expect(tool_account.reload.connection_state).to eq('active')
      end
    end

    context 'with a raw Claude Code PostToolUse hook payload' do
      let(:claude_code_post_tool_use_payload) do
        {
          session_id: 'session-abc123',
          tool_name: 'Edit',
          tool_input: { file_path: '/foo/bar.rb', old_string: 'x', new_string: 'y' },
          tool_response: { success: true }
        }
      end

      it 'maps event_type to "tool_use"' do
        ingest_post(payload: claude_code_post_tool_use_payload)
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:event_type]).to eq('tool_use')
        end
      end

      it 'stores session_id and hook_tool in metadata' do
        ingest_post(payload: claude_code_post_tool_use_payload)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          metadata = kwargs[:args][:event][:metadata]
          expect(metadata['session_id']).to eq('session-abc123')
          expect(metadata['hook_tool']).to eq('Edit')
        end
      end

      it 'always uses the account tool_name regardless of hook tool_name' do
        ingest_post(payload: claude_code_post_tool_use_payload)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:tool_name]).to eq('cursor')
        end
      end
    end

    context 'with a raw Claude Code Stop hook payload' do
      let(:claude_code_stop_payload) do
        {
          session_id: 'session-xyz789',
          stop_hook_active: false,
          usage: { input_tokens: 1500, output_tokens: 300 },
          total_cost_usd: 0.025
        }
      end

      it 'maps event_type to "chat"' do
        ingest_post(payload: claude_code_stop_payload)
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:event_type]).to eq('chat')
        end
      end

      it 'extracts tokens_in, tokens_out, and cost_usd from usage' do
        ingest_post(payload: claude_code_stop_payload)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args][:event]
          expect(event[:tokens_in]).to eq(1500)
          expect(event[:tokens_out]).to eq(300)
          expect(event[:cost_usd]).to eq(0.025)
        end
      end

      it 'stores session_id in metadata' do
        ingest_post(payload: claude_code_stop_payload)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:metadata]['session_id']).to eq('session-xyz789')
        end
      end

      context 'when usage data is absent' do
        let(:minimal_stop_payload) { { session_id: 'session-min', stop_hook_active: false } }

        it 'still maps event_type to "chat" with no token data' do
          ingest_post(payload: minimal_stop_payload)
          expect(response).to have_http_status(:accepted)
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            event = kwargs[:args][:event]
            expect(event[:event_type]).to eq('chat')
            expect(event[:tokens_in]).to be_nil
            expect(event[:tokens_out]).to be_nil
          end
        end
      end

      context 'when usage includes cache tokens (AIX-350)' do
        let(:cached_stop_payload) do
          {
            session_id: 'session-cached',
            stop_hook_active: false,
            model: 'claude-sonnet-4-6',
            usage: {
              input_tokens: 1500,
              output_tokens: 300,
              cache_read_input_tokens: 1000,
              cache_creation_input_tokens: 200
            },
            total_cost_usd: 0.025
          }
        end

        it 'excludes cache tokens from tokens_in (reports base input only)' do
          ingest_post(payload: cached_stop_payload)
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            event = kwargs[:args][:event]
            # base_input = 1500 - 1000 - 200 = 300
            expect(event[:tokens_in]).to eq(300)
            expect(event[:tokens_out]).to eq(300)
          end
        end

        it 'passes cache breakdown in metadata for accurate cost enrichment' do
          ingest_post(payload: cached_stop_payload)
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            metadata = kwargs[:args][:event][:metadata]
            expect(metadata['cache_read_tokens']).to eq(1000)
            expect(metadata['cache_write_tokens']).to eq(200)
          end
        end

        it 'extracts model from params' do
          ingest_post(payload: cached_stop_payload)
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            expect(kwargs[:args][:event][:model]).to eq('claude-sonnet-4-6')
          end
        end
      end
    end

    context 'with authentication failures' do
      it 'returns 401 when Authorization header is missing' do
        post '/api/v1/ingest/events',
             params: valid_payload.to_json,
             headers: { 'Content-Type' => 'application/json' }
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when header has no Bearer prefix' do
        post '/api/v1/ingest/events',
             params: valid_payload.to_json,
             headers: { 'Content-Type' => 'application/json', 'Authorization' => raw_token }
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when token does not start with db90_ prefix' do
        ingest_post(token: 'not_a_db90_token_abc123')
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when token hash does not match any account' do
        ingest_post(token: "db90_#{SecureRandom.hex(32)}")
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when account is inactive after it has already been used' do
        create(
          :tool_event,
          organization: organization,
          user: user,
          tool_name: tool_account.tool_name,
          event_type: 'completion'
        )
        tool_account.update!(connection_state: 'inactive')
        ingest_post
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when a JWT token is used instead of an ingest token' do
        ingest_post(token: "test-token-for-#{user.id}")
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when organization is deleted' do
        organization.destroy!
        tool_account_without_org = UserToolAccount.find_by(id: tool_account.id)
        # After org deletion the association is gone; token lookup still finds record
        # but authenticate_by_token! checks organization.present?
        ingest_post
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when the organization has been deactivated' do
        organization.update!(is_active: false)
        ingest_post
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context 'when Temporal workflow fails' do
      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'Connection failed')
        # fallback_direct_insert needs tool_events association — stub it
        allow_any_instance_of(Organization).to receive_message_chain(:tool_events, :create!).and_return(
          instance_double(ToolEvent, id: SecureRandom.uuid)
        )
      end

      it 'still returns 202 via fallback direct insert' do
        ingest_post
        expect(response).to have_http_status(:accepted)
      end
    end

    context 'when raw event storage fails before Temporal starts' do
      before do
        allow(RawEventStore).to receive(:store).and_raise(StandardError, 'S3 unavailable')
      end

      it 'falls back directly without starting the workflow' do
        expect {
          ingest_post
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        expect(json_data[:fallback]).to be true
        expect(json_data[:workflowId]).to be_nil
        expect(json_data[:rawEventKey]).to be_nil
        expect(Temporal::Client).not_to have_received(:start_workflow)
      end
    end

    context 'when Temporal is not accepting workflows (backpressure)' do
      before do
        allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false)
        allow(Rails.logger).to receive(:warn).and_call_original
      end

      it 'falls back to direct insert, starts no workflow and logs the reason' do
        expect {
          ingest_post
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        expect(json_data[:fallback]).to be true
        expect(json_data[:workflowId]).to be_nil
        expect(Temporal::Client).not_to have_received(:start_workflow)
        expect(Rails.logger).to have_received(:warn).with(a_string_including('reason="temporal_not_accepting"'))
      end
    end

    context 'with full integration flow' do
      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'creates a ToolEvent with correct organization_id, user_id, and tool_name' do
        expect {
          ingest_post(payload: valid_payload)
        }.to change(ToolEvent, :count).by(1)

        event = ToolEvent.last
        expect(event.organization_id).to eq(organization.id)
        expect(event.user_id).to eq(user.id)
        expect(event.tool_name).to eq('cursor')
      end
    end

    # CUR-V08 — cursor recentCommit payload (Path B) must ingest as event_type commit
    context 'with a cursor recent_commit payload (CUR-V08)' do
      let(:cursor_commit_payload) do
        {
          event_type: 'commit',
          model: 'unknown',
          tokens_in: 507,
          tokens_out: 36,
          cost_usd: 0.171,
          occurred_at: '2026-05-27T17:45:14.899Z',
          metadata: {
            cursor_session_id: nil,
            workspace: '/tmp/globalStorage/state.vscdb',
            workspace_scope: 'global',
            cost_model: 'estimated_line_count',
            source: 'recent_commit',
            commit_hash: '1080c8e38aa694380e5e5d14c950123e6e1a2942',
            commit_message: '[AIX-235] Example commit ingest verification',
            repo_name: 'acme/demo',
            branch_name: 'feature/example',
            ai_percentage: 100,
            scannable: false,
            risk_level: 'none'
          }
        }
      end

      it 'returns 202 Accepted and passes event_type commit to Temporal' do
        ingest_post(payload: cursor_commit_payload)
        expect(response).to have_http_status(:accepted)
        expect(json_data[:accepted]).to be true
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:event_type]).to eq('commit')
          expect(kwargs[:args][:event][:metadata]['source']).to eq('recent_commit')
        end
      end

      context 'when Temporal workflow fails (fallback direct insert)' do
        before do
          allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
        end

        it 'persists ToolEvent with event_type commit and recent_commit metadata' do
          expect {
            ingest_post(payload: cursor_commit_payload)
          }.to change(ToolEvent, :count).by(1)

          event = ToolEvent.last
          expect(event.tool_name).to eq('cursor')
          expect(event.event_type).to eq('commit')
          expect(event.metadata['source']).to eq('recent_commit')
          expect(event.metadata['commit_hash']).to eq('1080c8e38aa694380e5e5d14c950123e6e1a2942')
          expect(event.metadata['repo_name']).to eq('acme/demo')
        end
      end
    end

    # AIX-260 — server-side event_type re-tagging for pre-T-02 CLIs.
    # Temporal is stubbed to fail so the request takes fallback_direct_insert →
    # ToolEvents::Upsert — a covered production path, persisting synchronously.
    context 'with a pre-T-02 chat event carrying recent_commit metadata (AIX-260)' do
      let(:legacy_chat_payload) do
        {
          event_type: 'chat',
          model: 'unknown',
          tokens_in: 507,
          tokens_out: 36,
          cost_usd: 0.171,
          metadata: {
            source: 'recent_commit',
            commit_hash: '1080c8e38aa694380e5e5d14c950123e6e1a2942',
            repo_name: 'acme/demo'
          }
        }
      end

      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'persists the event re-tagged as commit with renormalization metadata' do
        expect {
          ingest_post(payload: legacy_chat_payload)
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        event = ToolEvent.last
        expect(event.event_type).to eq('commit')
        expect(event.metadata['renormalized_from']).to eq('chat')
        expect(event.metadata['renormalized_by']).to eq('server_v1')
        expect(event.metadata['source']).to eq('recent_commit')
      end

      context 'when the renormalization flag is off' do
        before do
          stub_const('ENV', ENV.to_h.merge('DB90_EVENT_TYPE_RENORMALIZATION' => 'false'))
        end

        it 'persists the event as chat with no renormalized_* keys' do
          expect {
            ingest_post(payload: legacy_chat_payload)
          }.to change(ToolEvent, :count).by(1)

          event = ToolEvent.last
          expect(event.event_type).to eq('chat')
          expect(event.metadata).not_to have_key('renormalized_from')
          expect(event.metadata).not_to have_key('renormalized_by')
        end
      end
    end

    # AIX-519 (regression of AIX-350) — end-to-end guard on the standard
    # ingest path. A stale CLI sends cache-inflated tokens_in with the correct
    # base_input_tokens in metadata; the server must store the base value and
    # price with cache-aware rates. Temporal is stubbed to fail so the request
    # takes fallback_direct_insert → ToolEvents::Upsert and persists synchronously.
    context 'with a claude_jsonl chat event carrying cache-inflated tokens_in (AIX-519)' do
      let!(:tool_account) do
        create(:user_tool_account, organization_membership: membership, tool_name: 'claude_code')
      end
      let(:cache_inflated_payload) do
        {
          event_type: 'chat',
          model: 'claude-sonnet-5',
          tokens_in: 12_680_246, # 455 + 12_650_378 + 29_413
          tokens_out: 16_889,
          metadata: {
            session_id: 'qa-519-regression-test:1',
            claude_session_id: 'qa-519-regression-test',
            transcript_source: 'claude_jsonl',
            base_input_tokens: 455,
            cache_read_tokens: 12_650_378,
            cache_write_tokens: 29_413,
            output_tokens: 16_889
          }
        }
      end

      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'stores tokens_in == base_input_tokens and a cache-aware cost' do
        expect {
          ingest_post(payload: cache_inflated_payload)
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        event = ToolEvent.last
        expect(event.tokens_in).to eq(455)
        expect(event.tokens_total).to eq(455 + 16_889)
        expect(event.cost_usd.to_f).to be < 12.73
        expect(event.cost_source).to eq('server_estimated')
      end
    end

    context 'with cache-inflated tokens_in reported via the top-level cache token params (AIX-752)' do
      let!(:tool_account) do
        create(:user_tool_account, organization_membership: membership, tool_name: 'claude_code')
      end
      let(:top_level_cache_payload) do
        {
          event_type: 'chat',
          model: 'claude-sonnet-5',
          tokens_in: 12_680_246,
          tokens_out: 16_889,
          cache_read_tokens: 12_650_378,
          cache_write_tokens: 29_413,
          base_input_tokens: 455,
          metadata: {
            session_id: 'qa-752-top-level-test:1',
            claude_session_id: 'qa-752-top-level-test',
            transcript_source: 'claude_jsonl'
          }
        }
      end

      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'stores tokens_in == base_input_tokens, the cache columns, and a cache-aware cost' do
        expect {
          ingest_post(payload: top_level_cache_payload)
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        event = ToolEvent.last
        expect(event.tokens_in).to eq(455)
        expect(event.tokens_total).to eq(455 + 16_889)
        expect(event.cache_read_tokens).to eq(12_650_378)
        expect(event.cache_write_tokens).to eq(29_413)
        expect(event.cost_usd.to_f).to be < 12.73
        expect(event.cost_source).to eq('server_estimated')
        expect(event.metadata).not_to have_key('base_input_tokens')
      end
    end

    # AIX-261 — server-side jira_ticket extraction. Same fallback_direct_insert
    # path as the AIX-260 block above.
    context 'with a commit event carrying a ticket-bearing branch_name (AIX-261)' do
      let(:commit_payload) do
        {
          event_type: 'commit',
          model: 'unknown',
          tokens_in: 10,
          tokens_out: 5,
          cost_usd: 0.001,
          metadata: {
            source: 'recent_commit',
            commit_hash: '1080c8e38aa694380e5e5d14c950123e6e1a2942',
            branch_name: 'feature/AIX-157-foo'
          }
        }
      end

      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'persists the event with a server-extracted jira_ticket' do
        expect {
          ingest_post(payload: commit_payload)
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        event = ToolEvent.last
        expect(event.metadata['jira_ticket']).to eq('AIX-157')
        expect(event.metadata['branch_name']).to eq('feature/AIX-157-foo')
      end

      it 'enqueues PrCorrelationJob for the commit' do
        expect {
          ingest_post(payload: commit_payload)
        }.to have_enqueued_job(PrCorrelationJob)
      end

      it 'exposes the extracted jiraTicket and branch via the events detail endpoint (AC 9 end-to-end)' do
        ingest_post(payload: commit_payload)
        event = ToolEvent.last

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{event.id}",
                          user: user,
                          organization: organization

        expect(response).to have_http_status(:ok)
        expect(json_data[:jiraTicket]).to eq('AIX-157')
        expect(json_data[:branch]).to eq('feature/AIX-157-foo')
      end

      it 'strips forged pr_* metadata keys' do
        forged = commit_payload.deep_merge(
          metadata: { pr_number: 666, pr_url: 'https://evil.example' }
        )
        ingest_post(payload: forged)

        event = ToolEvent.last
        expect(event.metadata.keys).not_to include('pr_number', 'pr_url')
      end
    end

    context 'with rate limiting' do
      it 'returns 202 when under the per-minute limit' do
        OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', '3')
        2.times { ingest_post }
        ingest_post
        expect(response).to have_http_status(:accepted)
      end

      it 'returns 429 when per-minute limit is exceeded' do
        OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', '2')
        2.times { ingest_post }
        ingest_post
        expect(response).to have_http_status(:too_many_requests)
        expect(response.parsed_body.dig('code')).to eq('rate_limit_exceeded')
        expect(response.headers['Retry-After']).to eq('60')
      end

      it 'includes retry_after in the 429 body' do
        OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', '1')
        ingest_post
        ingest_post
        expect(response.parsed_body.dig('retry_after')).to eq(60)
      end

      it 'falls back to ENV default when no org setting exists' do
        allow(ENV).to receive(:fetch).and_call_original
        allow(ENV).to receive(:fetch).with("INGEST_RATE_LIMIT_DEFAULT", "1000").and_return("2")
        2.times { ingest_post }
        ingest_post
        expect(response).to have_http_status(:too_many_requests)
      end

      it 'fails open when Redis returns nil (cache unavailable)' do
        allow(Rails.cache).to receive(:increment).and_return(nil)
        ingest_post
        expect(response).to have_http_status(:accepted)
      end
    end

    context 'with monthly quota' do
      it 'returns 202 when under the monthly quota' do
        OrganizationSetting.set(organization, 'ingest_monthly_event_quota', '3')
        2.times { ingest_post }
        ingest_post
        expect(response).to have_http_status(:accepted)
      end

      it 'returns 429 with quota_exceeded when monthly quota is reached' do
        OrganizationSetting.set(organization, 'ingest_monthly_event_quota', '2')
        2.times { ingest_post }
        ingest_post
        expect(response).to have_http_status(:too_many_requests)
        expect(response.parsed_body.dig('code')).to eq('quota_exceeded')
      end

      it 'includes quota_resets_at in the quota_exceeded body' do
        OrganizationSetting.set(organization, 'ingest_monthly_event_quota', '1')
        ingest_post
        ingest_post
        body = response.parsed_body
        expect(body['quota_resets_at']).to be_present
        resets_at = Time.parse(body['quota_resets_at'])
        expect(resets_at).to be >= Time.current.end_of_month
      end

      it 'caps Retry-After at 3600 seconds' do
        OrganizationSetting.set(organization, 'ingest_monthly_event_quota', '1')
        ingest_post
        ingest_post
        expect(response.headers['Retry-After'].to_i).to be <= 3600
      end

      it 'returns 202 when no quota setting exists (unlimited)' do
        100.times { ingest_post }
        expect(response).to have_http_status(:accepted)
      end

      it 'fails open when Redis returns nil for quota check' do
        OrganizationSetting.set(organization, 'ingest_monthly_event_quota', '1')
        allow(Rails.cache).to receive(:increment).and_return(nil)
        ingest_post
        expect(response).to have_http_status(:accepted)
      end
    end

    context 'with project_id guard' do
      let!(:accessible_project) do
        create(:project, organization: organization, owner: nil)
      end
      let(:other_organization) { create(:organization) }
      let!(:other_project) do
        create(:project, organization: other_organization, owner: nil)
      end

      it 'passes project_id through when the user is an owner/member of the project' do
        create(:project_membership, project: accessible_project, user: user, role: 'member')
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:project_id]).to eq(accessible_project.id)
        end
      end

      it 'passes project_id through for an org owner (implicit project owner)' do
        membership.update!(role: 'owner')
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:project_id]).to eq(accessible_project.id)
        end
      end

      it 'rejects with 403 when the user has no Owner/Member role on the org project (AIX-503)' do
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id))
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body['code']).to eq('project_role_required')
        expect(Temporal::Client).not_to have_received(:start_workflow)
      end

      it 'rejects with 403 when the user is only a viewer on the project (AIX-503)' do
        create(:project_membership, project: accessible_project, user: user, role: 'viewer')
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id))
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body['code']).to eq('project_role_required')
      end

      it 'strips project_id from workflow payload when it belongs to a different org' do
        ingest_post(payload: valid_payload.merge(project_id: other_project.id))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:project_id]).to be_nil
        end
      end

      it 'strips malformed (non-UUID) project_id from workflow payload' do
        ingest_post(payload: valid_payload.merge(project_id: 'not-a-uuid'))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:project_id]).to be_nil
        end
      end

      it 'passes project_id through when it belongs to the token user as a personal project' do
        personal_project = create(:project, :personal, owner: user, organization: nil)
        ingest_post(payload: valid_payload.merge(project_id: personal_project.id))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:project_id]).to eq(personal_project.id)
        end
      end
    end

    # AIX-453 TASK 2 — ingest accepts and persists repository_id on the ToolEvent.
    context 'with repository_id attribution' do
      let!(:accessible_project) { create(:project, organization: organization, owner: nil) }
      let!(:repository) do
        create(:repository, :local, organization: organization, project: accessible_project,
               git_remote_url: 'https://github.com/org/ingested-repo')
      end

      before do
        create(:project_membership, project: accessible_project, user: user, role: 'member')
      end

      it 'passes repository_id through to the Temporal workflow' do
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id, repository_id: repository.id))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:repository_id]).to eq(repository.id)
        end
      end

      context 'via fallback direct insert' do
        before do
          allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
        end

        it 'persists repository_id on the ToolEvent' do
          expect {
            ingest_post(payload: valid_payload.merge(project_id: accessible_project.id, repository_id: repository.id))
          }.to change(ToolEvent, :count).by(1)

          expect(ToolEvent.last.repository_id).to eq(repository.id)
        end
      end

      it 'strips a repository_id that belongs to another organization' do
        other_repo = create(:repository, :local, git_remote_url: 'https://github.com/other/repo')
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id, repository_id: other_repo.id))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:repository_id]).to be_nil
        end
      end

      it 'strips a malformed (non-UUID) repository_id' do
        ingest_post(payload: valid_payload.merge(project_id: accessible_project.id, repository_id: 'not-a-uuid'))
        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:repository_id]).to be_nil
        end
      end
    end

    context 'when the token user is only a viewer in the organization (AIX-503)' do
      before { membership.update!(role: 'viewer') }

      it 'rejects event ingestion with 403' do
        ingest_post
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body['code']).to eq('viewer_cannot_contribute')
        expect(Temporal::Client).not_to have_received(:start_workflow)
      end
    end

    context 'with ingest_channel provenance (AIX-742)' do
      it 'sets ingest_channel to "package" on the workflow args' do
        ingest_post
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args][:event][:ingest_channel]).to eq('package')
        end
      end

      context 'when Temporal is unavailable (fallback direct insert)' do
        before do
          allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
        end

        it 'stamps metadata["ingest_channel"] = "package" on the persisted ToolEvent' do
          ingest_post
          expect(ToolEvent.last.ingest_channel).to eq('package')
        end

        it 'overwrites a client-forged metadata.ingest_channel with "package"' do
          ingest_post(payload: valid_payload.merge(metadata: { ingest_channel: 'otlp' }))
          expect(ToolEvent.last.ingest_channel).to eq('package')
        end
      end
    end
  end
end
