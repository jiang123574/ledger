# frozen_string_literal: true

FactoryBot.define do
  factory :agent_api_token do
    sequence(:name) { |n| "Agent #{n}" }
    token_digest { Digest::SHA256.hexdigest(SecureRandom.hex(32)) }
    scopes { %w[read write] }
    revoked_at { nil }
    expires_at { nil }
  end

  factory :agent_api_idempotency_key do
    agent_api_token
    sequence(:key) { |n| "idempotency-key-#{n}" }
    sequence(:request_hash) { |n| Digest::SHA256.hexdigest("request-#{n}") }
    response_status { 201 }
    response_body { { "success" => true } }
  end
end
