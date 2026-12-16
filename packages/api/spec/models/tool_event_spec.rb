require 'rails_helper'

RSpec.describe ToolEvent, type: :model do
  describe 'constants' do
    it 'defines valid tool names' do
      expected = %w[
        claude_code cursor windsurf github_copilot
        aider continue cody tabnine amazon_q
        openrouter_api anthropic_api openai_api gemini_api bedrock_api
        codex gemini_cli kiro grok antigravity copilot_cli
        custom jira linear github gitlab bitbucket
      ]
      expect(ToolEvent::TOOL_NAMES).to eq(expected)
    end

    it 'defines valid event types' do
      expected = %w[
        chat completion edit commit review test debug refactor documentation other
        issue comment sprint tool_use tool_decision api_request user_prompt assistant_response
        mcp_server_connection plugin_loaded hook_registered subagent_completed
        api_error api_retries_exhausted compaction hook_execution_start
        hook_execution_complete retention_sweep skill_activated transport
        startup_phase turn_ttft semantic_duplicate model_routing
      ]
      expect(ToolEvent::EVENT_TYPES).to eq(expected)
    end

    it 'includes tool_use for PostToolUse hook events' do
      expect(ToolEvent::EVENT_TYPES).to include('tool_use')
    end
  end

  describe 'PostgreSQL event_type enum' do
    it 'persists tool_use without PG enum coercion errors' do
      org = create(:organization)
      event = ToolEvent.create!(
        organization: org,
        tool_name: 'claude_code',
        event_type: 'tool_use',
        occurred_at: Time.current,
        **ToolEvents::CanonicalColumns.for(ingest_channel: "package")
      )

      expect(event.reload.event_type).to eq('tool_use')
    end
  end

  describe 'validations' do
    it 'requires tool_name' do
      event = ToolEvent.new(tool_name: nil)
      event.valid?
      expect(event.errors[:tool_name]).to be_present
    end

    it 'requires event_type' do
      event = ToolEvent.new(event_type: nil)
      event.valid?
      expect(event.errors[:event_type]).to be_present
    end

    it 'requires occurred_at' do
      event = ToolEvent.new(occurred_at: nil)
      event.valid?
      expect(event.errors[:occurred_at]).to be_present
    end

    it 'validates tokens_in is non-negative' do
      event = build(:tool_event, tokens_in: -1)
      expect(event).not_to be_valid
    end

    it 'validates tokens_out is non-negative' do
      event = build(:tool_event, tokens_out: -1)
      expect(event).not_to be_valid
    end

    describe 'model normalization (before_validation)' do
      it 'accepts nil model' do
        event = build(:tool_event, model: nil)
        expect(event).to be_valid
        event.valid?
        expect(event.model).to be_nil
      end

      it 'normalizes a blank model to nil' do
        event = build(:tool_event, model: "")
        expect(event).to be_valid
        event.valid?
        expect(event.model).to be_nil
      end

      it 'keeps a valid model string unchanged' do
        event = build(:tool_event, model: "claude-sonnet-4-6")
        event.valid?
        expect(event.model).to eq("claude-sonnet-4-6")
        expect(event).to be_valid
      end

      it 'keeps a namespaced model string unchanged' do
        event = build(:tool_event, model: "anthropic/claude-opus-4")
        event.valid?
        expect(event.model).to eq("anthropic/claude-opus-4")
        expect(event).to be_valid
      end

      it 'normalizes a model string containing HTML tags to "unknown" instead of rejecting' do
        event = build(:tool_event, model: "<script>alert(1)</script>")
        expect(event).to be_valid
        event.valid?
        expect(event.model).to eq("unknown")
      end

      it 'normalizes a model string with spaces to "unknown"' do
        event = build(:tool_event, model: "my model name")
        expect(event).to be_valid
        event.valid?
        expect(event.model).to eq("unknown")
      end

      it 'normalizes a formula-injection model string to "unknown"' do
        event = build(:tool_event, model: "=HYPERLINK()")
        expect(event).to be_valid
        event.valid?
        expect(event.model).to eq("unknown")
      end

      it 'self-heals a legacy out-of-band row on save (no RecordInvalid)' do
        event = create(:tool_event, model: "claude-sonnet-4-6")
        event.update_columns(model: "legacy model with spaces")

        reloaded = ToolEvent.find(event.id)
        expect { reloaded.update!(tokens_in: 5) }.not_to raise_error
        expect(reloaded.reload.model).to eq("unknown")
      end
    end
  end

  describe 'callbacks' do
    # AIX-861: the author is attributed at read time; creating an event
    # must not add them to the project.
    describe 'project membership' do
      it 'does not create a project membership on creation' do
        user = create(:user)
        org = create(:organization)
        project = create(:project, organization: org)
        create(:organization_membership, user: user, organization: org)

        expect {
          create(:tool_event, user: user, project: project, organization: org)
        }.not_to change(ProjectMembership, :count)
      end
    end

    describe 'before_validation :calculate_tokens_total' do
      it 'calculates tokens_total from tokens_in and tokens_out' do
        event = build(:tool_event, tokens_in: 100, tokens_out: 200, tokens_total: nil)
        event.valid?
        expect(event.tokens_total).to eq(300)
      end

      it 'recalculates tokens_total from the current token fields' do
        event = build(:tool_event, tokens_in: 100, tokens_out: 200, tokens_total: 500)
        event.valid?
        expect(event.tokens_total).to eq(300)
      end

      it 'handles nil values' do
        event = build(:tool_event, tokens_in: nil, tokens_out: nil, tokens_total: nil)
        event.valid?
        expect(event.tokens_total).to eq(0)
      end

      it 'keeps a NULL total on a stored cost-only row when it is updated' do
        event = create(:tool_event, tokens_in: 10, tokens_out: 10)
        ToolEvent.where(id: event.id).update_all(tokens_in: nil, tokens_out: nil, tokens_total: nil)

        stored = ToolEvent.find(event.id)
        stored.update!(cost_usd: 0.5)

        expect(stored.reload.tokens_total).to be_nil
        expect(stored.tokens_in).to be_nil
      end
    end

    describe 'Aixle Flow values' do
      it 'accepts the partner tool names and ingest channel' do
        %w[grok antigravity copilot_cli].each do |tool|
          expect(ToolEvent::TOOL_NAMES).to include(tool)
        end
        expect(ToolEvent::INGEST_CHANNELS).to include('partner')
      end

      it 'stores a row with NULL cache token counts' do
        event = create(:tool_event, tool_name: 'grok', ingest_channel: 'partner')
        ToolEvent.where(id: event.id).update_all(cache_read_tokens: nil, cache_write_tokens: nil)

        expect(ToolEvent.find(event.id).cache_read_tokens).to be_nil
      end
    end
  end

  describe 'scopes' do
    describe '.by_tool' do
      it 'returns events for the specified tool' do
        claude = create(:tool_event, tool_name: 'claude_code')
        cursor = create(:tool_event, tool_name: 'cursor')

        expect(ToolEvent.by_tool('claude_code')).to include(claude)
        expect(ToolEvent.by_tool('claude_code')).not_to include(cursor)
      end
    end

    describe '.by_event_type' do
      it 'returns events of the specified type' do
        chat = create(:tool_event, event_type: 'chat')
        edit = create(:tool_event, :edit)

        expect(ToolEvent.by_event_type('chat')).to include(chat)
        expect(ToolEvent.by_event_type('chat')).not_to include(edit)
      end
    end

    describe '.in_range' do
      it 'returns events within the time range' do
        old = create(:tool_event, occurred_at: 1.week.ago)
        recent = create(:tool_event, occurred_at: 1.day.ago)
        future = create(:tool_event, occurred_at: 1.day.from_now)

        results = ToolEvent.in_range(2.days.ago, Time.current)

        expect(results).to include(recent)
        expect(results).not_to include(old)
        expect(results).not_to include(future)
      end
    end

    describe '.for_user' do
      it 'returns events for the specified user' do
        user = create(:user)
        other_user = create(:user)
        user_event = create(:tool_event, user: user)
        other_event = create(:tool_event, user: other_user)

        expect(ToolEvent.for_user(user)).to include(user_event)
        expect(ToolEvent.for_user(user)).not_to include(other_event)
      end
    end

    describe '.for_organization' do
      it 'returns events for the specified organization' do
        org = create(:organization)
        other_org = create(:organization)
        org_event = create(:tool_event, organization: org)
        other_event = create(:tool_event, organization: other_org)

        expect(ToolEvent.for_organization(org)).to include(org_event)
        expect(ToolEvent.for_organization(org)).not_to include(other_event)
      end
    end

    describe '.for_repository' do
      it 'returns events for the specified repository' do
        repository = create(:repository, :local)
        other_repository = create(:repository, :local)
        repo_event = create(:tool_event, repository: repository)
        other_event = create(:tool_event, repository: other_repository)

        expect(ToolEvent.for_repository(repository)).to include(repo_event)
        expect(ToolEvent.for_repository(repository)).not_to include(other_event)
      end
    end
  end

  describe '.total_tokens_in_range' do
    it 'returns the sum of tokens in the range' do
      travel_to Time.zone.parse("2030-01-15 12:00:00 UTC") do
        create(:tool_event, occurred_at: 2.hours.ago, tokens_in: 40, tokens_out: 60)
        create(:tool_event, occurred_at: 1.hour.ago, tokens_in: 80, tokens_out: 120)
        create(:tool_event, occurred_at: 2.days.ago, tokens_in: 400, tokens_out: 600)

        total = ToolEvent.total_tokens_in_range(3.hours.ago, Time.current)
        expect(total).to eq(300)
      end
    end
  end

  describe '.total_cost_in_range' do
    it 'returns the sum of cost in the range' do
      travel_to Time.zone.parse("2030-01-15 12:00:00 UTC") do
        create(:tool_event, occurred_at: 2.hours.ago, cost_usd: 0.01)
        create(:tool_event, occurred_at: 1.hour.ago, cost_usd: 0.02)
        create(:tool_event, occurred_at: 2.days.ago, cost_usd: 1.00)

        total = ToolEvent.total_cost_in_range(3.hours.ago, Time.current)
        expect(total).to eq(0.03)
      end
    end
  end
end
