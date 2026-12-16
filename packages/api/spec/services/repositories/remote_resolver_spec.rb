# frozen_string_literal: true

require "rails_helper"

# Resolves a normalized git remote to a Repository, honoring org-then-owner
# scoping with a host-agnostic path fallback (mirrors the pre-existing project
# lookup precedence, now sourced from repositories.git_remote_url).
RSpec.describe Repositories::RemoteResolver do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  def resolve(git_remote)
    described_class.new(organization_id: organization.id, user_id: user.id).call(git_remote)
  end

  context "exact match in the organization scope" do
    let!(:repo) do
      create(:repository, :local, organization: organization,
             git_remote_url: "https://github.com/org/api")
    end

    it "resolves a raw SSH remote to the normalized org repository" do
      expect(resolve("git@github.com:org/api.git")).to eq(repo)
    end

    it "resolves normalization variants of the same remote" do
      [
        "ssh://git@github.com/org/api.git",
        "https://github.com/org/api/",
        "https://x-access-token:SECRET@github.com/org/api.git"
      ].each do |variant|
        expect(resolve(variant)).to eq(repo)
      end
    end
  end

  context "personal (owner) scope" do
    let!(:personal_repo) do
      create(:repository, :personal_local, owner: user,
             git_remote_url: "https://github.com/user/dotfiles")
    end

    it "resolves a remote owned by the token user" do
      expect(resolve("git@github.com:user/dotfiles.git")).to eq(personal_repo)
    end
  end

  context "when both an org and a personal repo share the same remote" do
    let(:shared) { "https://github.com/org/shared" }
    let!(:org_repo) { create(:repository, :local, organization: organization, git_remote_url: shared) }
    let!(:personal_repo) { create(:repository, :personal_local, owner: user, git_remote_url: shared) }

    it "prefers the organization repository" do
      expect(resolve("git@github.com:org/shared.git")).to eq(org_repo)
    end
  end

  context "host-agnostic path fallback (SSH host alias)" do
    let!(:repo) do
      create(:repository, :local, organization: organization,
             git_remote_url: "https://github.com/aliased/host-repo")
    end

    it "resolves when only the host differs but the path matches" do
      expect(resolve("git@github-work:aliased/host-repo.git")).to eq(repo)
    end

    it "does not match a different path under the alias host" do
      expect(resolve("git@github-work:aliased/other-repo.git")).to be_nil
    end
  end

  context "cross-scope isolation" do
    let(:other_org) { create(:organization) }
    let!(:other_repo) do
      create(:repository, :local, organization: other_org,
             git_remote_url: "https://github.com/other/repo")
    end

    it "does not resolve a repository from another organization" do
      expect(resolve("git@github.com:other/repo.git")).to be_nil
    end
  end

  context "connector-backed repositories with a git_remote_url" do
    let(:connector) { create(:organization_connector, organization: organization, connector_type: "github") }
    let!(:repo) do
      create(:repository, organization: organization, organization_connector: connector,
             external_id: "1", git_remote_url: "https://github.com/org/connector-repo")
    end

    it "resolves connector repos by their normalized remote too" do
      expect(resolve("git@github.com:org/connector-repo.git")).to eq(repo)
    end
  end

  # AIX-859: GitHub / GitLab / Bitbucket repositories never carry a
  # git_remote_url — they must resolve by full_name + host of their URL.
  context "connector-backed repositories without a git_remote_url" do
    let(:connector) { create(:organization_connector, organization: organization, connector_type: "github") }
    let(:project) { create(:project, organization: organization) }
    let!(:repo) do
      create(:repository, organization: organization, organization_connector: connector, project: project,
             full_name: "Org/Sample-Repo", url: "https://github.com/Org/Sample-Repo",
             html_url: "https://github.com/Org/Sample-Repo", git_remote_url: nil)
    end

    it "resolves https, scp and credentialed remotes by full_name" do
      [
        "https://github.com/org/sample-repo.git",
        "git@github.com:Org/Sample-Repo.git",
        "https://user:token@github.com/org/sample-repo"
      ].each do |variant|
        expect(resolve(variant)).to eq(repo)
      end
    end

    it "resolves when only the connector carries the organization" do
      repo.update_columns(organization_id: nil)

      expect(resolve("https://github.com/org/sample-repo")).to eq(repo)
    end

    it "prefers the repository whose URL host matches the remote" do
      other_host = create(:repository, organization: organization,
                          organization_connector: create(:organization_connector, :gitlab, organization: organization),
                          full_name: "org/sample-repo", url: "https://gitlab.com/org/sample-repo", git_remote_url: nil)

      expect(resolve("https://gitlab.com/org/sample-repo")).to eq(other_host)
      expect(resolve("https://github.com/org/sample-repo")).to eq(repo)
    end

    it "falls back host-agnostically for SSH host aliases" do
      expect(resolve("git@github-work:org/sample-repo.git")).to eq(repo)
    end

    it "does not resolve a connector repository of another organization" do
      other_org = create(:organization)
      other_connector = create(:organization_connector, organization: other_org)
      create(:repository, organization: other_org, organization_connector: other_connector,
             full_name: "other/secret", url: "https://github.com/other/secret", git_remote_url: nil)

      expect(resolve("https://github.com/other/secret")).to be_nil
    end
  end

  context "when a linked and an unlinked repository share the same remote" do
    let(:connector) { create(:organization_connector, organization: organization) }
    let(:project) { create(:project, organization: organization) }
    let!(:unlinked) do
      create(:repository, organization: organization, organization_connector: connector, project: nil,
             full_name: "org/dup", url: "https://github.com/org/dup", git_remote_url: nil)
    end
    let!(:linked) do
      create(:repository, organization: organization,
             organization_connector: create(:organization_connector, organization: organization),
             project: project, full_name: "org/dup", url: "https://github.com/org/dup", git_remote_url: nil)
    end

    it "prefers the linked repository" do
      expect(resolve("https://github.com/org/dup")).to eq(linked)
    end
  end

  context "unknown remote" do
    it "returns nil" do
      expect(resolve("git@github.com:org/nope.git")).to be_nil
    end
  end
end
