# frozen_string_literal: true

require "rails_helper"

RSpec.describe AgentApiToken do
  describe ".issue!" do
    it "returns the raw token once and stores only its digest" do
      token, raw = described_class.issue!(name: "CLI", scopes: %w[read])

      expect(raw).to match(/\Alag_[A-Za-z0-9_-]{40,}\z/)
      expect(token.token_digest).to eq(Digest::SHA256.hexdigest(raw))
      expect(token.token_digest).not_to include(raw)
      expect(token.scopes).to eq(%w[read])
      expect(described_class.authenticate(raw)).to eq(token)
      expect(described_class.authenticate("wrong")).to be_nil
    end

    it "rejects unknown or empty scopes" do
      expect { described_class.issue!(name: "bad", scopes: []) }
        .to raise_error(ActiveRecord::RecordInvalid, /至少需要一个权限/)
      expect { described_class.issue!(name: "bad", scopes: %w[admin]) }
        .to raise_error(ActiveRecord::RecordInvalid, /包含未知权限/)
    end
  end

  describe "authentication and revocation" do
    it "rejects expired and revoked tokens" do
      token, raw = described_class.issue!(name: "expiring", scopes: %w[read], expires_at: 1.minute.ago)
      expect(described_class.authenticate(raw)).to be_nil
      expect(token.active?).to be(false)

      token, raw = described_class.issue!(name: "revoked", scopes: %w[read])
      token.revoke!
      expect(described_class.authenticate(raw)).to be_nil
    end

    it "revokes idempotently" do
      token = create(:agent_api_token)
      expect(token.revoked_at).to be_nil

      token.revoke!
      expect(token.revoked_at).to be_present
    end
  end

  describe "#allows?" do
    it "checks granted scopes" do
      token = create(:agent_api_token, scopes: %w[read])

      expect(token.allows?("read")).to be(true)
      expect(token.allows?("write")).to be(false)
    end
  end
end
