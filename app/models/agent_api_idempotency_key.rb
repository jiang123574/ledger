class AgentApiIdempotencyKey < ApplicationRecord
  belongs_to :agent_api_token

  validates :key, :request_hash, presence: true
  validates :key, uniqueness: { scope: :agent_api_token_id }
end
