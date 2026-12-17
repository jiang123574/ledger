# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Agent API rate limiting" do
  around do |example|
    previous_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rack::Attack.cache.store = previous_store
  end

  def rack_request(method:, path:, token: nil, ip: "198.51.100.10")
    env = Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => ip)
    env["HTTP_AUTHORIZATION"] = "Bearer #{token}" if token
    Rack::Attack::Request.new(env)
  end

  describe "per-token throttles" do
    it "limits a token across different IPs and keeps other tokens independent" do
      throttle = Rack::Attack.throttles.fetch("agent/token")
      token = "lag_#{SecureRandom.hex(32)}"
      other_token = "lag_#{SecureRandom.hex(32)}"

      100.times do |index|
        request = rack_request(
          method: "GET",
          path: "/api/v1/agent/context",
          token: token,
          ip: "198.51.100.#{index % 200 + 1}"
        )
        expect(throttle.matched_by?(request)).to be(false)
      end

      blocked = rack_request(
        method: "GET",
        path: "/api/v1/agent/context",
        token: token,
        ip: "203.0.113.200"
      )
      expect(throttle.matched_by?(blocked)).to be(true)
      expect(throttle.matched_by?(rack_request(
        method: "GET",
        path: "/api/v1/agent/context",
        token: other_token
      ))).to be(false)
    end

    it "allows 20 writes per minute and counts only writes" do
      throttle = Rack::Attack.throttles.fetch("agent/token-write")
      token = "lag_#{SecureRandom.hex(32)}"

      20.times do |index|
        request = rack_request(
          method: "PATCH",
          path: "/api/v1/agent/transactions/#{index + 1}",
          token: token
        )
        expect(throttle.matched_by?(request)).to be(false)
      end

      read_request = rack_request(method: "GET", path: "/api/v1/agent/transactions", token: token)
      expect(throttle.matched_by?(read_request)).to be(false)

      blocked = rack_request(method: "POST", path: "/api/v1/agent/transactions", token: token)
      expect(throttle.matched_by?(blocked)).to be(true)
    end
  end

  describe "429 response" do
    it "uses the Agent API error envelope and a bounded Retry-After header" do
      request = rack_request(
        method: "PATCH",
        path: "/api/v1/agent/transactions/1",
        token: "lag_#{SecureRandom.hex(32)}"
      )
      request.env["rack.attack.match_data"] = { period: 60, epoch_time: 100 }

      status, headers, body = Rack::Attack.configuration.throttled_responder.call(request)
      payload = JSON.parse(body.first)

      expect(status).to eq(429)
      expect(headers["Retry-After"].to_i).to be_between(1, 60)
      expect(payload).to eq(
        "success" => false,
        "error" => {
          "code" => "rate_limited",
          "message" => "请求过于频繁，请稍后再试"
        }
      )
    end

    it "keeps the existing response shape for non-Agent API routes" do
      request = rack_request(method: "POST", path: "/api/v1/entries")
      request.env["rack.attack.match_data"] = { period: 60, epoch_time: 100 }

      status, _headers, body = Rack::Attack.configuration.throttled_responder.call(request)
      payload = JSON.parse(body.first)

      expect(status).to eq(429)
      expect(payload["error"]).to be_a(String)
      expect(payload["retry_after"].to_i).to be_between(1, 60)
    end
  end
end
