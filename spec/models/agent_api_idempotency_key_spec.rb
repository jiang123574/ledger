# frozen_string_literal: true

require "rails_helper"

RSpec.describe AgentApiIdempotencyKey do
  it "sets a seven-day expiry and cleans up only expired records" do
    token = create(:agent_api_token)
    active = create(
      :agent_api_idempotency_key,
      agent_api_token: token,
      key: "active-key",
      request_hash: "active-hash"
    )
    expired = create(
      :agent_api_idempotency_key,
      agent_api_token: token,
      key: "expired-key",
      request_hash: "expired-hash"
    )
    expired.update_columns(expires_at: 1.minute.ago)

    expect(active.expires_at).to be_within(5.seconds).of(7.days.from_now)
    expect(described_class.cleanup!).to eq(1)
    expect(described_class.exists?(active.id)).to be(true)
    expect(described_class.exists?(expired.id)).to be(false)
  end
end
