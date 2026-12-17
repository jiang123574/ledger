# frozen_string_literal: true

require "rails_helper"

RSpec.describe AgentApiToken do
  describe ".issue!" do
    it "returns the raw token once and stores only its digest" do
      token, raw = described_class.issue!(name: "CLI", scopes: %w[read])

      expect(raw).to match(/\Alag_[A-Za-z0-9_-]{40,}\z/)
      expected_digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, raw)
      expect(token.token_digest).to eq(expected_digest)
      expect(token.token_digest).not_to eq(Digest::SHA256.hexdigest(raw))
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
    it "upgrades a legacy SHA-256 digest after successful authentication" do
      raw = "lag_#{SecureRandom.urlsafe_base64(32)}"
      token = create(:agent_api_token, token_digest: Digest::SHA256.hexdigest(raw))

      expect(described_class.authenticate(raw)).to eq(token)
      expect(token.reload.token_digest).to eq(described_class.digest(raw))
      expect(token.token_digest).not_to eq(Digest::SHA256.hexdigest(raw))
    end

    it "does not upgrade a legacy digest for a revoked token" do
      raw = "lag_#{SecureRandom.urlsafe_base64(32)}"
      legacy_digest = Digest::SHA256.hexdigest(raw)
      token = create(:agent_api_token, token_digest: legacy_digest, revoked_at: Time.current)

      expect(described_class.authenticate(raw)).to be_nil
      expect(token.reload.token_digest).to eq(legacy_digest)
    end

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
