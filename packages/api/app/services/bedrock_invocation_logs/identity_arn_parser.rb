# frozen_string_literal: true

module BedrockInvocationLogs
  class IdentityArnParser
    ASSUMED_ROLE_PATTERN = %r{\Aarn:aws:sts::\d+:assumed-role/[^/]+/(?<session_name>.+)\z}.freeze

    def self.call(identity_arn)
      return nil if identity_arn.blank?

      session_name = ASSUMED_ROLE_PATTERN.match(identity_arn)&.[](:session_name)
      return log_and_skip("not an assumed-role ARN: #{identity_arn}") unless session_name

      unless session_name.match?(URI::MailTo::EMAIL_REGEXP)
        return log_and_skip("assumed-role session name is not email-shaped: #{session_name}")
      end

      session_name
    end

    def self.log_and_skip(message)
      Rails.logger.debug("[BedrockInvocationLogs::IdentityArnParser] #{message}")
      nil
    end
    private_class_method :log_and_skip
  end
end
