# frozen_string_literal: true

FactoryBot.define do
  factory :agent_api_token do
    sequence(:name) { |n| "Agent #{n}" }
    token_digest { Digest::SHA256.hexdigest(SecureRandom.hex(32)) }
    scopes { %w[read write] }
    revoked_at { nil }
    expires_at { nil }
  end
end
