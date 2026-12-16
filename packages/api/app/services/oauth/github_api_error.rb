# frozen_string_literal: true

module Oauth
  GithubApiError = Class.new(StandardError)

  # Deterministic "commit not on the remote" signal (GitHub 422 on commit→pulls:
  # unpushed/fork/squash-rewritten SHA or wrong repo). Retrying never helps, so
  # callers cache it as not_found instead of hammering the API (AIX-858).
  CommitNotFoundError = Class.new(StandardError)
end
