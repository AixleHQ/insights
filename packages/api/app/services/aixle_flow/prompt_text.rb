# frozen_string_literal: true

module AixleFlow
  # What the user typed, out of a prompt as an agent records it (FLOW-358 task 09).
  #
  # Agents add their own context to the user's message before they log it: Copilot CLI
  # puts `<current_datetime>` before it and `<system_reminder>` after it; Grok wraps the
  # whole prompt in `<user_query>`. Seen on staging with Flow's relayed records.
  #
  #   PromptText.clean("<current_datetime>…</current_datetime>\n\nhi\n\n<system_reminder>…</system_reminder>")
  #     # => "hi"
  #   PromptText.clean("<user_query>\nhi\n</user_query>") # => "hi"
  #
  # Only the named blocks, and only at the start or the end: markup the user typed, or a
  # block in the middle of the text, is kept. A prompt that is nothing but context comes
  # back unchanged, so a record never loses all its text.
  module PromptText
    module_function

    CONTEXT_TAGS = %w[
      current_datetime system_reminder system-reminder context_window environment_details
      environment_context user_info additional_data reminder_instructions
    ].freeze
    WRAPPER_TAGS = %w[user_query user_request].freeze

    TAG = /(?<tag>#{Regexp.union(CONTEXT_TAGS).source})/
    LEADING_BLOCK = /\A\s*<#{TAG.source}>.*?<\/\k<tag>>/m
    TRAILING_BLOCK = /<#{TAG.source}>(?:(?!<\k<tag>>).)*?<\/\k<tag>>\s*\z/m
    WRAPPED = /\A\s*<(?<tag>#{Regexp.union(WRAPPER_TAGS).source})>(?<inner>(?:(?!<\/?\k<tag>>).)*)<\/\k<tag>>\s*\z/m

    def clean(text)
      return text unless text.is_a?(String)

      stripped = strip_context(text)
      stripped = Regexp.last_match(:inner) if stripped.match(WRAPPED)
      stripped = stripped.strip
      stripped.empty? ? text : stripped
    end

    def strip_context(text)
      text = text.sub(LEADING_BLOCK, "") while text.match?(LEADING_BLOCK)
      text = text.sub(TRAILING_BLOCK, "") while text.match?(TRAILING_BLOCK)
      text
    end
  end
end
