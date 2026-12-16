# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::PromptText do
  it "drops the context Copilot CLI puts around the user's message (staging, 2026-12-07)" do
    text = "<current_datetime>2026-12-07T10:34:12.000Z</current_datetime>\n\nwie geht's?\n\n" \
           "<system_reminder>\n<context_window>Tokens used: 1200</context_window>\n</system_reminder>"

    expect(described_class.clean(text)).to eq("wie geht's?")
  end

  it "unwraps Grok's user_query block (staging, 2026-12-07)" do
    expect(described_class.clean("<user_query>\nbonjour ca va?\n</user_query>")).to eq("bonjour ca va?")
  end

  it "keeps markup the user typed, blocks in the middle and two wrapped parts" do
    expect(described_class.clean("use <b>bold</b>")).to eq("use <b>bold</b>")
    expect(described_class.clean("fix <system_reminder>a</system_reminder> this"))
      .to eq("fix <system_reminder>a</system_reminder> this")
    expect(described_class.clean("<user_query>a</user_query> and <user_query>b</user_query>"))
      .to eq("<user_query>a</user_query> and <user_query>b</user_query>")
  end

  it "returns a prompt that is only context unchanged, and leaves non-strings alone" do
    expect(described_class.clean("<system_reminder>only</system_reminder>")).to eq("<system_reminder>only</system_reminder>")
    expect(described_class.clean(nil)).to be_nil
  end
end
