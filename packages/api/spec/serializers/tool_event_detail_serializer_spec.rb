# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEventDetailSerializer, type: :serializer do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:event) { create(:tool_event, organization: organization, user: user) }

  def seed_event_text(**attrs)
    create(:event_text, tool_event_id: event.id, occurred_at: event.occurred_at, **attrs)
  end

  describe "cache token fields (AIX-752)" do
    it "exposes cacheReadTokens and cacheWriteTokens" do
      cache_event = create(:tool_event, organization: organization, user: user,
                                         cache_read_tokens: 500, cache_write_tokens: 200)
      data = described_class.new(cache_event).serialize

      expect(data["cacheReadTokens"]).to eq(500)
      expect(data["cacheWriteTokens"]).to eq(200)
    end
  end

  describe "eventText field gate" do
    it "omits eventText entirely when show_event_text is falsey (member)" do
      seed_event_text
      data = described_class.new(event, params: { show_event_text: false }).serialize

      expect(data).not_to have_key("eventText")
    end

    it "omits eventText when no params are passed at all" do
      seed_event_text
      data = described_class.new(event).serialize

      expect(data).not_to have_key("eventText")
    end

    it "includes eventText when show_event_text is true and a row exists" do
      seed_event_text(user_text: "hello", assistant_text: "hi there")
      data = described_class.new(event, params: { show_event_text: true }).serialize

      expect(data).to have_key("eventText")
      # Nested keys are symbol camelCase (block-returned hash, not deep-transformed).
      expect(data["eventText"]).to include(
        userText: "hello",
        assistantText: "hi there"
      )
    end

    it "iso8601-formats sanitizedAt" do
      timestamp = Time.utc(2026, 6, 10, 14, 30, 0)
      seed_event_text(sanitized_at: timestamp)
      data = described_class.new(event, params: { show_event_text: true }).serialize

      expect(data["eventText"][:sanitizedAt]).to eq(timestamp.iso8601)
    end

    it "returns eventText as null when the flag is true but no row exists" do
      data = described_class.new(event, params: { show_event_text: true }).serialize

      expect(data).to have_key("eventText")
      expect(data["eventText"]).to be_nil
    end
  end

  describe "repository display sources" do
    let(:project) { create(:project, organization: organization) }
    let(:event) { create(:tool_event, organization: organization, user: user, project: project) }

    it "includes the linked repository when present" do
      connector = create(:organization_connector, organization: organization)
      repo = create(:repository,
                    project: project,
                    organization_connector: connector,
                    full_name: "acme/widget",
                    url: "https://github.com/acme/widget")
      event.update!(repository: repo)

      data = described_class.new(event.reload).serialize

      expect(data["repository"]).to include(
        id: repo.id,
        name: repo.name,
        fullName: "acme/widget",
        url: "https://github.com/acme/widget"
      )
    end

    it "exposes project.gitRemoteUrl and not repositoryUrl as the worktree remote" do
      event.project.update!(git_remote_url: "https://github.com/acme/from-worktree", repository_url: "https://github.com/acme/settings")

      data = described_class.new(event.reload).serialize

      expect(data["project"]).to include(
        gitRemoteUrl: "https://github.com/acme/from-worktree"
      )
      expect(data["project"]).not_to have_key(:repositoryUrl)
      expect(data["project"]).not_to have_key("repositoryUrl")
    end
  end
end
