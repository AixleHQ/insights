# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::CorrelationService do
  let(:organization) { create(:organization) }
  let(:member) { create(:user, email: "member@example.com") }
  let!(:membership) { create(:organization_membership, user: member, organization: organization) }

  describe ".correlate" do
    it "matches on direct user_id at confidence 1.0" do
      result = described_class.correlate(
        organization: organization,
        event_data: { user_id: member.id }
      )

      expect(result).to eq(user: member, confidence: 1.0, correlation_method: "direct_user_id")
    end

    it "matches on email at confidence 0.95" do
      result = described_class.correlate(
        organization: organization,
        event_data: { email: member.email.upcase }
      )

      expect(result).to eq(user: member, confidence: 0.95, correlation_method: "email")
    end

    it "matches on tool_account (external_user_id) at confidence 0.9" do
      user_tool_account = create(:user_tool_account,
                                  organization_membership: membership,
                                  tool_name: "github_copilot",
                                  external_user_id: "gh-12345")

      result = described_class.correlate(
        organization: organization,
        event_data: { tool_name: "github_copilot", external_user_id: user_tool_account.external_user_id }
      )

      expect(result).to eq(user: member, confidence: 0.9, correlation_method: "tool_account")
    end

    it "picks the earliest link when a connector identity is linked to several members" do
      later_member = create(:user)
      later_membership = create(:organization_membership, user: later_member, organization: organization)
      create(:user_tool_account, organization_membership: later_membership, tool_name: "github",
                                 external_user_id: "octocat", created_at: 1.day.ago)
      build(:user_tool_account, organization_membership: membership, tool_name: "github",
                                external_user_id: "octocat", connection_state: "active",
                                created_at: 2.days.ago).save!(validate: false)

      result = described_class.correlate(
        organization: organization,
        event_data: { tool_name: "github", external_user_id: "octocat" }
      )

      expect(result[:user]).to eq(member)
    end

    it "matches on git_author_email at confidence 0.85" do
      result = described_class.correlate(
        organization: organization,
        event_data: { git_author_email: member.email.upcase }
      )

      expect(result).to eq(user: member, confidence: 0.85, correlation_method: "git_email")
    end

    it "matches on machine_id via a prior attributed event at confidence 0.7" do
      create(:tool_event, organization: organization, user: member,
             metadata: { "machine_id" => "machine-abc" })

      result = described_class.correlate(
        organization: organization,
        event_data: { machine_id: "machine-abc" }
      )

      expect(result).to eq(user: member, confidence: 0.7, correlation_method: "machine_id")
    end

    it "matches on ip_address via a recent attributed event at confidence 0.5" do
      create(:tool_event, organization: organization, user: member, occurred_at: 1.hour.ago,
             metadata: { "ip_address" => "10.0.0.1" })

      result = described_class.correlate(
        organization: organization,
        event_data: { ip_address: "10.0.0.1" }
      )

      expect(result).to eq(user: member, confidence: 0.5, correlation_method: "ip_address")
    end

    it "returns no user and zero confidence when nothing matches" do
      result = described_class.correlate(
        organization: organization,
        event_data: { email: "nobody@example.com" }
      )

      expect(result).to eq(user: nil, confidence: 0, correlation_method: nil)
    end

    it "reports the strategy that actually matched, not the highest-tier field merely present" do
      result = described_class.correlate(
        organization: organization,
        event_data: {
          external_user_id: "unresolvable-external-id",
          git_author_email: member.email
        }
      )

      expect(result).to eq(user: member, confidence: 0.85, correlation_method: "git_email")
    end

    it "tries strategies in descending confidence order and stops at the first match" do
      result = described_class.correlate(
        organization: organization,
        event_data: { user_id: member.id, email: "someone-else@example.com" }
      )

      expect(result[:correlation_method]).to eq("direct_user_id")
    end
  end

  describe ".member_by_email" do
    it "finds an organization member case-insensitively, ignoring surrounding whitespace" do
      expect(described_class.member_by_email(organization, "  Member@Example.COM ")).to eq(member)
    end

    it "does not match a user who belongs to another organization only" do
      outsider = create(:user, email: "outsider@example.com")
      create(:organization_membership, user: outsider, organization: create(:organization))

      expect(described_class.member_by_email(organization, outsider.email)).to be_nil
    end

    it "returns nil for a blank email" do
      expect(described_class.member_by_email(organization, " ")).to be_nil
      expect(described_class.member_by_email(organization, nil)).to be_nil
    end
  end

  describe ".correlate_unattributed" do
    context "with an org viewer (FR-23)" do
      let(:viewer) { create(:user, email: "viewer@example.com") }

      before { create(:organization_membership, :viewer, user: viewer, organization: organization) }

      it "never attributes an OTLP event to the viewer, nor stamps a candidate" do
        event = create(:tool_event, organization: organization, user: nil, ingest_channel: "otlp",
                       metadata: { "user_email" => viewer.email })

        results = described_class.correlate_unattributed(organization: organization)

        expect(results[:correlated]).to eq(0)
        expect(event.reload.user_id).to be_nil
        expect(event.metadata["candidate_user_id"]).to be_nil
      end

      it "does not attribute an OTLP event by a machine_id seen on the viewer's older events" do
        create(:tool_event, organization: organization, user: viewer, metadata: { "machine_id" => "m-1" })
        event = create(:tool_event, organization: organization, user: nil, ingest_channel: "otlp",
                       metadata: { "machine_id" => "m-1" })

        described_class.correlate_unattributed(organization: organization)

        expect(event.reload.user_id).not_to eq(viewer.id)
        expect(event.metadata["candidate_user_id"]).to be_nil
      end

      it "attributes an OTLP event carrying a member's email (control)" do
        event = create(:tool_event, organization: organization, user: nil, ingest_channel: "otlp",
                       metadata: { "user_email" => member.email })

        described_class.correlate_unattributed(organization: organization)

        expect(event.reload.user_id).to eq(member.id)
      end

      it "keeps today's behaviour for provider_sync events (assumption A1)" do
        event = create(:tool_event, organization: organization, user: nil, ingest_channel: "provider_sync",
                       metadata: { "user_email" => viewer.email })

        described_class.correlate_unattributed(organization: organization)

        expect(event.reload.user_id).to eq(viewer.id)
      end
    end

    it "resolves the user from Aixle Flow's user_email metadata key (AIX-789)" do
      event = create(:tool_event, organization: organization, user: nil,
                     metadata: { "user_email" => member.email.upcase })

      results = described_class.correlate_unattributed(organization: organization)

      expect(results[:correlated]).to eq(1)
      expect(event.reload.user_id).to eq(member.id)
      expect(event.metadata["correlation_method"]).to eq("email")
    end

    it "correlates the whole lookback window in one run, across batches" do
      events = Array.new(3) do |i|
        create(:tool_event, organization: organization, user: nil, occurred_at: (i + 1).days.ago,
               metadata: { "email" => member.email })
      end

      results = described_class.correlate_unattributed(organization: organization, batch_size: 1)

      expect(results[:correlated]).to eq(3)
      events.each { |e| expect(e.reload.user_id).to eq(member.id) }
    end

    it "narrows a wider window to one ingest_channel (AIX-830 billing pass)" do
      billing = create(:tool_event, organization: organization, user: nil, ingest_channel: "provider_sync",
                       occurred_at: 40.days.ago, metadata: { "email" => member.email })
      otlp = create(:tool_event, organization: organization, user: nil, ingest_channel: "otlp",
                    occurred_at: 40.days.ago, metadata: { "email" => member.email })

      described_class.correlate_unattributed(organization: organization, since: 90.days.ago,
                                             ingest_channel: "provider_sync")

      expect(billing.reload.user_id).to eq(member.id)
      expect(otlp.reload.user_id).to be_nil
    end

    it "leaves events older than the lookback window alone" do
      old_event = create(:tool_event, organization: organization, user: nil, occurred_at: 8.days.ago,
                         metadata: { "email" => member.email })

      results = described_class.correlate_unattributed(organization: organization)

      expect(results[:correlated]).to eq(0)
      expect(old_event.reload.user_id).to be_nil
    end

    it "merges its markers into metadata without dropping keys other writers set" do
      event = create(:tool_event, organization: organization, user: nil,
                     metadata: { "email" => member.email, "risk_level" => "low" })
      allow(described_class).to receive(:correlate).and_wrap_original do |original, **args|
        ToolEvent.where(id: event.id).update_all(%q(metadata = metadata || '{"dedup_checked": true}'::jsonb))
        original.call(**args)
      end

      described_class.correlate_unattributed(organization: organization)

      expect(event.reload.metadata).to include(
        "risk_level" => "low", "dedup_checked" => true, "correlation_method" => "email"
      )
    end

    it "looks each distinct identifier up once per run" do
      create_list(:tool_event, 3, organization: organization, user: nil, metadata: { "email" => member.email })
      allow(described_class).to receive(:correlate).and_call_original

      described_class.correlate_unattributed(organization: organization)

      expect(described_class).to have_received(:correlate).once
    end

    context "project attribution by Aixle Flow's project_name (AIX-789)" do
      let!(:project) { create(:project, organization: organization, name: "Aixle Flow") }

      it "sets project_id and a marker on an event whose user is already known" do
        event = create(:tool_event, organization: organization, user: member,
                       metadata: { "project_name" => "aixle flow" })

        results = described_class.correlate_unattributed(organization: organization)

        event.reload
        expect(event.project_id).to eq(project.id)
        expect(event.metadata["project_correlation_method"]).to eq("project_name")
        expect(results).to include(projects_correlated: 1, correlated: 0, failed: 0)
      end

      it "resolves user and project on the same event" do
        event = create(:tool_event, organization: organization, user: nil,
                       metadata: { "user_email" => member.email, "project_name" => "Aixle Flow" })

        described_class.correlate_unattributed(organization: organization)

        event.reload
        expect(event.user_id).to eq(member.id)
        expect(event.project_id).to eq(project.id)
      end

      it "sets the project even when the user stays unresolved" do
        event = create(:tool_event, organization: organization, user: nil,
                       metadata: { "project_name" => "Aixle Flow" })

        described_class.correlate_unattributed(organization: organization)

        expect(event.reload.project_id).to eq(project.id)
        expect(event.user_id).to be_nil
      end

      it "never overwrites a project that is already set" do
        other = create(:project, organization: organization)
        event = create(:tool_event, organization: organization, user: member, project: other,
                       metadata: { "project_name" => "Aixle Flow" })

        described_class.correlate_unattributed(organization: organization)

        expect(event.reload.project_id).to eq(other.id)
      end

      it "leaves the project unset when two organization projects share the name" do
        create(:project, organization: organization, name: "AIXLE FLOW")
        event = create(:tool_event, organization: organization, user: member,
                       metadata: { "project_name" => "Aixle Flow" })

        results = described_class.correlate_unattributed(organization: organization)

        expect(event.reload.project_id).to be_nil
        expect(event.metadata).not_to have_key("project_correlation_method")
        expect(results[:projects_correlated]).to eq(0)
      end
    end

    context "git_author_email correlation (no email metadata match, so this strategy is reached)" do
      def git_event(git_author_email:, occurred_at: Time.current)
        create(:tool_event, organization: organization, user: nil, occurred_at: occurred_at,
               tool_name: "github", event_type: "commit",
               metadata: { "git_author_email" => git_author_email })
      end

      it "attributes by direct email match against git_author_email without raising" do
        event = git_event(git_author_email: member.email)

        results = described_class.correlate_unattributed(organization: organization)

        expect(results[:correlated]).to eq(1)
        expect(event.reload.user_id).to eq(member.id)
        expect(event.metadata["correlation_method"]).to eq("git_email")
      end

      it "does not raise and leaves the event unattributed when no member matches the git email" do
        event = git_event(git_author_email: "nobody@example.com")

        results = nil
        expect { results = described_class.correlate_unattributed(organization: organization) }.not_to raise_error

        expect(results[:failed]).to eq(1)
        expect(event.reload.user_id).to be_nil
      end

      it "does not abort correlation for other events in the batch" do
        unmatched = git_event(git_author_email: "nobody@example.com", occurred_at: 1.hour.ago)
        matched = create(:tool_event, organization: organization, user: nil, occurred_at: Time.current,
                         metadata: { "email" => member.email })

        results = described_class.correlate_unattributed(organization: organization)

        expect(results[:correlated]).to eq(1)
        expect(matched.reload.user_id).to eq(member.id)
        expect(unmatched.reload.user_id).to be_nil
      end
    end

    it "auto-assigns and clears any stale candidate when confidence meets the threshold" do
      event = create(:tool_event, organization: organization, user: nil,
                      metadata: { "email" => member.email, "candidate_user_id" => "stale-id" })

      results = described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

      event.reload
      expect(event.user_id).to eq(member.id)
      expect(event.metadata["correlation_method"]).to eq("email")
      expect(event.metadata["correlation_confidence"]).to eq(0.95)
      expect(event.metadata["candidate_user_id"]).to be_nil
      expect(results).to eq(correlated: 1, failed: 0, projects_correlated: 0)
    end

    it "records a candidate without assigning when confidence is below the threshold" do
      create(:tool_event, organization: organization, user: member, occurred_at: 1.hour.ago,
             metadata: { "ip_address" => "10.0.0.1" })
      event = create(:tool_event, organization: organization, user: nil,
                      metadata: { "ip_address" => "10.0.0.1" })

      results = described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

      event.reload
      expect(event.user_id).to be_nil
      expect(event.metadata["correlation_method"]).to eq("ip_address")
      expect(event.metadata["correlation_confidence"]).to eq(0.5)
      expect(event.metadata["candidate_user_id"]).to eq(member.id.to_s)
      expect(results).to eq(correlated: 0, failed: 1, projects_correlated: 0)
    end

    it "leaves metadata untouched when no strategy matches" do
      event = create(:tool_event, organization: organization, user: nil, metadata: {})

      results = described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

      event.reload
      expect(event.user_id).to be_nil
      expect(event.metadata).to eq({})
      expect(results).to eq(correlated: 0, failed: 1, projects_correlated: 0)
    end

    describe "resolving a tier-1-captured identifier once it's linked via UserToolAccount" do
      it "resolves a github_author_login event once linked" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "github", external_user_id: "octocat")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "github",
                        metadata: { "github_author_login" => "octocat" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        event.reload
        expect(event.user_id).to eq(member.id)
        expect(event.metadata["correlation_method"]).to eq("tool_account")
      end

      it "resolves a noreply github commit without github_author_login via the login in the email" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "github", external_user_id: "octodev")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "github",
                        metadata: { "git_author_email" => "58302710+octodev@users.noreply.github.com" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        event.reload
        expect(event.user_id).to eq(member.id)
        expect(event.metadata["correlation_method"]).to eq("tool_account")
      end

      it "matches github logins case-insensitively" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "github", external_user_id: "Octodev")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "github",
                        metadata: { "github_author_login" => "octodev" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        expect(event.reload.user_id).to eq(member.id)
      end

      it "does not apply the noreply fallback to non-github tools" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "gitlab", external_user_id: "octodev")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "gitlab",
                        metadata: { "git_author_email" => "58302710+octodev@users.noreply.github.com" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        expect(event.reload.user_id).to be_nil
      end

      it "resolves a bitbucket_author_account_id event once linked" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "bitbucket", external_user_id: "557058:abc-123")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "bitbucket",
                        metadata: { "bitbucket_author_account_id" => "557058:abc-123" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        expect(event.reload.user_id).to eq(member.id)
      end

      it "resolves a Linear assignee_id event once linked" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "linear", external_user_id: "linear-user-abc")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "linear",
                        metadata: { "assignee_id" => "linear-user-abc" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        expect(event.reload.user_id).to eq(member.id)
      end

      it "resolves a jira_assignee_account_id event once linked" do
        create(:user_tool_account, organization_membership: membership,
               tool_name: "jira", external_user_id: "jira-account-id-xyz")
        event = create(:tool_event, organization: organization, user: nil, tool_name: "jira",
                        metadata: { "jira_assignee_account_id" => "jira-account-id-xyz" })

        described_class.correlate_unattributed(organization: organization, min_confidence: 0.7)

        expect(event.reload.user_id).to eq(member.id)
      end
    end
  end

  # bedrock_api is a staging-only tool_name (AIX-535); the local test DB may carry the
  # enum value while CI's structure.sql does not. Skip the enum-dependent examples when the
  # live enum lacks it so the suite is green in both worlds.
  def bedrock_enum_present?
    ToolEvent.connection.select_values(<<~SQL).include?("bedrock_api")
      SELECT e.enumlabel FROM pg_enum e
      JOIN pg_type t ON t.oid = e.enumtypid
      WHERE t.typname = 'tool_name'
    SQL
  end

  let(:arn) { "arn:aws:sts::123456789012:assumed-role/<AWS_PROFILE>-dev/jane.doe" }

  describe "Bedrock ARN identity extraction" do
    it "uses metadata.identity_arn as the tool-account external id for bedrock_api events" do
      event = build(:tool_event, user: nil, tool_name: "anthropic_api",
                    metadata: { "identity_arn" => arn })
      # Force the bedrock branch without depending on the enum by stubbing tool_name.
      allow(event).to receive(:tool_name).and_return("bedrock_api")

      data = described_class.send(:extract_event_data, event)
      expect(data[:external_user_id]).to eq(arn)
    end

    it "does not derive external_user_id from identity_arn for non-bedrock tools" do
      event = build(:tool_event, user: nil, tool_name: "anthropic_api",
                    metadata: { "identity_arn" => arn })

      data = described_class.send(:extract_event_data, event)
      expect(data[:external_user_id]).to be_nil
    end

    it "prefers an explicit external_user_id over identity_arn" do
      event = build(:tool_event, user: nil, tool_name: "anthropic_api",
                    metadata: { "identity_arn" => arn, "external_user_id" => "explicit-id" })
      allow(event).to receive(:tool_name).and_return("bedrock_api")

      data = described_class.send(:extract_event_data, event)
      expect(data[:external_user_id]).to eq("explicit-id")
    end
  end

  describe "binding a Bedrock ARN through the tool-account ladder step" do
    it "correlates to the User behind a matching UserToolAccount(bedrock_api, arn)" do
      skip "bedrock_api not in local tool_name enum" unless bedrock_enum_present?

      create(:user_tool_account, organization_membership: membership,
             tool_name: "bedrock_api", external_user_id: arn)

      result = described_class.correlate(
        organization: organization,
        event_data: { tool_name: "bedrock_api", external_user_id: arn }
      )

      expect(result[:user]).to eq(member)
      expect(result[:correlation_method]).to eq("tool_account")
      expect(result[:confidence]).to be >= 0.7
    end

    it "stays unattributed when no UserToolAccount maps the ARN" do
      skip "bedrock_api not in local tool_name enum" unless bedrock_enum_present?

      result = described_class.correlate(
        organization: organization,
        event_data: { tool_name: "bedrock_api", external_user_id: arn }
      )

      expect(result[:user]).to be_nil
      expect(result[:confidence]).to eq(0)
    end
  end

  describe "end-to-end via correlate_unattributed (real bedrock_api events)" do
    it "binds a bedrock_api event to the mapped User and stays null otherwise" do
      skip "bedrock_api not in local tool_name enum" unless bedrock_enum_present?

      create(:user_tool_account, organization_membership: membership,
             tool_name: "bedrock_api", external_user_id: arn)

      bound = create(:tool_event, organization: organization, user: nil, tool_name: "bedrock_api",
                     model: "claude-sonnet-4", metadata: { "identity_arn" => arn },
                     occurred_at: 1.hour.ago)
      unmapped = create(:tool_event, organization: organization, user: nil, tool_name: "bedrock_api",
                        model: "claude-sonnet-4",
                        metadata: { "identity_arn" => "arn:aws:sts::123456789012:assumed-role/x/nobody" },
                        occurred_at: 1.hour.ago)

      described_class.correlate_unattributed(organization: organization)

      expect(bound.reload.user_id).to eq(member.id)
      expect(unmapped.reload.user_id).to be_nil
    end
  end

  describe "binding an OpenRouter event through the tool-account ladder step (AIX-719 A4)" do
    let(:external_user_id) { "dev-42" }

    it "uses the explicit metadata.external_user_id for openrouter_api events" do
      event = build(:tool_event, user: nil, tool_name: "openrouter_api",
                    metadata: { "external_user_id" => external_user_id })

      data = described_class.send(:extract_event_data, event)
      expect(data[:external_user_id]).to eq(external_user_id)
    end

    it "correlates to the User behind a matching UserToolAccount(openrouter_api, user.id)" do
      create(:user_tool_account, organization_membership: membership,
             tool_name: "openrouter_api", external_user_id: external_user_id)

      result = described_class.correlate(
        organization: organization,
        event_data: { tool_name: "openrouter_api", external_user_id: external_user_id }
      )

      expect(result[:user]).to eq(member)
      expect(result[:correlation_method]).to eq("tool_account")
      expect(result[:confidence]).to be >= 0.7
    end

    it "binds a real openrouter_api event end-to-end and stays null when unmapped" do
      create(:user_tool_account, organization_membership: membership,
             tool_name: "openrouter_api", external_user_id: external_user_id)

      bound = create(:tool_event, organization: organization, user: nil, tool_name: "openrouter_api",
                     model: "openai/gpt-4o", metadata: { "external_user_id" => external_user_id },
                     occurred_at: 1.hour.ago)
      unmapped = create(:tool_event, organization: organization, user: nil, tool_name: "openrouter_api",
                        model: "openai/gpt-4o", metadata: { "external_user_id" => "nobody" },
                        occurred_at: 1.hour.ago)

      described_class.correlate_unattributed(organization: organization)

      expect(bound.reload.user_id).to eq(member.id)
      expect(unmapped.reload.user_id).to be_nil
    end

    it "prefers email over tool-account when the event carries an email hint" do
      event_email_user = create(:user, email: "dev@acme.com")
      create(:organization_membership, user: event_email_user, organization: organization)

      result = described_class.correlate(
        organization: organization,
        event_data: { tool_name: "openrouter_api", email: "dev@acme.com", external_user_id: external_user_id }
      )

      expect(result[:user]).to eq(event_email_user)
      expect(result[:correlation_method]).to eq("email")
    end
  end
end
