# frozen_string_literal: true

module Oauth
  class BitbucketProvider < BaseProvider
    API_URL = "https://api.bitbucket.org/2.0"

    # Maximum number of pages fetched per endpoint per resource.
    # Prevents unbounded pagination on very active repositories.
    # Override with BITBUCKET_MAX_PAGES env var (0 = unlimited).
    MAX_PAGES_DEFAULT = 20

    def test_connection
      ensure_fresh_token!
      response = http_client.get("#{API_URL}/user")

      if response.success?
        data = JSON.parse(response.body)
        { success: true, account: data["username"], name: data["display_name"] }
      else
        { success: false, error: "Bitbucket API error: #{response.status}" }
      end
    rescue Faraday::Error => e
      { success: false, error: "Connection error: #{e.message}" }
    end

    # When all_pages: true, walks every Bitbucket page (follows "next" links) — used by BitbucketSyncJob.
    # When all_pages: false, a single request with page/per_page — used by the available_repos API.
    def fetch_repositories(all_pages: false, page: 1, per_page: 100)
      ensure_fresh_token!
      fetch_workspaces(page: page, per_page: per_page).flat_map do |workspace|
        if all_pages
          bitbucket_json_pages(per_page: per_page) do |p|
            http_client.get("#{API_URL}/repositories/#{workspace}") do |req|
              req.params["page"] = p
              req.params["pagelen"] = per_page
              req.params["sort"] = "-updated_on"
            end
          end.then { |rows| map_repository_rows(rows) }
        else
          fetch_workspace_repositories_page(workspace, page: page, per_page: per_page)
        end
      end
    end

    def fetch_pull_requests(workspace, repo_slug, updated_after:, per_page: 100)
      ensure_fresh_token!
      rows = bitbucket_json_pages(per_page: per_page) do |page|
        http_client.get("#{API_URL}/repositories/#{workspace}/#{repo_slug}/pullrequests") do |req|
          req.params["page"] = page
          req.params["pagelen"] = per_page
          req.params["state"] = %w[OPEN MERGED DECLINED SUPERSEDED]
          req.params["sort"] = "-updated_on"
          req.params["q"] = %(updated_on >= "#{updated_after.utc.iso8601}")
        end
      end

      rows.map { |pull_request| self.class.normalize_pull_request(pull_request) }
    end

    # Bitbucket PRs carry created_on/updated_on only. A MERGED/DECLINED/SUPERSEDED PR has no
    # dedicated close timestamp, so closed_at (and merged_at for MERGED) is closed_on when the
    # API returns it, else updated_on — the last change of a closed PR is its close.
    CLOSED_PR_STATES = %w[MERGED DECLINED SUPERSEDED].freeze

    def self.normalize_pull_request(pull_request)
      state = pull_request["state"]
      closed_at = (pull_request["closed_on"] || pull_request["updated_on"]) if CLOSED_PR_STATES.include?(state)
      {
        id: pull_request["id"],
        title: pull_request["title"],
        state: state,
        created_at: pull_request["created_on"],
        updated_at: pull_request["updated_on"],
        merged_at: (closed_at if state == "MERGED"),
        closed_at: closed_at,
        web_url: pull_request.dig("links", "html", "href"),
        author_username: pull_request.dig("author", "nickname") || pull_request.dig("author", "display_name"),
        author_account_id: pull_request.dig("author", "account_id"),
        author_uuid: pull_request.dig("author", "uuid")
      }
    end

    def fetch_pipelines(workspace, repo_slug, updated_after:, per_page: 100)
      ensure_fresh_token!
      rows = bitbucket_json_pages(per_page: per_page) do |page|
        http_client.get("#{API_URL}/repositories/#{workspace}/#{repo_slug}/pipelines") do |req|
          req.params["page"] = page
          req.params["pagelen"] = per_page
          req.params["sort"] = "-created_on"
          req.params["q"] = %(created_on >= "#{updated_after.utc.iso8601}")
        end
      end

      rows.map do |pipeline|
        {
          id: pipeline["uuid"] || pipeline["build_number"] || pipeline["created_on"],
          status: pipeline.dig("state", "name"),
          ref: pipeline.dig("target", "ref_name") || pipeline.dig("target", "ref_type"),
          updated_at: pipeline["completed_on"] || pipeline["created_on"],
          web_url: pipeline.dig("links", "html", "href"),
          sha: pipeline.dig("target", "commit", "hash")
        }
      end
    end

    # Commits are returned newest-first and have no server-side date filter in the Bitbucket API.
    # stop_when halts pagination as soon as a commit older than +since+ is encountered,
    # avoiding a full scan of the repository history.
    def fetch_commits(workspace, repo_slug, branch:, since:, per_page: 100)
      ensure_fresh_token!
      rows = bitbucket_json_pages(
        per_page: per_page,
        stop_when: ->(commit) { (t = Time.zone.parse(commit["date"])) && t < since }
      ) do |page|
        http_client.get("#{API_URL}/repositories/#{workspace}/#{repo_slug}/commits/#{branch}") do |req|
          req.params["page"] = page
          req.params["pagelen"] = per_page
          req.params["include"] = branch
        end
      end

      rows.each_with_object([]) do |commit, result|
        commit_time = Time.zone.parse(commit["date"])
        break result if commit_time.blank? || commit_time < since

        result << {
          "id" => commit["hash"],
          "message" => commit["message"],
          "timestamp" => commit["date"],
          "url" => commit.dig("links", "html", "href"),
          "author" => {
            "name" => commit.dig("author", "user", "display_name") || commit.dig("author", "raw")&.split("<")&.first&.strip,
            "email" => self.class.extract_email(commit.dig("author", "raw")),
            "account_id" => commit.dig("author", "user", "account_id"),
            "uuid" => commit.dig("author", "user", "uuid")
          },
          "parent_count" => commit["parents"]&.size
        }
      end
    end

    class << self
      def authorization_url(organization_id:, redirect_uri:, state: nil)
        id = client_id
        if id.blank?
          raise Oauth::MissingCredentialsError,
                "#{provider_display_name} integration is not configured (missing client_id)"
        end

        state ||= SecureRandom.hex(32)
        params = {
          client_id: id,
          redirect_uri: redirect_uri,
          state: "#{organization_id}:#{state}",
          response_type: "code"
        }
        "#{authorize_endpoint}?#{params.to_query}"
      end

      def client_id
        Rails.application.credentials.dig(:bitbucket, :client_id) ||
          ENV.fetch("BITBUCKET_CLIENT_ID", nil)
      end

      def client_secret
        Rails.application.credentials.dig(:bitbucket, :client_secret) ||
          ENV.fetch("BITBUCKET_CLIENT_SECRET", nil)
      end

      def authorize_endpoint
        "https://bitbucket.org/site/oauth2/authorize"
      end

      def token_endpoint
        "https://bitbucket.org/site/oauth2/access_token"
      end

      def scopes
        %w[account repository pullrequest pipeline]
      end

      def fetch_account_info(access_token)
        response = Faraday.get("#{API_URL}/user") do |req|
          req.headers["Authorization"] = "Bearer #{access_token}"
          req.headers["Accept"] = "application/json"
        end

        return {} unless response.success?

        data = JSON.parse(response.body)
        {
          account_id: data["uuid"],
          account_name: data["username"]
        }
      end
    end

    def self.extract_email(raw_author)
      return nil if raw_author.blank?

      match = raw_author.match(/<(.+)>/)
      match ? match[1].downcase : nil
    end

    # Per-commit line stats via the diffstat endpoint (Bitbucket's /commits list has no inline
    # stats). Sums lines_added/lines_removed across changed files; changed_files is the file count.
    # A diff over more than one page (pagelen 100 files) is followed through `next` up to
    # MAX_DIFFSTAT_PAGES; if pages remain after that, the partial sums are returned with
    # lines_partial: true — never stored as an exact but truncated count. Each page is one API call
    # and is reported in :calls so the caller can charge its per-repo budget.
    # Raises Oauth::BitbucketApiError on failure so the caller can mark the commit partial and
    # continue — never a fake 0.
    MAX_DIFFSTAT_PAGES = 5

    def fetch_diffstat(workspace, repo_slug, sha)
      ensure_fresh_token!
      raise ArgumentError, "malformed commit sha: #{sha.inspect}" if sha.to_s.strip.empty?

      url = "#{API_URL}/repositories/#{workspace}/#{repo_slug}/diffstat/#{sha}"
      params = { "pagelen" => 100 }
      files = []
      calls = 0
      while url && calls < MAX_DIFFSTAT_PAGES
        response = http_client.get(url) { |req| params.each { |k, v| req.params[k] = v } }
        calls += 1
        unless response.success?
          raise Oauth::BitbucketApiError, "Bitbucket diffstat failed (#{response.status}) for #{workspace}/#{repo_slug}@#{sha}"
        end

        data = JSON.parse(response.body)
        files.concat(data.fetch("values", []))
        url = data["next"].presence
        params = {} # `next` already carries the page and pagelen
      end

      stats = {
        additions: files.sum { |f| f["lines_added"].to_i },
        deletions: files.sum { |f| f["lines_removed"].to_i },
        changed_files: files.size,
        calls: calls
      }
      stats[:lines_partial] = true if url
      stats
    end

    private

    def fetch_workspaces(page:, per_page:)
      response = http_client.get("#{API_URL}/user/workspaces") do |req|
        req.params["page"] = page
        req.params["pagelen"] = per_page
      end

      return [] unless response.success?

      JSON.parse(response.body).fetch("values", []).filter_map do |workspace_access|
        workspace_access.dig("workspace", "slug")
      end
    end

    def fetch_workspace_repositories_page(workspace, page:, per_page:)
      response = http_client.get("#{API_URL}/repositories/#{workspace}") do |req|
        req.params["page"] = page
        req.params["pagelen"] = per_page
        req.params["sort"] = "-updated_on"
      end

      return [] unless response.success?

      map_repository_rows(JSON.parse(response.body).fetch("values", []))
    end

    # Yields page index (1-based), concatenates "values" arrays until Bitbucket omits the "next"
    # key from the response body. Stops after BITBUCKET_MAX_PAGES pages (0 = unlimited).
    #
    # stop_when: optional proc called on each row; when it returns truthy for a row,
    # that row and all later rows in the batch are dropped and pagination halts.
    # Useful for time-sorted endpoints where the API has no server-side date filter
    # (e.g. commits), avoiding a full scan of the repository history.
    def bitbucket_json_pages(per_page:, stop_when: nil)
      max_pages = ENV.fetch("BITBUCKET_MAX_PAGES", MAX_PAGES_DEFAULT).to_i
      page = 1
      rows = []

      loop do
        response = yield(page)
        unless response.success?
          break if page > 1
          return []
        end

        body = JSON.parse(response.body)
        batch = body.fetch("values", [])
        break if batch.empty?

        if stop_when
          cutoff = batch.index { |item| stop_when.call(item) }
          if cutoff
            rows.concat(batch.first(cutoff))
            break
          end
        end

        rows.concat(batch)

        break if max_pages > 0 && page >= max_pages
        break unless body.key?("next")

        page += 1
      end

      rows
    end

    def map_repository_rows(repos)
      repos.map do |repo|
        {
          external_id: repo["uuid"],
          name: repo["name"],
          full_name: repo["full_name"],
          description: repo["description"],
          default_branch: repo.dig("mainbranch", "name") || "main",
          clone_url: repo.dig("links", "clone")&.find { |l| l["name"] == "https" }&.dig("href"),
          html_url: repo.dig("links", "html", "href"),
          is_private: repo["is_private"]
        }
      end
    end
  end
end
