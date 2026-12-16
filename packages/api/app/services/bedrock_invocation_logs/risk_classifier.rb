# frozen_string_literal: true

module BedrockInvocationLogs
  class RiskClassifier
    SECRET_PATTERN_NAMES = %w[
      api_key aws_access_key aws_session_key aws_key aws_secret anthropic_key openai_key
      github_token slack_token jwt private_key
    ].freeze

    RISK_THRESHOLDS = { "critical" => 5, "high" => 3, "medium" => 1 }.freeze

    DEFAULT_PATTERNS = [
      { name: "aws_access_key", regex: "AKIA[0-9A-Z]{16}" },
      { name: "aws_session_key", regex: "ASIA[0-9A-Z]{16}" },
      { name: "github_token", regex: "gh[pousr]_[A-Za-z0-9_]{20,}" },
      { name: "anthropic_key", regex: '\bsk-ant-[A-Za-z0-9_\-]{20,}\b' },
      { name: "openai_key", regex: '\bsk-(?!ant-)[A-Za-z0-9_\-]{20,}\b' },
      { name: "slack_token", regex: 'xox[baprs]-[0-9A-Za-z\-]{10,}' },
      { name: "jwt", regex: 'eyJ[A-Za-z0-9_\-]*\.eyJ[A-Za-z0-9_\-]*\.[A-Za-z0-9_\-]*' },
      { name: "email", regex: '\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b' },
      { name: "phone", regex: '\+\d{1,3}[-.\s]?\d{2,4}[-.\s]?\d{2,4}[-.\s]?\d{2,6}\b' \
                               '|\(\d{3}\)[-.\s]?\d{3}[-.]?\d{4}\b' \
                               '|\b\d{3}[-.]?\d{3}[-.]?\d{4}\b' },
      { name: "ssn", regex: '\b\d{3}-\d{2}-\d{4}\b' },
      { name: "credit_card", regex: '\b\d{4}[-\s]?\d{4}[-\s]?\d{4}[-\s]?\d{4}\b' }
    ].freeze

    def self.call(*texts)
      new(texts).call
    end

    def initialize(texts)
      @content = Array(texts).compact.join("\n")
    end

    def call
      return none_result if @content.blank?

      detections = scan
      return none_result if detections.empty?

      score = detections.sum { |d| d[:weight] * d[:count] }
      { risk_level: risk_level_for(score), risk_score: score, categories: detections.map { |d| d[:category] }.uniq }
    end

    private

    def scan
      patterns.filter_map do |pattern|
        regex = safe_regex(pattern[:regex])
        next if regex.nil?

        matches = @content.scan(regex).uniq
        next if matches.empty?

        { category: category_for(pattern[:name]), count: matches.length, weight: weight_for(pattern[:name]) }
      end
    end

    def patterns
      policy = SanitizationPolicy.current
      db_patterns = Array(policy&.classification_rules&.dig("patterns")).filter_map do |p|
        { name: p["name"], regex: p["regex"] } if p["regex"].present?
      end

      db_patterns.presence || DEFAULT_PATTERNS
    end

    def safe_regex(pattern)
      Regexp.new(pattern, Regexp::IGNORECASE)
    rescue RegexpError => e
      Rails.logger.warn("[BedrockInvocationLogs::RiskClassifier] Skipping invalid pattern #{pattern}: #{e.message}")
      nil
    end

    def category_for(name)
      SECRET_PATTERN_NAMES.include?(name) ? "secrets" : "pii"
    end

    def weight_for(name)
      SECRET_PATTERN_NAMES.include?(name) ? 3 : 1
    end

    def risk_level_for(score)
      RISK_THRESHOLDS.each { |level, threshold| return level if score >= threshold }
      "low"
    end

    def none_result
      { risk_level: "none", risk_score: 0, categories: [] }
    end
  end
end
