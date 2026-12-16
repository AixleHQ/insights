require "rails_helper"

RSpec.describe FlowPairingCode, type: :model do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:deployment) { create(:flow_deployment) }

  describe ".issue!" do
    it "returns a record and an XXXX-XXXX Crockford code, storing only a hash" do
      record, code = described_class.issue!(organization: organization, user: user)

      expect(code).to match(/\A[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}\z/)
      expect(record.code_hash).to eq(Digest::SHA256.hexdigest(code.delete("-")))
      expect(record.attributes.values.map(&:to_s)).not_to include(code, code.delete("-"))
      expect(record.expires_at).to be_within(1.minute).of(15.minutes.from_now)
      expect(record.issued_by_user).to eq(user)
    end

    it "keeps earlier unexpired codes valid when a new one is issued" do
      _first, first_code = described_class.issue!(organization: organization, user: user)
      described_class.issue!(organization: organization, user: user)

      expect(described_class.redeem!(first_code, deployment: deployment)).to eq(organization)
    end
  end

  describe ".redeem!" do
    let!(:issued) { described_class.issue!(organization: organization, user: user) }
    let(:record) { issued.first }
    let(:code) { issued.last }

    it "returns the organization and marks the code redeemed by the deployment" do
      expect(described_class.redeem!(code, deployment: deployment)).to eq(organization)

      record.reload
      expect(record.redeemed_at).to be_present
      expect(record.redeemed_by_flow_deployment).to eq(deployment)
    end

    it "refuses a second redemption" do
      described_class.redeem!(code, deployment: deployment)

      expect { described_class.redeem!(code, deployment: deployment) }.to raise_error(described_class::InvalidCode)
    end

    it "refuses an expired code" do
      travel_to(16.minutes.from_now) do
        expect { described_class.redeem!(code, deployment: deployment) }.to raise_error(described_class::InvalidCode)
      end
    end

    it "redeems within the 15 minute window" do
      travel_to(14.minutes.from_now) do
        expect(described_class.redeem!(code, deployment: deployment)).to eq(organization)
      end
    end

    it "refuses an unknown code" do
      expect { described_class.redeem!("ZZZZ-ZZZZ", deployment: deployment) }.to raise_error(described_class::InvalidCode)
    end

    it "refuses a code for a deactivated organization" do
      organization.update!(is_active: false)

      expect { described_class.redeem!(code, deployment: deployment) }.to raise_error(described_class::InvalidCode)
      expect(record.reload.redeemed_at).to be_nil
    end

    it "still redeems when the issuer was removed from the organization" do
      create(:organization_membership, user: user, organization: organization, role: "owner")
      user.organization_memberships.delete_all

      expect(described_class.redeem!(code, deployment: deployment)).to eq(organization)
      expect(record.reload.issued_by_user_id).to eq(user.id)
    end

    it "accepts the code lowercase, without the dash, with whitespace and with look-alike characters" do
      variants = [
        ->(c) { c.downcase },
        ->(c) { c.delete("-") },
        ->(c) { "  #{c}  " },
        ->(c) { c.delete("-").downcase.insert(4, " ") },
        ->(c) { c.tr("1", "l").tr("0", "o") }
      ]

      variants.each do |variant|
        fresh_record, fresh_code = described_class.issue!(organization: organization, user: user)

        expect(described_class.redeem!(variant.call(fresh_code), deployment: deployment)).to eq(organization)
        expect(fresh_record.reload.redeemed_at).to be_present
      end
    end

    it "treats I and L as 1 and O as 0" do
      expect(described_class.normalize("oilo-ilo1")).to eq("01101101")
    end

    it "rejects wrong length, bad characters and non-strings with the same error" do
      [ "ABC", "ABCD-EFGH9", "ABCD-EFG!", "UUUU-UUUU", nil, 12345678, [ "ABCD-EFGH" ], {} ].each do |bad|
        expect { described_class.redeem!(bad, deployment: deployment) }.to raise_error(described_class::InvalidCode)
      end
    end
  end

  describe "concurrent redemption" do
    it "lets exactly one of two threads redeem the same code" do
      _record, code = described_class.issue!(organization: organization, user: user)
      other = create(:flow_deployment)
      results = Queue.new

      threads = [ deployment, other ].map do |dep|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ActiveRecord::Base.transaction { described_class.redeem!(code, deployment: dep) }
            results << :ok
          rescue described_class::InvalidCode
            results << :invalid
          end
        end
      end
      threads.each(&:join)

      outcomes = Array.new(2) { results.pop }
      expect(outcomes.sort).to eq(%i[invalid ok])
    end
  end
end
