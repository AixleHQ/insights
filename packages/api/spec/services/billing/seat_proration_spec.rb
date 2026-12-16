# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::SeatProration do
  describe ".call" do
    it "distributes the invoice evenly across the cycle days" do
      result = described_class.call(invoice_usd: 300.0,
                                    cycle_start: Date.new(2026, 6, 1),
                                    cycle_end: Date.new(2026, 6, 30))

      expect(result[:days_in_cycle]).to eq(30)
      expect(result[:daily_seat_cost_usd]).to eq(10.0)
      expect(result[:daily_series].length).to eq(30)
    end

    it "rescales so the daily series sums exactly to the invoice (drift absorbed)" do
      # 100 / 30 = 3.333... which cannot tile evenly; last day absorbs the remainder.
      result = described_class.call(invoice_usd: 100.0,
                                    cycle_start: Date.new(2026, 6, 1),
                                    cycle_end: Date.new(2026, 6, 30))

      expect(result[:daily_series].sum).to be_within(0.000001).of(100.0)
      expect(result[:rescaled_total_usd]).to eq(100.0)
    end

    it "handles a single-day cycle without dividing by zero" do
      result = described_class.call(invoice_usd: 45.0,
                                    cycle_start: Date.new(2026, 6, 15),
                                    cycle_end: Date.new(2026, 6, 15))

      expect(result[:days_in_cycle]).to eq(1)
      expect(result[:daily_seat_cost_usd]).to eq(45.0)
      expect(result[:daily_series].sum).to eq(45.0)
    end

    context "with per-day weights (AIX-844)" do
      let(:window) { { cycle_start: Date.new(2026, 10, 1), cycle_end: Date.new(2026, 10, 4) } }

      it "splits the invoice proportionally to the weights" do
        result = described_class.call(invoice_usd: 100.0, weights: [ 0, 1, 3, 0 ], **window)

        expect(result[:daily_series]).to eq([ 0.0, 25.0, 75.0, 0.0 ])
      end

      it "keeps the series summing exactly to the invoice and never bills a zero-weight day" do
        result = described_class.call(invoice_usd: 1.0, weights: [ 1, 0, 1, 1 ], **window)

        expect(result[:daily_series].sum).to eq(1.0)
        expect(result[:daily_series][1]).to eq(0.0)
      end

      it "falls back to an even split when every weight is zero" do
        result = described_class.call(invoice_usd: 40.0, weights: [ 0, 0, 0, 0 ], **window)

        expect(result[:daily_series]).to eq([ 10.0, 10.0, 10.0, 10.0 ])
      end
    end

    it "handles a mid-month cycle window" do
      result = described_class.call(invoice_usd: 160.0,
                                    cycle_start: Date.new(2026, 6, 15),
                                    cycle_end: Date.new(2026, 6, 30))

      expect(result[:days_in_cycle]).to eq(16)
      expect(result[:daily_series].sum).to be_within(0.000001).of(160.0)
    end
  end
end
