# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::UnattributedFolder do
  describe ".call" do
    let(:rows) do
      [
        { userId: "a", eventCount: 3, costUsd: 1.5 },
        { userId: "b", eventCount: 2, costUsd: 0.5 },
        { userId: "c", eventCount: 5, costUsd: 4.0 }
      ]
    end

    it "folds non-contributor rows into a single Unattributed row, summing numeric keys" do
      result = described_class.call(
        rows, Set.new(%w[a]),
        user_id_key: :userId, sum_keys: %i[eventCount costUsd],
        unattributed_overrides: { name: "Unattributed", email: nil }
      )

      expect(result).to eq([
        { userId: "a", eventCount: 3, costUsd: 1.5 },
        { userId: nil, eventCount: 7, costUsd: 4.5, name: "Unattributed", email: nil }
      ])
    end

    it "returns contributor rows unchanged with no Unattributed row when all are contributors" do
      result = described_class.call(
        rows, Set.new(%w[a b c]),
        user_id_key: :userId, sum_keys: %i[eventCount costUsd]
      )

      expect(result).to eq(rows)
    end

    it "preserves the project total: contributor sums + Unattributed = original total" do
      result = described_class.call(
        rows, Set.new(%w[b]),
        user_id_key: :userId, sum_keys: %i[eventCount costUsd]
      )

      expect(result.sum { |r| r[:eventCount] }).to eq(rows.sum { |r| r[:eventCount] })
      expect(result.sum { |r| r[:costUsd] }).to eq(rows.sum { |r| r[:costUsd] })
    end
  end
end
