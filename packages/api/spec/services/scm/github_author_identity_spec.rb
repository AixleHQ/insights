# frozen_string_literal: true

require "rails_helper"

RSpec.describe Scm::GithubAuthorIdentity do
  describe ".login_from" do
    it "downcases an explicit login" do
      expect(described_class.login_from(email: nil, login: "Octodev")).to eq("octodev")
    end

    it "parses the login from an id-prefixed noreply email" do
      expect(described_class.login_from(email: "58302710+octodev@users.noreply.github.com", login: nil)).to eq("octodev")
    end

    it "parses the login from a legacy noreply email without an id" do
      expect(described_class.login_from(email: "octodev@users.noreply.github.com", login: nil)).to eq("octodev")
    end

    it "parses an Enterprise Managed User login with an underscore" do
      expect(described_class.login_from(email: "12345+jdoe_acme@users.noreply.github.com", login: nil)).to eq("jdoe_acme")
    end

    it "returns nil for a regular email" do
      expect(described_class.login_from(email: "daniel@example.com", login: nil)).to be_nil
    end

    it "returns nil for the web-flow committer address" do
      expect(described_class.login_from(email: "noreply@github.com", login: nil)).to be_nil
    end

    it "prefers the explicit login over the email" do
      expect(described_class.login_from(email: "1+other@users.noreply.github.com", login: "Mine")).to eq("mine")
    end
  end
end
