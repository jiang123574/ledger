class AgentApiToken < ApplicationRecord
  SCOPES = %w[read write].freeze
  TOKEN_PREFIX = "lag_"

  has_many :audit_logs, class_name: "AgentApiAuditLog", dependent: :nullify
  has_many :idempotency_keys, class_name: "AgentApiIdempotencyKey", dependent: :delete_all

  before_validation :normalize_fields

  validates :name, presence: true, length: { maximum: 100 }, uniqueness: true
  validates :token_digest, presence: true, uniqueness: true
  validate :scopes_are_valid

  scope :active, -> {
    where(revoked_at: nil).where("expires_at IS NULL OR expires_at > ?", Time.current)
  }

  def self.issue!(name:, scopes: [ "read" ], expires_at: nil)
    raw_token = "#{TOKEN_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
    token = create!(
      name: name,
      scopes: scopes,
      expires_at: expires_at,
      token_digest: digest(raw_token)
    )
    [ token, raw_token ]
  end

  def self.authenticate(raw_token)
    return if raw_token.blank?

    token = find_by(token_digest: digest(raw_token))
    if token.nil?
      legacy_token = find_by(token_digest: legacy_digest(raw_token))
      return unless legacy_token&.active?

      legacy_token.update_columns(
        token_digest: digest(raw_token),
        last_used_at: Time.current
      )
      return legacy_token
    end
    return unless token.active?

    token.update_column(:last_used_at, Time.current)
    token
  end

  def self.digest(raw_token)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, raw_token.to_s)
  end

  def self.legacy_digest(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def active?
    revoked_at.nil? && (expires_at.nil? || expires_at.future?)
  end

  def allows?(scope)
    scopes.include?(scope.to_s)
  end

  def revoke!
    update!(revoked_at: Time.current) unless revoked_at?
  end

  private

  def normalize_fields
    self.name = name.strip if name.is_a?(String)
    self.scopes = Array(scopes).map { |scope| scope.to_s.strip.downcase }.reject(&:blank?).uniq unless scopes.nil?
  end

  def scopes_are_valid
    if !scopes.is_a?(Array) || scopes.empty?
      errors.add(:scopes, "至少需要一个权限")
    elsif (scopes - SCOPES).any?
      errors.add(:scopes, "包含未知权限: #{(scopes - SCOPES).join(', ')}")
    end
  end
end
