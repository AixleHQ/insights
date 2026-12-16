# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::OtlpAttributes do
  it "flattens scalars, int64 strings and structured values (FLOW-358)" do
    list = [
      { "key" => "s", "value" => { "stringValue" => "x" } },
      { "key" => "i", "value" => { "intValue" => "155" } },
      { "key" => "d", "value" => { "doubleValue" => 0.5 } },
      { "key" => "b", "value" => { "boolValue" => true } },
      { "key" => "a", "value" => { "arrayValue" => { "values" => [ { "stringValue" => "stop" } ] } } },
      { "key" => "k", "value" => { "kvlistValue" => { "values" => [ { "key" => "n", "value" => { "intValue" => "2" } } ] } } }
    ]

    expect(described_class.to_h(list)).to eq("s" => "x", "i" => 155, "d" => 0.5, "b" => true,
                                             "a" => [ "stop" ], "k" => { "n" => 2 })
  end

  it "never lets a structured value into the stored copy" do
    entry = { "key" => "gen_ai.response.finish_reasons", "value" => { "arrayValue" => { "values" => [ { "stringValue" => "stop" } ] } } }

    expect(AixleFlow::ContentFilter.filter_attribute_list([ entry ])).to eq([])
  end
end
