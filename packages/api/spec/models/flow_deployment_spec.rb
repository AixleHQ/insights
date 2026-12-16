require "rails_helper"

RSpec.describe FlowDeployment, type: :model do
  describe ".register!" do
    it "returns the deployment and a raw secret, storing only the SHA-256 digest" do
      deployment, raw_secret = described_class.register!(name: "Hosted Flow", kind: "hosted")

      expect(deployment).to be_persisted
      expect(raw_secret).to be_present
      expect(deployment.secret_hash).to eq(Digest::SHA256.hexdigest(raw_secret))
      expect(deployment.attributes.values.compact.map(&:to_s)).not_to include(raw_secret)
    end

    it "rejects an unknown kind" do
      expect { described_class.register!(name: "x", kind: "cloud") }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe ".authenticate" do
    let!(:registered) { described_class.register!(name: "Hosted Flow", kind: "hosted") }
    let(:deployment) { registered.first }
    let(:secret) { registered.last }

    it "accepts the current secret" do
      expect(described_class.authenticate(deployment.id, secret)).to eq(deployment)
    end

    it "rejects a wrong secret" do
      expect(described_class.authenticate(deployment.id, "wrong")).to be_nil
    end

    it "rejects an unknown or malformed id" do
      expect(described_class.authenticate(SecureRandom.uuid, secret)).to be_nil
      expect(described_class.authenticate("not-a-uuid", secret)).to be_nil
      expect(described_class.authenticate(nil, secret)).to be_nil
    end

    it "rejects an empty secret" do
      expect(described_class.authenticate(deployment.id, "")).to be_nil
    end

    it "rejects a disabled deployment" do
      deployment.disable!
      expect(described_class.authenticate(deployment.id, secret)).to be_nil
    end

    it "authenticates again after enable!" do
      deployment.disable!
      deployment.enable!
      expect(described_class.authenticate(deployment.id, secret)).to eq(deployment)
    end

    context "after rotation" do
      let!(:new_secret) { deployment.rotate_secret! }

      it "accepts the new secret" do
        expect(described_class.authenticate(deployment.id, new_secret)).to eq(deployment)
      end

      it "accepts the previous secret within the 24 hour grace" do
        travel_to(23.hours.from_now) do
          expect(described_class.authenticate(deployment.id, secret)).to eq(deployment)
        end
      end

      it "rejects the previous secret after the grace" do
        travel_to(25.hours.from_now) do
          expect(described_class.authenticate(deployment.id, secret)).to be_nil
          expect(described_class.authenticate(deployment.id, new_secret)).to eq(deployment)
        end
      end

      it "keeps only one previous hash when rotated twice within 24 hours" do
        third = deployment.rotate_secret!

        expect(described_class.authenticate(deployment.id, secret)).to be_nil
        expect(described_class.authenticate(deployment.id, new_secret)).to eq(deployment)
        expect(described_class.authenticate(deployment.id, third)).to eq(deployment)
      end
    end
  end

  describe "#rotate_secret!" do
    it "returns a new raw secret and stores only its hash" do
      deployment, old_secret = described_class.register!(name: "Hosted Flow", kind: "hosted")
      new_secret = deployment.rotate_secret!

      expect(new_secret).not_to eq(old_secret)
      expect(deployment.secret_hash).to eq(Digest::SHA256.hexdigest(new_secret))
      expect(deployment.previous_secret_hash).to eq(Digest::SHA256.hexdigest(old_secret))
      expect(deployment.previous_secret_expires_at).to be_within(1.minute).of(24.hours.from_now)
    end
  end
end
