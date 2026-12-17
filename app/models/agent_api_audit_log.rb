class AgentApiAuditLog < ApplicationRecord
  belongs_to :agent_api_token, optional: true

  validates :token_name, :action, presence: true
end
