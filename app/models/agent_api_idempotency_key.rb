class AgentApiIdempotencyKey < ApplicationRecord
  RETENTION = 7.days

  belongs_to :agent_api_token

  before_validation :set_expires_at, on: :create

  validates :key, :request_hash, presence: true
  validates :expires_at, presence: true
  validates :key, uniqueness: { scope: :agent_api_token_id }

  scope :active, -> { where("expires_at > ?", Time.current) }
  scope :expired, -> { where("expires_at <= ?", Time.current) }

  def self.cleanup!
    expired.delete_all
  end

  private

  def set_expires_at
    self.expires_at ||= RETENTION.from_now
  end
end
