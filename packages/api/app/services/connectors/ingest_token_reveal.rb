# frozen_string_literal: true

module Connectors
  # Reads back a connector's ingest token with the two guards every reveal path shares:
  # the connector must be token-bearing, and the token must still be retrievable (some are
  # write-only once set). Audit logging and HTTP rendering stay with the caller, because the
  # audit scope (organization vs project) differs per entry point.
  #
  # Returns a Result exposing either a token or a `:not_token_bearing` / `:token_not_retrievable`
  # failure code, so callers map a single value onto their own response shape.
  class IngestTokenReveal
    Result = Data.define(:token, :error) do
      def success? = error.nil?
    end

    def self.call(connector) = new(connector).call

    def initialize(connector)
      @connector = connector
    end

    def call
      return Result.new(token: nil, error: :not_token_bearing) unless @connector&.token_bearing?

      token = @connector.retrievable_ingest_token
      return Result.new(token: nil, error: :token_not_retrievable) if token.nil?

      Result.new(token: token, error: nil)
    end
  end
end
