# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEventAttributes, "unmatchedAuthor", type: :serializer do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:author_metadata) { { "author_name" => "Line Valds", "github_author_login" => "linu-valds" } }

  def serialized(serializer, event)
    JSON.parse(serializer.new(event).serialize.to_json)
  end

  [ ToolEventSerializer, ToolEventDetailSerializer ].each do |serializer|
    context serializer.name do
      it "exposes the git author of an unattributed github event" do
        event = create(:tool_event, organization: organization, user: nil, tool_name: "github", metadata: author_metadata)

        expect(serialized(serializer, event)["unmatchedAuthor"])
          .to eq("name" => "Line Valds", "login" => "linu-valds")
      end

      # Gated on user_id, not on the serialized user: an event masked in a single-project view
      # (AIX-861) still has a user_id, so its author can never surface here.
      it "is null for an attributed event" do
        event = create(:tool_event, organization: organization, user: user, tool_name: "github", metadata: author_metadata)

        expect(serialized(serializer, event)["unmatchedAuthor"]).to be_nil
      end

      it "is null for non-SCM tools" do
        event = create(:tool_event, organization: organization, user: nil, tool_name: "cursor", metadata: author_metadata)

        expect(serialized(serializer, event)["unmatchedAuthor"]).to be_nil
      end

      it "is null when the event carries no author" do
        event = create(:tool_event, organization: organization, user: nil, tool_name: "github", metadata: {})

        expect(serialized(serializer, event)["unmatchedAuthor"]).to be_nil
      end
    end
  end
end
