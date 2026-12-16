# frozen_string_literal: true

require "rails_helper"

RSpec.describe Scm::FeatureRefExtractor do
  describe ".extract" do
    it "returns an empty array for non-hash or blank metadata" do
      expect(described_class.extract(nil)).to eq([])
      expect(described_class.extract({})).to eq([])
    end

    it "extracts a ref from a commit message" do
      meta = { "message" => "feat(api): [AIX-781] Add rollups" }
      expect(described_class.extract(meta)).to eq(%w[AIX-781])
    end

    it "extracts a ref from a PR title" do
      meta = { "pr_title" => "[AIX-640] Attribution badge polish" }
      expect(described_class.extract(meta)).to eq(%w[AIX-640])
    end

    it "returns ALL distinct refs across fields, first-seen order" do
      meta = {
        "message" => "Merge [AIX-512] into main; also touches AIX-512 and ABC-9",
        "pr_title" => "AIX-900: follow-up"
      }
      expect(described_class.extract(meta)).to eq(%w[AIX-512 ABC-9 AIX-900])
    end

    it "uppercases lowercase refs" do
      meta = { "message" => "fix: [aix-333] lowercase" }
      expect(described_class.extract(meta)).to eq(%w[AIX-333])
    end

    it "pulls the ref out of a merge-commit line without matching the PR number" do
      meta = { "message" => "Merge pull request #412 from feature/AIX-512-x" }
      expect(described_class.extract(meta)).to eq(%w[AIX-512])
    end

    context "with allowed_keys (connector-linked project)" do
      it "keeps only refs whose prefix is in the allowed set" do
        meta = { "message" => "[AIX-1] here; also OTHER-2 there" }
        expect(described_class.extract(meta, allowed_keys: %w[AIX])).to eq(%w[AIX-1])
      end

      it "is case-insensitive on the allowed keys" do
        meta = { "message" => "[aix-7] x" }
        expect(described_class.extract(meta, allowed_keys: %w[aix])).to eq(%w[AIX-7])
      end
    end

    context "without allowed_keys (generic + noise blocklist)" do
      it "drops common hyphen-number noise tokens" do
        meta = { "message" => "Encode as UTF-8 and hash with SHA-1 for AIX-5" }
        expect(described_class.extract(meta)).to eq(%w[AIX-5])
      end
    end
  end
end
