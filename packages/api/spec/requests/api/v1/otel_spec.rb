# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Otel', type: :request do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let!(:otel_connector) { create(:organization_connector, :otel, organization: organization) }
  let(:raw_token) { otel_connector.plaintext_token }

  def otlp_log_record(event_name: 'api_request', attributes: {}, time_unix_nano: nil)
    {
      'timeUnixNano' => time_unix_nano || (Time.current.to_f * 1_000_000_000).to_i.to_s,
      'attributes' => { 'event.name' => event_name }.merge(attributes).map do |key, value|
        { 'key' => key, 'value' => { 'stringValue' => value.to_s } }
      end
    }
  end

  def otlp_logs_payload(records: [ otlp_log_record ], resource_attributes: nil)
    resource_log = { 'scopeLogs' => [ { 'logRecords' => records } ] }
    if resource_attributes
      resource_log['resource'] = {
        'attributes' => resource_attributes.map { |k, v| { 'key' => k, 'value' => { 'stringValue' => v.to_s } } }
      }
    end
    { 'resourceLogs' => [ resource_log ] }
  end

  def otel_post(action: :logs, body: otlp_logs_payload, token: raw_token,
                project_id_header: nil, user_id_header: user.id, git_remote_header: nil)
    headers = { 'Content-Type' => 'application/json' }
    headers['Authorization'] = "Bearer #{token}" if token
    headers['X-Aixle-Insights-Project-Id'] = project_id_header.to_s if project_id_header
    headers['X-Aixle-Insights-User-Id'] = user_id_header.to_s unless user_id_header == :none
    headers['X-Aixle-Insights-Git-Remote'] = git_remote_header.to_s if git_remote_header
    post "/api/v1/otel/#{action}", params: body.to_json, headers: headers
  end

  before do
    allow(RawEventStore).to receive(:ensure_bucket_exists!).and_return(nil)
    allow(RawEventStore).to receive(:store).and_return('events/test-key.json')
    allow(Temporal::Client).to receive(:start_workflow).and_return({ workflow_id: 'test-workflow-id' })
    allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true)

    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  after do
    Rails.cache = @original_cache
  end

  describe 'POST /api/v1/otel/logs' do
    context 'with authentication failures' do
      it 'returns 401 when Authorization header is missing' do
        otel_post(token: nil)
        expect(response).to have_http_status(:unauthorized)
      end

      it 'returns 401 when token hash does not match any account' do
        otel_post(token: "db90_#{SecureRandom.hex(32)}")
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context 'when the identified user is an org viewer (FR-23)' do
      let(:member_user) { create(:user) }
      let(:logged) { [] }

      before do
        membership.update!(role: 'viewer')
        create(:organization_membership, user: member_user, organization: organization, role: 'member')
        allow(Rails.logger).to receive(:info) { |message| logged << message }
      end

      def stored_user_id
        id = :unset
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          id = kwargs[:args]['event']['user_id']
        end
        id
      end

      it 'accepts the event (no 403) and stores it unattributed for a header claim' do
        otel_post
        expect(response).to have_http_status(:accepted)
        expect(stored_user_id).to be_nil
        expect(logged.join).to match(/event=user_unresolved reason=viewer/)
      end

      it 'stores it unattributed for a resource-attribute claim with no header' do
        otel_post(user_id_header: :none, body: otlp_logs_payload(resource_attributes: { 'user_id' => user.id }))
        expect(response).to have_http_status(:accepted)
        expect(stored_user_id).to be_nil
      end

      it 'does not fall through to the attribute when the header names a viewer' do
        otel_post(body: otlp_logs_payload(resource_attributes: { 'user_id' => member_user.id }))
        expect(response).to have_http_status(:accepted)
        expect(stored_user_id).to be_nil
      end

      it 'keeps the marker org project and stores user_id nil' do
        project = create(:project, organization: organization)

        otel_post(project_id_header: project.id)

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to eq(project.id)
          expect(event['user_id']).to be_nil
        end
      end

      it 'stores a viewer event in the org project a git remote resolves to, with user_id nil' do
        remote_url = 'https://github.com/org/viewer-linked-repo'
        remote_project = create(:project, organization: organization)
        linked_repository = create(:repository, :local, organization: organization, project: remote_project,
                                   git_remote_url: remote_url)

        otel_post(git_remote_header: remote_url)

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to eq(remote_project.id)
          expect(event['repository_id']).to eq(linked_repository.id)
          expect(event['user_id']).to be_nil
        end
      end

      it 'strips a marker naming the viewer\'s personal project (no ingest user to widen access)' do
        personal = create(:project, :personal, owner: user)

        otel_post(project_id_header: personal.id)

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to be_nil
          expect(event['user_id']).to be_nil
        end
      end

      it 'still attributes an org member claim (control)' do
        otel_post(user_id_header: member_user.id)
        expect(stored_user_id).to eq(member_user.id)
      end
    end

    context 'when the identified user is an org member who is only a project viewer' do
      it 'stores the event under their own id (unchanged)' do
        project = create(:project, organization: organization)
        create(:project_membership, project: project, user: user, role: 'viewer')

        otel_post(project_id_header: project.id)

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args]['event']['user_id']).to eq(user.id)
        end
      end
    end

    context 'when Temporal is not accepting workflows (backpressure)' do
      before { allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false) }

      it 'falls back to direct insert and starts no workflow' do
        expect {
          otel_post
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).not_to have_received(:start_workflow)
      end
    end

    context 'with a valid active ingest token' do
      it 'returns 202 Accepted' do
        otel_post
        expect(response).to have_http_status(:accepted)
      end

      it 'returns accepted: true and the record count' do
        otel_post(body: otlp_logs_payload(records: [ otlp_log_record, otlp_log_record ]))
        expect(json_data[:accepted]).to be true
        expect(json_data[:count]).to eq(2)
      end

      it 'resolves organization_id, user_id, and tool_name from the ingest token, never hardcoded' do
        otel_post
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['organization_id']).to eq(organization.id)
          expect(event['user_id']).to eq(user.id)
          expect(event['tool_name']).to eq('claude_code')
        end
      end

      it 'records the connector as synced on ingest' do
        expect(otel_connector.last_sync_at).to be_nil

        otel_post

        expect(response).to have_http_status(:accepted)
        expect(otel_connector.reload.last_sync_at).to be_present
        expect(otel_connector.status).to eq('connected')
      end

      it 'clears a previous error on the connector once data flows again' do
        otel_connector.mark_error!('stale credentials')

        otel_post

        expect(otel_connector.reload.last_error).to be_nil
        expect(otel_connector.status).to eq('connected')
      end

      it 'throttles the sync write to one per minute rather than one per batch' do
        otel_post
        first_sync = otel_connector.reload.last_sync_at

        travel_to(30.seconds.from_now) { otel_post }
        expect(otel_connector.reload.last_sync_at).to eq(first_sync)

        travel_to(2.minutes.from_now) { otel_post }
        expect(otel_connector.reload.last_sync_at).to be > first_sync
      end
    end

    describe 'rejected ingest tracking (AIX-840)' do
      let(:memory_cache) { ActiveSupport::Cache::MemoryStore.new }

      before do
        allow(Rails).to receive(:cache).and_return(memory_cache)
        allow(Rollbar).to receive(:warning)
      end

      it 'attributes a rotated token to its connector and records the rejection' do
        old_token = otel_connector.plaintext_token
        otel_connector.rotate_ingest_token!

        otel_post(token: old_token)

        expect(response).to have_http_status(:unauthorized)
        config = otel_connector.reload.config
        expect(config['last_reject_reason']).to eq('rotated_token')
        expect(config['rejected_count']).to eq(1)
        expect(config['last_rejected_at']).to be_present
      end

      it 'attributes the token of a disconnected connector' do
        otel_connector.mark_disconnected!

        otel_post

        expect(response).to have_http_status(:unauthorized)
        expect(otel_connector.reload.config['last_reject_reason']).to eq('connector_disconnected')
      end

      it 'throttles the write to one per minute and folds in skipped attempts' do
        old_token = otel_connector.plaintext_token
        otel_connector.rotate_ingest_token!

        3.times { otel_post(token: old_token) }
        expect(otel_connector.reload.config['rejected_count']).to eq(1)

        travel_to(2.minutes.from_now) { otel_post(token: old_token) }
        expect(otel_connector.reload.config['rejected_count']).to eq(4)
      end

      it 'alerts once per hour on a token that was never issued, without logging it' do
        bogus = "aixle_otel_#{'0' * 64}"

        2.times { otel_post(token: bogus) }

        expect(response).to have_http_status(:unauthorized)
        expect(Rollbar).to have_received(:warning).once
        expect(otel_connector.reload.config).not_to have_key('last_rejected_at')
      end

      it 'records a 429 against the connector' do
        OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', 0)

        otel_post

        expect(response).to have_http_status(:too_many_requests)
        expect(otel_connector.reload.config['last_reject_reason']).to eq('rate_limited')
      end
    end

    context 'with full integration flow (Temporal unavailable, fallback direct insert)' do
      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'creates a ToolEvent with correct organization_id, user_id, and tool_name' do
        expect { otel_post }.to change(ToolEvent, :count).by(1)

        event = ToolEvent.last
        expect(event.organization_id).to eq(organization.id)
        expect(event.user_id).to eq(user.id)
        expect(event.tool_name).to eq('claude_code')
      end

      it 'reports a dropped event to Rollbar when the direct insert is invalid' do
        allow(ToolEvents::Upsert).to receive(:call).and_raise(ActiveRecord::RecordInvalid.new(ToolEvent.new))
        allow(Rollbar).to receive(:error)

        otel_post

        expect(response).to have_http_status(:accepted)
        expect(Rollbar).to have_received(:error)
          .with(instance_of(ActiveRecord::RecordInvalid), hash_including(component: 'otel', stage: 'direct_insert'))
      end

      it 'never leaks the raw exception message into the response body' do
        allow(Temporal::Client).to receive(:start_workflow)
          .and_raise(StandardError, 'super-secret-internal-detail')
        otel_post
        expect(response.body).not_to include('super-secret-internal-detail')
      end
    end

    context 'with rate limiting' do
      it 'counts each logRecord in the batch against the per-minute limit, not the request' do
        OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', '3')
        otel_post(body: otlp_logs_payload(records: [ otlp_log_record, otlp_log_record, otlp_log_record ]))
        expect(response).to have_http_status(:accepted)

        otel_post(body: otlp_logs_payload(records: [ otlp_log_record ]))
        expect(response).to have_http_status(:too_many_requests)
        expect(response.parsed_body['code']).to eq('rate_limit_exceeded')
      end

      it 'returns 202 when a batch stays under the per-minute limit' do
        OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', '10')
        otel_post(body: otlp_logs_payload(records: [ otlp_log_record, otlp_log_record ]))
        expect(response).to have_http_status(:accepted)
      end

      it 'fails open when Redis returns nil (cache unavailable)' do
        allow(Rails.cache).to receive(:increment).and_return(nil)
        otel_post
        expect(response).to have_http_status(:accepted)
      end
    end

    context 'with monthly quota' do
      it 'counts each logRecord in the batch against the monthly quota, not the request' do
        OrganizationSetting.set(organization, 'ingest_monthly_event_quota', '2')
        otel_post(body: otlp_logs_payload(records: [ otlp_log_record, otlp_log_record ]))
        expect(response).to have_http_status(:accepted)

        otel_post(body: otlp_logs_payload(records: [ otlp_log_record ]))
        expect(response).to have_http_status(:too_many_requests)
        expect(response.parsed_body['code']).to eq('quota_exceeded')
      end
    end
  end

  describe 'org opt-in gate: the connector token is the opt-in (AIX-788)' do
    context 'when the connector has been deleted' do
      before { otel_connector.destroy! }

      it 'rejects logs with 401 and persists nothing' do
        expect { otel_post }.not_to change(ToolEvent, :count)
        expect(response).to have_http_status(:unauthorized)
      end

      it 'rejects metrics with the same 401' do
        otel_post(action: :metrics, body: { 'resourceMetrics' => [] })
        expect(response).to have_http_status(:unauthorized)
      end

      it 'rejects traces with the same 401' do
        otel_post(action: :traces, body: { 'resourceSpans' => [] })
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context 'when the otel connector is disconnected' do
      before { otel_connector.update!(status: 'disconnected') }

      it 'rejects logs with 401 and never counts them against the rate limit' do
        otel_post
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context 'when the organization has been deactivated' do
      before { organization.update!(is_active: false) }

      it 'rejects logs with 401 even though the connector is live' do
        otel_post
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context 'when the token was rotated' do
      it 'rejects the superseded token and accepts the new one' do
        superseded = otel_connector.plaintext_token
        otel_connector.rotate_ingest_token!

        otel_post(token: superseded)
        expect(response).to have_http_status(:unauthorized)

        otel_post(token: otel_connector.plaintext_token)
        expect(response).to have_http_status(:accepted)
      end
    end

    context 'when the otel connector is active' do
      it 'accepts logs normally' do
        otel_post
        expect(response).to have_http_status(:accepted)
      end

      it 'never accepts another organization\'s connector token for this org\'s data' do
        other_org = create(:organization)
        other_connector = create(:organization_connector, :otel, organization: other_org)

        otel_post(token: other_connector.plaintext_token)

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args]['event']['organization_id']).to eq(other_org.id)
        end
      end
    end
  end

  describe 'per-request user attribution (AIX-788)' do
    before { allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow') }

    def resource_payload(attributes)
      otlp_logs_payload(resource_attributes: attributes)
    end

    it 'attributes the event to the user named in X-Aixle-Insights-User-Id' do
      otel_post
      event = ToolEvent.last
      expect(event.tool_name).to eq('claude_code')
      expect(event.event_type).to eq('api_request')
      expect(event.ingest_channel).to eq('otlp')
      expect(event.user_id).to eq(user.id)
    end

    it 'falls back to a user_id resource attribute — the Claude Code path, which cannot set headers' do
      otel_post(user_id_header: :none, body: resource_payload('user_id' => user.id))

      expect(ToolEvent.last.user_id).to eq(user.id)
    end

    it 'prefers the header when both are present' do
      other = create(:user)
      create(:organization_membership, user: other, organization: organization)

      otel_post(user_id_header: user.id, body: resource_payload('user_id' => other.id))

      expect(ToolEvent.last.user_id).to eq(user.id)
    end

    it 'never carries the routing attribute through into metadata' do
      otel_post(user_id_header: :none, body: resource_payload('user_id' => user.id))

      expect(ToolEvent.last.metadata).not_to have_key('user_id')
    end

    context 'when the caller cannot be identified' do
      it 'accepts the event unattributed rather than dropping it' do
        expect { otel_post(user_id_header: :none) }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        event = ToolEvent.last
        expect(event.user_id).to be_nil
        expect(event.organization_id).to eq(organization.id)
      end

      it 'accepts and logs a malformed user id' do
        allow(Rails.logger).to receive(:info)

        otel_post(user_id_header: 'not-a-uuid')

        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.user_id).to be_nil
        expect(Rails.logger).to have_received(:info).with(/event=user_unresolved reason=malformed/)
      end

      it 'refuses to attribute to a user outside the connector\'s organization' do
        allow(Rails.logger).to receive(:info)
        outsider = create(:user)
        create(:organization_membership, user: outsider, organization: create(:organization))

        otel_post(user_id_header: outsider.id)

        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.user_id).to be_nil
        expect(Rails.logger).to have_received(:info).with(/event=user_unresolved reason=not_a_member/)
      end

      it 'accepts an org project id — the token already proves org membership' do
        project = create(:project, organization: organization)

        otel_post(user_id_header: :none, project_id_header: project.id)

        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.project_id).to eq(project.id)
      end

      it 'strips a personal project id — it belongs to somebody, and we do not know who' do
        project = create(:project, :personal, owner: user)

        otel_post(user_id_header: :none, project_id_header: project.id)

        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.project_id).to be_nil
      end
    end
  end

  describe 'default handler for an unrecognised OTLP producer (AIX-773)' do
    def hooks_payload
      otlp_logs_payload(
        records: [ otlp_log_record(event_name: 'opentelemetry_hooks.turn', attributes: { 'gen_ai.request.model' => 'gpt-5-codex' }) ],
        resource_attributes: { 'service.name' => 'opentelemetry-hooks' }
      )
    end

    context 'via the fallback_direct_insert path (Temporal unavailable)' do
      before { allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow') }

      it 'persists a custom event tagged with the producer it could not identify' do
        expect { otel_post(body: hooks_payload) }.to change(ToolEvent, :count).by(1)
        expect(response).to have_http_status(:accepted)

        event = ToolEvent.last
        expect(event.tool_name).to eq('custom')
        expect(event.event_type).to eq('other')
        expect(event.model).to eq('gpt-5-codex')
        expect(event.metadata['otel_unrecognised']).to be(true)
        expect(event.metadata['otel_service_name']).to eq('opentelemetry-hooks')
        expect(event.metadata['otel_event_name']).to eq('opentelemetry_hooks.turn')
      end
    end

    it 'reports the unrecognised count alongside the accepted count' do
      otel_post(body: otlp_logs_payload(
        records: [ otlp_log_record(event_name: 'api_request'), otlp_log_record(event_name: 'windsurf.turn_completed') ]
      ))

      expect(response).to have_http_status(:accepted)
      expect(json_data[:count]).to eq(2)
      expect(json_data[:unrecognised]).to eq(1)
    end

    it 'reports zero unrecognised when every record is attributed' do
      otel_post
      expect(json_data[:unrecognised]).to eq(0)
    end

    it 'still writes an unrecognised record to RawEventStore so a builder can be back-filled later' do
      otel_post(body: hooks_payload)
      expect(RawEventStore).to have_received(:store)
    end

    it 'emits one structured log line and one Rollbar occurrence per batch, tagged with service.name' do
      allow(Rails.logger).to receive(:info)
      allow(Rollbar).to receive(:info)

      otel_post(body: hooks_payload)

      expect(Rails.logger).to have_received(:info)
        .with(a_string_including('event=otel.unrecognised_tool', 'service_names=["opentelemetry-hooks"]')).once
      expect(Rollbar).to have_received(:info)
        .with('OTLP records from an unrecognised tool',
              hash_including(count: 1, organization_id: organization.id)).once
    end

    it 'stays quiet when nothing in the batch was unrecognised' do
      allow(Rollbar).to receive(:info)
      otel_post
      expect(Rollbar).not_to have_received(:info)
    end

    def resource_log(service_name, event_name)
      {
        'resource' => { 'attributes' => [ { 'key' => 'service.name',
                                            'value' => { 'stringValue' => service_name } } ] },
        'scopeLogs' => [ { 'logRecords' => [ otlp_log_record(event_name: event_name) ] } ]
      }
    end

    it 'reports only the unrecognised producer in a mixed batch, never a supported one' do
      allow(Rollbar).to receive(:info)

      otel_post(body: { 'resourceLogs' => [ resource_log('claude-code', 'api_request'),
                                            resource_log('windsurf', 'windsurf.turn_completed') ] })

      expect(json_data[:count]).to eq(2)
      expect(json_data[:unrecognised]).to eq(1)
      expect(Rollbar).to have_received(:info)
        .with(anything, hash_including(service_names: [ 'windsurf' ], count: 1, batch_size: 2))
    end
  end

  describe 'Cursor stop-hook OTLP ingest end-to-end (AIX-753)' do
    def cursor_stop_log_record(input_tokens: 60_602, output_tokens: 258, cache_read_tokens: 29_440,
                                cache_write_tokens: 0)
      string_attrs = { 'event.name' => 'cursor_stop', 'gen_ai.request.model' => 'grok-4.5' }
      int_attrs = {
        'input_tokens' => input_tokens, 'output_tokens' => output_tokens,
        'cursor.cache_read_tokens' => cache_read_tokens, 'cursor.cache_write_tokens' => cache_write_tokens
      }
      {
        'timeUnixNano' => (Time.current.to_f * 1_000_000_000).to_i.to_s,
        'attributes' =>
          string_attrs.map { |k, v| { 'key' => k, 'value' => { 'stringValue' => v } } } +
          int_attrs.map { |k, v| { 'key' => k, 'value' => { 'intValue' => v } } }
      }
    end

    context 'via the fallback_direct_insert path (Temporal unavailable)' do
      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'persists a ToolEvent with real tokens, a server-computed cost_usd, and cache tokens' do
        expect { otel_post(body: otlp_logs_payload(records: [ cursor_stop_log_record ])) }
          .to change(ToolEvent, :count).by(1)
        expect(response).to have_http_status(:accepted)

        event = ToolEvent.last
        expect(event.organization_id).to eq(organization.id)
        expect(event.user_id).to eq(user.id)
        expect(event.tool_name).to eq('cursor')
        expect(event.event_type).to eq('api_request')
        expect(event.model).to eq('grok-4.5')
        expect(event.tokens_in).to eq(60_602)
        expect(event.tokens_out).to eq(258)
        expect(event.cache_read_tokens).to eq(29_440)
        expect(event.cache_write_tokens).to eq(0)
        expect(event.ingest_channel).to eq('otlp')
        expect(event.cost_usd).to be > 0
        expect(event.cost_source).to eq('server_estimated')
      end
    end
  end

  describe 'personal otel ingest token: Claude Code recognised by its own event names (AIX-773)' do
    it 'builds event params with tool_name claude_code, not otel' do
      otel_post
      expect(response).to have_http_status(:accepted)
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['tool_name']).to eq('claude_code')
      end
    end

    it 'recognises Claude Code by its resource service.name even for an unmapped event.name' do
      otel_post(body: otlp_logs_payload(records: [ otlp_log_record(event_name: 'brand_new_event') ],
                                        resource_attributes: { 'service.name' => 'claude-code' }))
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['tool_name']).to eq('claude_code')
      end
      expect(json_data[:unrecognised]).to eq(0)
    end

    it 'no longer stamps an unrecognised payload as claude_code just because nothing else matched' do
      otel_post(body: otlp_logs_payload(records: [ otlp_log_record(event_name: 'windsurf.turn_completed') ]))
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['tool_name']).to eq('custom')
      end
    end
  end

  describe 'Codex CLI OTLP ingest end-to-end (AIX-774)' do
    let(:codex_fixture) do
      JSON.parse(Rails.root.join('spec/fixtures/otel/codex-otlp-logs.json').read)
    end

    def codex_record(event_name)
      records = codex_fixture.dig('resourceLogs', 0, 'scopeLogs', 0, 'logRecords')
      records.find do |record|
        record['attributes'].any? { |a| a['key'] == 'event.name' && a.dig('value', 'stringValue') == event_name }
      end
    end

    def codex_payload(event_name, with_resource: true)
      resource = codex_fixture.dig('resourceLogs', 0, 'resource')
      resource_log = { 'scopeLogs' => [ { 'logRecords' => [ codex_record(event_name) ] } ] }
      resource_log['resource'] = resource if with_resource
      { 'resourceLogs' => [ resource_log ] }
    end

    def started_event
      captured = nil
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        captured = kwargs[:args]['event']
      end
      captured
    end

    context 'with a personal codex ingest token' do
      it 'accepts the batch and stamps tool_name codex' do
        otel_post(body: codex_payload('codex.sse_event'))

        expect(response).to have_http_status(:accepted)
        expect(started_event['tool_name']).to eq('codex')
      end

      it 'does not count a Codex payload as unrecognised' do
        otel_post(body: codex_payload('codex.sse_event'))
        expect(json_data[:unrecognised]).to eq(0)
      end

      it 'carries the model, tokens and ingest channel through to the workflow' do
        otel_post(body: codex_payload('codex.sse_event'))
        event = started_event

        expect(event['model']).to eq('gpt-5.6-sol')
        expect(event['tokens_in']).to eq(11_324)
        expect(event['event_type']).to eq('api_request')
        expect(event['ingest_channel']).to eq('otlp')
      end
    end

    context 'with a generic otel token' do
      # The regression this ticket exists for: before AIX-773 these landed as
      # claude_code with a blank model; after it, as custom. Neither is right.
      it 'routes a Codex payload to codex, never claude_code and never custom' do
        otel_post(body: codex_payload('codex.sse_event'))

        tool_name = started_event['tool_name']
        expect(tool_name).to eq('codex')
        expect(tool_name).not_to eq('claude_code')
        expect(tool_name).not_to eq('custom')
      end

      it 'recognises Codex by the codex.* event.name when the payload has no resource attributes' do
        otel_post(body: codex_payload('codex.user_prompt', with_resource: false))
        expect(started_event['tool_name']).to eq('codex')
      end
    end

    context 'privacy' do
      it 'never forwards user.email, the tool command or its output' do
        stored = nil
        allow(RawEventStore).to receive(:store) do |payload, **|
          stored = JSON.parse(payload)
          'events/test-key.json'
        end

        otel_post(body: codex_payload('codex.tool_result'))

        metadata = started_event['metadata']
        %w[user.email arguments output].each do |key|
          expect(metadata).not_to have_key(key)
          expect(stored['metadata']).not_to have_key(key)
        end
      end

      it 'keeps the tool_result attributes that are not sensitive' do
        otel_post(body: codex_payload('codex.tool_result'))
        expect(started_event['metadata']).to include('call_id', 'duration_ms')
      end
    end
  end

  describe 'implementation-noise log records are dropped before any ToolEvent is created (AIX-774)' do
    let!(:tool_account) { create(:user_tool_account, :otel, organization_membership: membership) }

    def debug_noise_record(severity_number: 5, severity_text: 'DEBUG', with_attributes: false)
      record = {
        'observedTimeUnixNano' => (Time.current.to_f * 1_000_000_000).to_i.to_s,
        'severityNumber' => severity_number,
        'severityText' => severity_text,
        'body' => { 'stringValue' => 'flushing OTEL metrics' },
        'eventName' => 'event otel/src/metrics/client.rs:301'
      }
      record['attributes'] = [ { 'key' => 'event.name', 'value' => { 'stringValue' => 'codex.startup_phase' } } ] if with_attributes
      record
    end

    def codex_cli_rs_payload(records:)
      otlp_logs_payload(records: records, resource_attributes: { 'service.name' => 'codex_cli_rs' })
    end

    before { allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow') }

    it 'does not create a ToolEvent for a DEBUG-severity record with no attributes' do
      expect { otel_post(body: codex_cli_rs_payload(records: [ debug_noise_record ])) }
        .not_to change(ToolEvent, :count)
      expect(response).to have_http_status(:accepted)
    end

    it 'excludes the dropped record from both the accepted count and the unrecognised count' do
      otel_post(body: codex_cli_rs_payload(records: [ debug_noise_record ]))
      expect(json_data[:count]).to eq(0)
      expect(json_data[:unrecognised]).to eq(0)
    end

    it 'drops it silently, without ever logging it as an unrecognised producer' do
      allow(Rollbar).to receive(:info)
      otel_post(body: codex_cli_rs_payload(records: [ debug_noise_record ]))
      expect(Rollbar).not_to have_received(:info)
    end

    it 'still ingests the other records in the same batch' do
      expect {
        otel_post(body: codex_cli_rs_payload(records: [ debug_noise_record, debug_noise_record(with_attributes: true) ]))
      }.to change(ToolEvent, :count).by(1)

      expect(json_data[:count]).to eq(1)
      expect(ToolEvent.last.tool_name).to eq('codex')
      expect(ToolEvent.last.event_type).to eq('startup_phase')
    end

    it 'keeps a DEBUG-severity record that does carry attributes (real signal, not noise)' do
      expect {
        otel_post(body: codex_cli_rs_payload(records: [ debug_noise_record(with_attributes: true) ]))
      }.to change(ToolEvent, :count).by(1)
    end

    it 'keeps an attribute-less record outside the TRACE/DEBUG severity range (e.g. INFO)' do
      expect {
        otel_post(body: codex_cli_rs_payload(records: [ debug_noise_record(severity_number: 9, severity_text: 'INFO') ]))
      }.to change(ToolEvent, :count).by(1)

      expect(ToolEvent.last.tool_name).to eq('custom')
    end
  end

  describe 'Kiro OTLP ingest end-to-end (AIX-871)' do
    let(:kiro_fixture) { JSON.parse(Rails.root.join('spec/fixtures/otel/kiro-otlp-logs.json').read) }

    def kiro_payload(with_resource: true)
      resource_log = { 'scopeLogs' => kiro_fixture.dig('resourceLogs', 0, 'scopeLogs') }
      resource_log['resource'] = kiro_fixture.dig('resourceLogs', 0, 'resource') if with_resource
      { 'resourceLogs' => [ resource_log ] }
    end

    def started_events
      events = []
      expect(Temporal::Client).to have_received(:start_workflow).at_least(:once) do |_workflow, **kwargs|
        events << kwargs[:args]['event']
      end
      events
    end

    it 'stamps tool_name kiro, never custom, and carries model and estimated cost' do
      otel_post(body: kiro_payload)

      expect(response).to have_http_status(:accepted)
      expect(json_data[:unrecognised]).to eq(0)
      stop = started_events.find { |e| e['event_type'] == 'api_request' && e['cost_usd'] == 0.0016 }
      expect(stop).to include('tool_name' => 'kiro', 'model' => 'auto', 'ingest_channel' => 'otlp')
      expect(stop['cost_usd']).to eq(0.0016)
      expect(started_events.map { |e| e['tool_name'] }.uniq).to eq([ 'kiro' ])
      expect(started_events.map { |e| e['event_type'] }).to match_array(%w[user_prompt api_request api_request assistant_response])
    end

    it 'recognises Kiro by the kiro_ event.name when the payload has no resource attributes' do
      otel_post(body: kiro_payload(with_resource: false))
      expect(started_events.map { |e| e['tool_name'] }.uniq).to eq([ 'kiro' ])
    end
  end

  describe 'Gemini CLI OTLP ingest end-to-end (AIX-775)' do
    let(:gemini_fixture) do
      JSON.parse(Rails.root.join('spec/fixtures/otel/gemini-cli-otlp-logs.json').read)
    end

    def gemini_record(event_name)
      records = gemini_fixture.dig('resourceLogs', 0, 'scopeLogs', 0, 'logRecords')
      records.find do |record|
        record['attributes'].any? { |a| a['key'] == 'event.name' && a.dig('value', 'stringValue') == event_name }
      end
    end

    def gemini_payload(event_names, with_resource: true)
      resource = gemini_fixture.dig('resourceLogs', 0, 'resource')
      log_records = Array(event_names).map { |name| gemini_record(name) }
      resource_log = { 'scopeLogs' => [ { 'logRecords' => log_records } ] }
      resource_log['resource'] = resource if with_resource
      { 'resourceLogs' => [ resource_log ] }
    end

    def started_event
      captured = nil
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        captured = kwargs[:args]['event']
      end
      captured
    end

    context 'with a personal gemini_cli ingest token' do
      it 'accepts the batch and stamps tool_name gemini_cli' do
        otel_post(body: gemini_payload('gemini_cli.api_response'))

        expect(response).to have_http_status(:accepted)
        expect(started_event['tool_name']).to eq('gemini_cli')
      end

      it 'does not count a Gemini CLI payload as unrecognised' do
        otel_post(body: gemini_payload('gemini_cli.api_response'))
        expect(json_data[:unrecognised]).to eq(0)
      end

      it 'carries the model, tokens and ingest channel through to the workflow' do
        otel_post(body: gemini_payload('gemini_cli.api_response'))
        event = started_event

        expect(event['model']).to eq('gemini-3.1-flash-lite')
        expect(event['tokens_in']).to eq(3_029)
        expect(event['tokens_out']).to eq(34)
        expect(event['event_type']).to eq('api_request')
        expect(event['ingest_channel']).to eq('otlp')
      end
    end

    context 'with a generic otel token' do
      it 'routes a Gemini CLI payload to gemini_cli, never claude_code and never custom' do
        otel_post(body: gemini_payload('gemini_cli.api_response'))

        tool_name = started_event['tool_name']
        expect(tool_name).to eq('gemini_cli')
        expect(tool_name).not_to eq('claude_code')
        expect(tool_name).not_to eq('custom')
      end

      it 'recognises Gemini CLI by the gemini_cli. event.name when the payload has no resource attributes' do
        otel_post(body: gemini_payload('gemini_cli.user_prompt', with_resource: false))
        expect(started_event['tool_name']).to eq('gemini_cli')
      end
    end

    context 'privacy' do
      it 'never forwards user.email or a tool_call function_args' do
        stored = nil
        allow(RawEventStore).to receive(:store) do |payload, **|
          stored = JSON.parse(payload)
          'events/test-key.json'
        end

        otel_post(body: gemini_payload('gemini_cli.tool_call'))

        metadata = started_event['metadata']
        %w[user.email function_args].each do |key|
          expect(metadata).not_to have_key(key)
          expect(stored['metadata']).not_to have_key(key)
        end
      end

      it 'keeps the tool_call attributes that are not sensitive' do
        otel_post(body: gemini_payload('gemini_cli.tool_call'))
        expect(started_event['metadata']).to include('decision', 'duration_ms')
      end
    end

    context 'double-counting guard, persisted (AIX-775 decision 3)' do
      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      it 'persists both records for one turn but sums tokens only once, not twice' do
        expect {
          otel_post(body: gemini_payload(%w[gemini_cli.api_response gen_ai.client.inference.operation.details]))
        }.to change(ToolEvent, :count).by(2)

        events = ToolEvent.where(organization: organization).order(:created_at).to_a
        expect(events.sum { |e| e.tokens_in || 0 }).to eq(3_029)
        expect(events.sum { |e| e.tokens_out || 0 }).to eq(34)
        expect(events.count { |e| e.tokens_in.to_i.positive? }).to eq(1)
      end
    end
  end

  describe 'personal otel token used for a Cursor payload routes to CursorEventBuilder (AIX-753)' do
    def cursor_stop_log_record_via_otel_token
      string_attrs = {
        'event.name' => 'cursor_stop', 'gen_ai.provider.name' => 'cursor', 'gen_ai.request.model' => 'grok-4.5'
      }
      int_attrs = { 'input_tokens' => 100, 'output_tokens' => 42 }
      {
        'timeUnixNano' => (Time.current.to_f * 1_000_000_000).to_i.to_s,
        'attributes' =>
          string_attrs.map { |k, v| { 'key' => k, 'value' => { 'stringValue' => v } } } +
          int_attrs.map { |k, v| { 'key' => k, 'value' => { 'intValue' => v } } }
      }
    end

    it 'builds event params with tool_name cursor and a real model, not claude_code with a blank one' do
      otel_post(body: otlp_logs_payload(records: [ cursor_stop_log_record_via_otel_token ]))
      expect(response).to have_http_status(:accepted)
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        event = kwargs[:args]['event']
        expect(event['tool_name']).to eq('cursor')
        expect(event['model']).to eq('grok-4.5')
        expect(event['tokens_in']).to eq(100)
      end
    end

    it 'still routes a Claude-Code-shaped payload (a known claude event.name) to ClaudeCodeEventBuilder' do
      otel_post
      expect(response).to have_http_status(:accepted)
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['tool_name']).to eq('claude_code')
      end
    end
  end

  describe 'event.name -> event_type mapping (AIX-742)' do
    {
      'mcp_server_connection' => 'mcp_server_connection',
      'plugin_loaded' => 'plugin_loaded',
      'hook_registered' => 'hook_registered',
      'subagent_completed' => 'subagent_completed',
      'tool_result' => 'tool_use',
      'tool_decision' => 'tool_decision',
      'api_request' => 'api_request',
      'user_prompt' => 'user_prompt',
      'assistant_response' => 'assistant_response',
      'api_error' => 'api_error',
      'api_retries_exhausted' => 'api_retries_exhausted',
      'compaction' => 'compaction',
      'hook_execution_start' => 'hook_execution_start',
      'hook_execution_complete' => 'hook_execution_complete',
      'retention_sweep' => 'retention_sweep',
      'skill_activated' => 'skill_activated'
    }.each do |event_name, expected_type|
      it "maps event.name=#{event_name} to event_type=#{expected_type}" do
        otel_post(body: otlp_logs_payload(records: [ otlp_log_record(event_name: event_name) ]))
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args]['event']['event_type']).to eq(expected_type)
        end
      end
    end

    it 'falls back unmapped event names to other' do
      otel_post(body: otlp_logs_payload(records: [ otlp_log_record(event_name: 'some_future_event') ]))
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['event_type']).to eq('other')
      end
    end

    context 'with git remote repository attribution (AIX-859)' do
      let(:remote_url) { 'https://github.com/org/linked-repo' }
      let(:remote_project) { create(:project, organization: organization) }
      let!(:linked_repository) do
        create(:repository, :local, organization: organization, project: remote_project, git_remote_url: remote_url)
      end

      it 'attributes the event to the linked repository project and repository_id' do
        otel_post(git_remote_header: remote_url)

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to eq(remote_project.id)
          expect(event['repository_id']).to eq(linked_repository.id)
        end
      end

      it 'keeps the normalized remote, without credentials, in the event metadata' do
        otel_post(git_remote_header: 'https://ci-user:secret-token@github.com/org/linked-repo.git')

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          metadata = kwargs[:args]['event']['metadata']
          expect(metadata['git_remote']).to eq(remote_url)
          expect(metadata.to_json).not_to include('secret-token')
        end
      end

      it 'does not store a local filesystem path sent as the remote' do
        otel_post(git_remote_header: '/Users/someone/projects/linked-repo')

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args]['event']['metadata']).not_to have_key('git_remote')
        end
      end

      it 'reads the git remote from the resource attribute when the header is absent' do
        otel_post(body: otlp_logs_payload(resource_attributes: { 'git_remote' => remote_url }))

        expect(response).to have_http_status(:accepted)
        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args]['event']['repository_id']).to eq(linked_repository.id)
        end
      end

      it 'lets the linked repository win over a conflicting marker project id' do
        marker_project = create(:project, organization: organization)

        otel_post(git_remote_header: remote_url, project_id_header: marker_project.id)

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to eq(remote_project.id)
          expect(event['repository_id']).to eq(linked_repository.id)
        end
      end

      it 'falls back to the marker project with a null repository_id for an unknown remote' do
        marker_project = create(:project, organization: organization)

        otel_post(git_remote_header: 'https://github.com/org/unknown-repo', project_id_header: marker_project.id)

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to eq(marker_project.id)
          expect(event['repository_id']).to be_nil
        end
      end

      # US 35 / A19: every helper sends the same header, so each tool's events get a repository.
      %w[claude-code codex_exec gemini-cli cursor].each do |service_name|
        it "stamps repository_id for #{service_name} events carrying the git remote header" do
          marker_project = create(:project, organization: organization)

          otel_post(body: otlp_logs_payload(resource_attributes: { 'service.name' => service_name }),
                    git_remote_header: 'git@github.com:org/linked-repo.git', project_id_header: marker_project.id)

          expect(response).to have_http_status(:accepted)
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            event = kwargs[:args]['event']
            expect(event['project_id']).to eq(remote_project.id)
            expect(event['repository_id']).to eq(linked_repository.id)
          end
        end

        it "keeps the marker project and a nil repository_id for #{service_name} without a remote" do
          marker_project = create(:project, organization: organization)

          otel_post(body: otlp_logs_payload(resource_attributes: { 'service.name' => service_name }),
                    project_id_header: marker_project.id)

          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            event = kwargs[:args]['event']
            expect(event['project_id']).to eq(marker_project.id)
            expect(event['repository_id']).to be_nil
          end
        end
      end

      # QA on staging: repositories linked through the GitHub connector have no
      # git_remote_url, so they never resolved and the marker always won.
      context 'when the linked repository comes from a VCS connector (no git_remote_url)' do
        let(:connector_project) { create(:project, organization: organization) }
        let(:github_connector) { create(:organization_connector, :github, organization: organization) }
        let!(:connector_repository) do
          create(:repository, organization: organization, organization_connector: github_connector,
                              project: connector_project, full_name: 'octo-user/sample-repo',
                              url: 'https://github.com/octo-user/sample-repo',
                              html_url: 'https://github.com/octo-user/sample-repo', git_remote_url: nil)
        end

        it 'attributes the event to the connector repository and its project' do
          otel_post(git_remote_header: 'https://github.com/octo-user/sample-repo.git')

          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            event = kwargs[:args]['event']
            expect(event['project_id']).to eq(connector_project.id)
            expect(event['repository_id']).to eq(connector_repository.id)
          end
        end

        it 'wins over a marker for another project and logs the mismatch' do
          marker_project = create(:project, organization: organization)
          allow(Rails.logger).to receive(:info).and_call_original

          otel_post(git_remote_header: 'git@github.com:octo-user/sample-repo.git',
                    project_id_header: marker_project.id)

          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            expect(kwargs[:args]['event']['project_id']).to eq(connector_project.id)
            expect(kwargs[:args]['event']['repository_id']).to eq(connector_repository.id)
          end
          expect(Rails.logger).to have_received(:info).with(/event=otel\.attribution_mismatch/)
        end
      end

      it 'keeps the marker project when the matching repository is not linked to a project' do
        marker_project = create(:project, organization: organization)
        create(:repository, organization: organization,
                            organization_connector: create(:organization_connector, :github, organization: organization),
                            project: nil, full_name: 'org/unlinked-repo',
                            url: 'https://github.com/org/unlinked-repo', git_remote_url: nil)

        otel_post(git_remote_header: 'https://github.com/org/unlinked-repo', project_id_header: marker_project.id)

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          event = kwargs[:args]['event']
          expect(event['project_id']).to eq(marker_project.id)
          expect(event['repository_id']).to be_nil
        end
      end

      it 'keeps the marker project when the repository project is inactive' do
        marker_project = create(:project, organization: organization)
        remote_project.update!(is_active: false)

        otel_post(git_remote_header: remote_url, project_id_header: marker_project.id)

        expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
          expect(kwargs[:args]['event']['project_id']).to eq(marker_project.id)
          expect(kwargs[:args]['event']['repository_id']).to be_nil
        end
      end
    end
  end

  describe 'POST /api/v1/otel/metrics' do
    it 'requires a valid ingest token' do
      otel_post(action: :metrics, token: nil)
      expect(response).to have_http_status(:unauthorized)
    end

    it 'accepts and does not persist a ToolEvent' do
      expect { otel_post(action: :metrics, body: { 'resourceMetrics' => [] }) }
        .not_to change(ToolEvent, :count)
      expect(response).to have_http_status(:accepted)
    end
  end

  describe 'POST /api/v1/otel/traces' do
    it 'requires a valid ingest token' do
      otel_post(action: :traces, token: nil)
      expect(response).to have_http_status(:unauthorized)
    end

    it 'accepts and does not persist a ToolEvent' do
      expect { otel_post(action: :traces, body: { 'resourceSpans' => [] }) }
        .not_to change(ToolEvent, :count)
      expect(response).to have_http_status(:accepted)
    end
  end

  describe 'request_id join-key capture (AIX-742/AIX-724)' do
    it 'captures the api_request.request_id OTLP attribute into metadata.request_id' do
      otel_post(body: otlp_logs_payload(records: [
        otlp_log_record(event_name: 'api_request', attributes: { 'request_id' => 'req_011Cabc123' })
      ]))
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['metadata']['request_id']).to eq('req_011Cabc123')
      end
    end

    it 'omits metadata.request_id (not an explicit nil) when the OTLP payload has none' do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      otel_post
      expect(ToolEvent.last.metadata).not_to have_key('request_id')
    end

    it 'persists metadata.request_id via the fallback direct-insert path too' do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      otel_post(body: otlp_logs_payload(records: [
        otlp_log_record(event_name: 'api_request', attributes: { 'request_id' => 'req_011Cabc123' })
      ]))
      expect(ToolEvent.last.metadata['request_id']).to eq('req_011Cabc123')
    end
  end

  describe 'ingest_channel provenance (AIX-742)' do
    it 'sets ingest_channel to "otlp" on the workflow args (stamped into metadata downstream by ToolEvents::Upsert)' do
      otel_post
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['ingest_channel']).to eq('otlp')
      end
    end

    it 'stamps "otlp" on the fallback direct-insert path too' do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      otel_post
      expect(ToolEvent.last.ingest_channel).to eq('otlp')
    end

    it 'overwrites a client-sent "ingest_channel" OTLP attribute with the server value' do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      otel_post(body: otlp_logs_payload(records: [ otlp_log_record(attributes: { 'ingest_channel' => 'forged' }) ]))
      expect(ToolEvent.last.ingest_channel).to eq('otlp')
    end
  end

  describe 'project_id resolution via resource-level attributes (AIX-742)' do
    before do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
    end

    context 'with an accessible project the user can contribute to' do
      let!(:project) { create(:project, organization: organization, owner: nil) }

      before { create(:project_membership, project: project, user: user, role: 'member') }

      it 'sets project_id on the persisted ToolEvent' do
        otel_post(body: otlp_logs_payload(resource_attributes: { 'project_id' => project.id }))
        expect(ToolEvent.last.project_id).to eq(project.id)
      end
    end

    context 'with a personal project owned by the user' do
      let!(:personal_project) { create(:project, :personal, owner: user, organization: nil) }

      it 'sets project_id on the persisted ToolEvent' do
        otel_post(body: otlp_logs_payload(resource_attributes: { 'project_id' => personal_project.id }))
        expect(ToolEvent.last.project_id).to eq(personal_project.id)
      end
    end

    context 'with a malformed (non-UUID) project_id' do
      it 'strips it silently and still accepts the event' do
        otel_post(body: otlp_logs_payload(resource_attributes: { 'project_id' => 'not-a-uuid' }))
        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.project_id).to be_nil
      end
    end

    context 'with a project_id from a different organization' do
      let!(:other_project) { create(:project, organization: create(:organization), owner: nil) }

      it 'strips it silently and still accepts the event' do
        otel_post(body: otlp_logs_payload(resource_attributes: { 'project_id' => other_project.id }))
        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.project_id).to be_nil
      end
    end

    context 'when the user is only a Viewer on the project' do
      let!(:project) { create(:project, organization: organization, owner: nil) }

      before { create(:project_membership, project: project, user: user, role: 'viewer') }

      it 'stores the event attributed to the project with the author user_id (AIX-859)' do
        expect {
          otel_post(body: otlp_logs_payload(resource_attributes: { 'project_id' => project.id }))
        }.to change(ToolEvent, :count).by(1)

        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last).to have_attributes(project_id: project.id, user_id: user.id)
      end
    end

    it 'ignores a record-level "project_id" attribute (only the resource-level one is trusted)' do
      otel_post(body: otlp_logs_payload(records: [ otlp_log_record(attributes: { 'project_id' => SecureRandom.uuid }) ]))
      event = ToolEvent.last
      expect(event.project_id).to be_nil
      expect(event.metadata).not_to have_key('project_id')
    end

    it 'leaves project_id nil when no resource attribute is present (existing behavior)' do
      otel_post
      expect(ToolEvent.last.project_id).to be_nil
    end
  end

  describe 'project_id resolution via X-Aixle-Insights-Project-Id header (AIX-742, desktop workaround)' do
    before do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
    end

    context 'with an accessible project the user can contribute to' do
      let!(:project) { create(:project, organization: organization, owner: nil) }

      before { create(:project_membership, project: project, user: user, role: 'member') }

      it 'sets project_id on the persisted ToolEvent' do
        otel_post(project_id_header: project.id)
        expect(ToolEvent.last.project_id).to eq(project.id)
      end
    end

    it 'takes priority over a resource-level project_id attribute when both are present' do
      header_project = create(:project, organization: organization, owner: nil)
      resource_project = create(:project, organization: organization, owner: nil)
      create(:project_membership, project: header_project, user: user, role: 'member')
      create(:project_membership, project: resource_project, user: user, role: 'member')

      otel_post(
        body: otlp_logs_payload(resource_attributes: { 'project_id' => resource_project.id }),
        project_id_header: header_project.id
      )

      expect(ToolEvent.last.project_id).to eq(header_project.id)
    end

    it 'falls back to the resource-level attribute when the header is absent (Claude Code CLI/other OTLP clients)' do
      project = create(:project, organization: organization, owner: nil)
      create(:project_membership, project: project, user: user, role: 'member')

      otel_post(body: otlp_logs_payload(resource_attributes: { 'project_id' => project.id }))

      expect(ToolEvent.last.project_id).to eq(project.id)
    end

    context 'with a project_id from a different organization' do
      let!(:other_project) { create(:project, organization: create(:organization), owner: nil) }

      it 'strips it silently and still accepts the event' do
        otel_post(project_id_header: other_project.id)
        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.project_id).to be_nil
      end
    end

    context 'with a malformed (non-UUID) project_id header' do
      it 'strips it silently and still accepts the event' do
        otel_post(project_id_header: 'not-a-uuid')
        expect(response).to have_http_status(:accepted)
        expect(ToolEvent.last.project_id).to be_nil
      end
    end
  end

  describe 'repository_id persistence via git remote (AIX-859)' do
    before do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
    end

    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:repo_a) do
      create(:repository, :local, organization: organization, project: project,
                                  git_remote_url: 'https://github.com/org/repo-a')
    end
    let!(:repo_b) do
      create(:repository, :local, organization: organization, project: project,
                                  git_remote_url: 'https://github.com/org/repo-b')
    end

    it 'persists distinct repository_id for two repositories linked to one project' do
      # Each post creates its own row (no session_id); ToolEvent.last orders by a
      # random UUID, so assert on the set rather than on insertion order.
      otel_post(git_remote_header: 'https://github.com/org/repo-a')
      otel_post(git_remote_header: 'https://github.com/org/repo-b')

      expect(ToolEvent.where(project_id: project.id).pluck(:repository_id))
        .to contain_exactly(repo_a.id, repo_b.id)
    end

    it 'persists distinct repository_id for two connector repositories linked to one project' do
      connector = create(:organization_connector, :github, organization: organization)
      gh_a = create(:repository, organization: organization, organization_connector: connector, project: project,
                                 full_name: 'org/gh-a', url: 'https://github.com/org/gh-a', git_remote_url: nil)
      gh_b = create(:repository, organization: organization, organization_connector: connector, project: project,
                                 full_name: 'org/gh-b', url: 'https://github.com/org/gh-b', git_remote_url: nil)

      otel_post(git_remote_header: 'git@github.com:org/gh-a.git')
      otel_post(git_remote_header: 'https://github.com/org/gh-b.git')

      expect(ToolEvent.where(project_id: project.id).pluck(:repository_id))
        .to contain_exactly(gh_a.id, gh_b.id)
    end

    it 'persists a null repository_id for an unknown remote, keeping the marker project' do
      marker = create(:project, organization: organization, owner: nil)

      otel_post(git_remote_header: 'https://github.com/org/unknown', project_id_header: marker.id)

      expect(ToolEvent.last).to have_attributes(project_id: marker.id, repository_id: nil)
    end
  end

  describe 'privacy: rejected attributes (AIX-742)' do
    rejected_attributes = {
      'user.email' => 'leaked@example.com',
      'bash_command' => 'rm -rf /',
      'full_command' => 'rm -rf / --no-preserve-root',
      'file_path' => '/Users/someone/secret.txt',
      'git_commit_id' => 'abc123',
      'body_ref' => '/tmp/otel-raw-bodies/abc.request.json'
    }

    context 'via raw event storage' do
      rejected_attributes.merge('tool_input.command' => 'echo leaked').each do |key, value|
        it "never hands #{key} to RawEventStore" do
          otel_post(body: otlp_logs_payload(records: [ otlp_log_record(attributes: { key => value }) ]))
          expect(RawEventStore).to have_received(:store) do |payload, **|
            stored = JSON.parse(payload)
            expect(stored['attributes'].map { |attribute| attribute['key'] }).not_to include(key)
            expect(stored['metadata']).not_to have_key(key)
          end
        end
      end
    end

    context 'via raw event storage, for every producer' do
      {
        'claude_code' => {
          builder_class: OtelEvents::ClaudeCodeEventBuilder,
          resource_attributes: { 'service.name' => 'claude-code' }
        },
        'cursor' => {
          builder_class: OtelEvents::CursorEventBuilder,
          resource_attributes: { 'service.name' => 'cursor' }
        },
        'codex' => {
          builder_class: OtelEvents::CodexEventBuilder,
          resource_attributes: { 'service.name' => 'codex' }
        },
        'gemini_cli' => {
          builder_class: OtelEvents::GeminiCliEventBuilder,
          resource_attributes: { 'service.name' => 'gemini-cli' }
        },
        'windsurf' => {
          builder_class: OtelEvents::GenericEventBuilder,
          event_name: 'windsurf.custom_event'
        }
      }.each do |tool_name, config|
        context "for a #{tool_name} payload" do
          it 'stores the record without any of the builder\'s rejected attributes' do
            rejected = config[:builder_class]::REJECTED_ATTRIBUTE_KEYS
            otel_post(body: otlp_logs_payload(
              records: [
                otlp_log_record(
                  event_name: config[:event_name] || 'api_request',
                  attributes: rejected.index_with { 'leaked' }.merge('model' => 'some-model')
                )
              ],
              resource_attributes: config[:resource_attributes]
            ))
            expect(RawEventStore).to have_received(:store) do |payload, **|
              stored_keys = JSON.parse(payload)['attributes'].map { |attribute| attribute['key'] }
              expect(stored_keys).not_to include(*rejected)
              expect(stored_keys).to include('model')
            end
          end
        end
      end
    end

    context 'via the Temporal workflow path' do
      rejected_attributes.each do |key, value|
        it "never passes #{key} through to the workflow event metadata" do
          otel_post(body: otlp_logs_payload(records: [ otlp_log_record(attributes: { key => value }) ]))
          expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
            expect(kwargs[:args]['event']['metadata']).not_to have_key(key)
          end
        end
      end
    end

    context 'via the fallback_direct_insert path (Temporal unavailable)' do
      before do
        allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      end

      rejected_attributes.each do |key, value|
        it "never persists #{key} to tool_events.metadata" do
          otel_post(body: otlp_logs_payload(records: [ otlp_log_record(attributes: { key => value }) ]))
          expect(ToolEvent.last.metadata).not_to have_key(key)
        end
      end
    end

    it 'keeps prompt text out of the workflow args but in the encrypted raw payload' do
      otel_post(body: otlp_logs_payload(records: [
        otlp_log_record(event_name: 'user_prompt', attributes: { 'prompt' => 'secret prompt' })
      ]))
      expect(Temporal::Client).to have_received(:start_workflow) do |_workflow, **kwargs|
        expect(kwargs[:args]['event']['metadata']).not_to have_key('prompt_text')
      end
      expect(RawEventStore).to have_received(:store) do |payload, **|
        expect(JSON.parse(payload)['metadata']).to include('prompt_text' => 'secret prompt')
      end
    end

    it 'does not over-delete: unrelated attributes still persist normally' do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
      otel_post(body: otlp_logs_payload(records: [
        otlp_log_record(attributes: { 'user.email' => 'x@example.com', 'model' => 'claude-sonnet-5' })
      ]))
      event = ToolEvent.last
      expect(event.metadata).not_to have_key('user.email')
      expect(event.model).to eq('claude-sonnet-5')
    end
  end

  describe 'dual-channel dedup integration (AIX-742/AIX-724)' do
    let!(:package_tool_account) { create(:user_tool_account, organization_membership: membership) }

    def package_post(payload:, token: package_tool_account.plaintext_token)
      headers = { 'Content-Type' => 'application/json' }
      headers['Authorization'] = "Bearer #{token}" if token
      post '/api/v1/ingest/events', params: payload.to_json, headers: headers
    end

    before do
      allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, 'skip workflow')
    end

    it 'collapses a multi-call turn reported on both channels to one event, with unchanged (not doubled) tokens' do
      package_post(payload: {
        event_type: 'chat',
        model: 'claude-sonnet-4-6',
        tokens_in: 999,
        tokens_out: 111,
        cost_usd: 0.5,
        metadata: { session_id: "sess:#{SecureRandom.uuid}", request_ids: %w[req_011Cfirst req_011Csecond] }
      })
      expect(response).to have_http_status(:accepted)

      otel_post(body: otlp_logs_payload(records: [
        otlp_log_record(attributes: { 'request_id' => 'req_011Cfirst', 'model' => 'claude-sonnet-4-6',
                                       'input_tokens' => '10', 'output_tokens' => '5', 'cost_usd' => '0.005' }),
        otlp_log_record(attributes: { 'request_id' => 'req_011Csecond', 'model' => 'claude-sonnet-4-6',
                                       'input_tokens' => '20', 'output_tokens' => '8', 'cost_usd' => '0.008' })
      ]))
      expect(response).to have_http_status(:accepted)

      expect(ToolEvent.where(organization: organization).count).to eq(3)
      expect(ToolEvent.where(organization: organization).sum(:tokens_in)).to eq(1029)
      expect(ToolEvent.where(organization: organization).sum(:tokens_out)).to eq(124)

      PackageOtlpDedupJob.new.perform(organization.id)

      surviving = ToolEvent.where(organization: organization).to_a
      expect(surviving.size).to eq(1)
      expect(surviving.first.tokens_in).to eq(999)
      expect(surviving.first.tokens_out).to eq(111)
      expect(surviving.first.cost_usd.to_f).to eq(0.5)
      expect(surviving.first.metadata['dedup_method']).to eq('deterministic_request_id')
    end

    it 'collapses a single-call turn reported on both channels to one event, OTLP-authoritative, not doubled' do
      package_post(payload: {
        event_type: 'chat',
        model: 'claude-sonnet-4-6',
        tokens_in: 100,
        tokens_out: 50,
        cost_usd: 0.02,
        metadata: { session_id: "sess:#{SecureRandom.uuid}", request_ids: [ 'req_011Csolo' ] }
      })
      otel_post(body: otlp_logs_payload(records: [
        otlp_log_record(attributes: { 'request_id' => 'req_011Csolo', 'model' => 'claude-sonnet-4-6',
                                       'input_tokens' => '100', 'output_tokens' => '50', 'cost_usd' => '0.01' })
      ]))

      expect(ToolEvent.where(organization: organization).count).to eq(2)
      expect(ToolEvent.where(organization: organization).sum(:tokens_in)).to eq(200)

      PackageOtlpDedupJob.new.perform(organization.id)

      surviving = ToolEvent.where(organization: organization).to_a
      expect(surviving.size).to eq(1)
      expect(surviving.first.tokens_in).to eq(100)
      expect(surviving.first.tokens_out).to eq(50)
      expect(surviving.first.cost_usd.to_f).to eq(0.01)
      expect(surviving.first.ingest_channel).to eq('otlp')
      expect(surviving.first.metadata['session_id']).to be_present
    end
  end

  describe "logging (FLOW-fix)" do
    let(:log) { StringIO.new }

    around do |example|
      original = ActionController::Base.logger
      original_rails = Rails.logger
      ActionController::Base.logger = ActiveSupport::Logger.new(log)
      Rails.logger = ActiveSupport::Logger.new(log)
      example.run
    ensure
      ActionController::Base.logger = original
      Rails.logger = original_rails
    end

    it "keeps the prompt of an uncompressed OTLP body out of the request log" do
      record = otlp_log_record(event_name: "user_prompt", attributes: { "prompt" => "CANARY-otlp-prompt" })
      otel_post(body: otlp_logs_payload(records: [ record ]))

      expect(log.string).to include("Parameters:")
      expect(log.string).not_to include("CANARY-otlp-prompt")
    end

    it "does not log the body of an unparsable OTLP request" do
      headers = { "Content-Type" => "application/json", "Authorization" => "Bearer #{raw_token}",
                  "X-Aixle-Insights-User-Id" => user.id.to_s }
      post "/api/v1/otel/logs", params: "{\"prompt\": \"CANARY-broken", headers: headers

      expect(log.string).to include("Failed to parse OTLP body: JSON::ParserError")
      expect(log.string).not_to include("CANARY-broken")
    end
  end

  describe 'personal otel token (FLOW-222)' do
    let(:other_user) { create(:user) }
    let!(:other_membership) { create(:organization_membership, user: other_user, organization: organization, role: 'member') }
    let!(:account) { create(:user_tool_account, :otel, organization_membership: membership) }
    let(:personal_token) { account.plaintext_token }

    def stored_event_user_ids
      ids = []
      expect(Temporal::Client).to have_received(:start_workflow).at_least(:once) do |_workflow, **kwargs|
        ids << kwargs[:args]['event']['user_id']
      end
      ids
    end

    it 'stores events under the token owner whatever the header or resource attribute says' do
      otel_post(token: personal_token, user_id_header: other_user.id,
                body: otlp_logs_payload(resource_attributes: { 'user_id' => other_user.id }))

      expect(response).to have_http_status(:accepted)
      expect(stored_event_user_ids).to eq([ user.id ])
    end

    it 'works without any user-id header' do
      otel_post(token: personal_token, user_id_header: :none)

      expect(response).to have_http_status(:accepted)
      expect(stored_event_user_ids).to eq([ user.id ])
    end

    it 'activates the otel tool account on the first stored log event, once' do
      expect(account.reload).to be_waiting_for_connection

      otel_post(token: personal_token)
      otel_post(token: personal_token)

      expect(response).to have_http_status(:accepted)
      expect(account.reload).to be_active
    end

    it 'does not fail when a concurrent request already activated the account' do
      allow_any_instance_of(UserToolAccount).to receive(:activate_connection!).and_raise(AASM::InvalidTransition.new(account, :activate_connection, :default))

      otel_post(token: personal_token)

      expect(response).to have_http_status(:accepted)
    end

    it 'does not activate on metrics, traces or an empty logs batch' do
      otel_post(action: :metrics, token: personal_token)
      otel_post(action: :traces, token: personal_token)
      otel_post(token: personal_token, body: { 'resourceLogs' => [] })

      expect(response).to have_http_status(:accepted)
      expect(account.reload).to be_waiting_for_connection
    end

    it 'rejects a viewer with 403 viewer_cannot_contribute and stores nothing' do
      membership.update!(role: 'viewer')

      %i[logs metrics traces].each do |action|
        otel_post(action: action, token: personal_token)
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body['code']).to eq('viewer_cannot_contribute')
      end
      expect(Temporal::Client).not_to have_received(:start_workflow)
      expect(RawEventStore).not_to have_received(:store)
      expect(account.reload).to be_waiting_for_connection
    end

    it 'rejects a personal token of another ingest tool with 401' do
      other = create(:user_tool_account, :cursor, organization_membership: membership)

      otel_post(token: other.plaintext_token)

      expect(response).to have_http_status(:unauthorized)
      expect(Temporal::Client).not_to have_received(:start_workflow)
    end

    it 'rejects an inactive account and an inactive organization with 401' do
      account.update_columns(connection_state: 'inactive')
      otel_post(token: personal_token)
      expect(response).to have_http_status(:unauthorized)

      account.update_columns(connection_state: 'active')
      organization.update!(is_active: false)
      otel_post(token: personal_token)
      expect(response).to have_http_status(:unauthorized)
    end

    it 'invalidates the old token at once on regenerate, without an org-token rejection record' do
      old_token = personal_token
      account.rotate_ingest_token!

      otel_post(token: old_token)
      expect(response).to have_http_status(:unauthorized)
      expect(otel_connector.reload.rejection_summary).to be_nil

      otel_post(token: account.plaintext_token)
      expect(response).to have_http_status(:accepted)
    end

    it 'stops the token when the member is removed from the organization' do
      token = personal_token
      membership.destroy!

      otel_post(token: token)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'counts against the per-minute rate limit' do
      OrganizationSetting.set(organization, 'ingest_rate_limit_per_minute', 1)

      otel_post(token: personal_token)
      otel_post(token: personal_token)

      expect(response).to have_http_status(:too_many_requests)
    end

    it 'keeps the org token working as before during the transition (header user honoured)' do
      otel_post(token: raw_token, user_id_header: user.id)

      expect(response).to have_http_status(:accepted)
      expect(stored_event_user_ids).to eq([ user.id ])
      expect(account.reload).to be_waiting_for_connection
    end
  end

  describe 'org token switch-off (FLOW-222)' do
    it 'answers 401 after switch-off and records the rejection for the owner' do
      token = raw_token
      otel_connector.mark_disconnected!

      otel_post(token: token)

      expect(response).to have_http_status(:unauthorized)
      expect(otel_connector.reload.rejection_summary[:count]).to eq(1)
    end
  end
end
