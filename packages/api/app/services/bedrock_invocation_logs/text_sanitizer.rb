# frozen_string_literal: true

module BedrockInvocationLogs
  class TextSanitizer
    REDACTION_PLACEHOLDER = "[REDACTED]"
    MASK_CHAR = "*"

    DEFAULT_PATTERNS = [
      { name: "aws_access_key", regex: "AKIA[0-9A-Z]{16}", action: "redact" },
      { name: "aws_session_key", regex: "ASIA[0-9A-Z]{16}", action: "redact" },
      { name: "github_token", regex: "gh[pousr]_[A-Za-z0-9_]{20,}", action: "redact" },
      { name: "anthropic_key", regex: '\bsk-ant-[A-Za-z0-9_\-]{20,}\b', action: "redact" },
      { name: "openai_key", regex: '\bsk-(?!ant-)[A-Za-z0-9_\-]{20,}\b', action: "redact" },
      { name: "slack_token", regex: 'xox[baprs]-[0-9A-Za-z\-]{10,}', action: "redact" },
      { name: "jwt", regex: 'eyJ[A-Za-z0-9_\-]*\.eyJ[A-Za-z0-9_\-]*\.[A-Za-z0-9_\-]*', action: "redact" },
      { name: "email", regex: '\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b', action: "mask" },
      { name: "phone", regex: '\+\d{1,3}[-.\s]?\d{2,4}[-.\s]?\d{2,4}[-.\s]?\d{2,6}\b' \
                               '|\(\d{3}\)[-.\s]?\d{3}[-.]?\d{4}\b' \
                               '|\b\d{3}[-.]?\d{3}[-.]?\d{4}\b', action: "redact" },
      { name: "ssn", regex: '\b\d{3}-\d{2}-\d{4}\b', action: "redact" },
      { name: "credit_card", regex: '\b\d{4}[-\s]?\d{4}[-\s]?\d{4}[-\s]?\d{4}\b', action: "redact" }
    ].freeze

    def self.call(text)
      new(text).call
    end

    def initialize(text)
      @text = text
    end

    def call
      return @text if @text.blank?

      rules.reduce(@text) { |sanitized, rule| apply_rule(sanitized, rule) }
    end

    private

    def rules
      policy = SanitizationPolicy.current
      return DEFAULT_PATTERNS unless policy

      db_rules = rules_from_policy(policy)
      db_rules.presence || DEFAULT_PATTERNS
    end

    def rules_from_policy(policy)
      patterns_by_name = Array(policy.classification_rules&.dig("patterns")).index_by { |p| p["name"] }

      Array(policy.sanitization_rules&.dig("actions")).filter_map do |action_config|
        pattern = patterns_by_name[action_config["pattern"]]
        next nil unless pattern&.dig("regex").present?

        {
          name: pattern["name"],
          regex: pattern["regex"],
          action: action_config["action"],
          replacement: action_config["replacement"],
          mask_char: action_config["mask_char"],
          visible_chars: action_config["visible_chars"]
        }
      end
    end

    def apply_rule(text, rule)
      return text if rule[:regex].blank?

      regex = Regexp.new(rule[:regex], Regexp::IGNORECASE)
      text.gsub(regex) { |match| apply_action(match, rule) }
    rescue RegexpError => e
      Rails.logger.warn("[BedrockInvocationLogs::TextSanitizer] Skipping invalid pattern #{rule[:name]}: #{e.message}")
      text
    end

    def apply_action(match, rule)
      case rule[:action]
      when "redact"
        rule[:replacement].presence || REDACTION_PLACEHOLDER
      when "mask"
        mask_value(match, mask_char: rule[:mask_char], visible_chars: rule[:visible_chars])
      when "hash"
        hash_value(match)
      when "truncate"
        truncate_value(match)
      else
        REDACTION_PLACEHOLDER
      end
    end

    def mask_value(value, mask_char: nil, visible_chars: nil)
      char = mask_char.presence || MASK_CHAR
      visible = visible_chars || [ value.length / 4, 2 ].min
      return char * value.length if (visible * 2) >= value.length

      value[0, visible] + (char * (value.length - (visible * 2))) + value[-visible, visible]
    end

    def hash_value(value)
      "[HASH:#{Digest::SHA256.hexdigest(value)[0, 12]}]"
    end

    def truncate_value(value)
      return value if value.length <= 4

      "#{value[0, 2]}...#{value[-2, 2]}"
    end
  end
end
