# frozen_string_literal: true

require "rails_helper"

RSpec.describe ExportRowLimit do
  describe ".max_rows" do
    it "defaults to 25,000 when unset or blank" do
      expect(described_class.max_rows(nil)).to eq(25_000)
      expect(described_class.max_rows("")).to eq(25_000)
    end

    it "uses a positive integer override" do
      expect(described_class.max_rows("50000")).to eq(50_000)
      expect(described_class.max_rows(" 10000 ")).to eq(10_000)
    end

    it "falls back to the default for zero, negative or non-numeric values" do
      %w[0 -5 abc 12.5].each do |bad|
        expect(described_class.max_rows(bad)).to eq(25_000)
      end
    end
  end
end
