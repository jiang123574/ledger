# frozen_string_literal: true

require "rails_helper"
require "rack/mock"
require_relative "../../lib/ledger_mcp_http_app"

RSpec.describe LedgerMcpHttpApp do
  class FakeMcpApiClient
    attr_reader :calls

    def initialize(token:, scopes:, calls:, token_info_status: 200, error: nil)
      @token = token
      @scopes = scopes
      @calls = calls
      @token_info_status = token_info_status
      @error = error
    end

    def get(path, query: {})
      @calls << [ :get, path, query ]
      raise @error if @error

      if path == "/api/v1/agent/token"
        token_info_response
      else
        LedgerMcpServer::ApiClient::Response.new(
          status: 200,
          body: { "success" => true, "today" => "2026-12-17", "accounts" => [], "categories" => [] }
        )
      end
    end

    def post(path, body:, headers: {})
      @calls << [ :post, path, body, headers ]
      LedgerMcpServer::ApiClient::Response.new(status: 200, body: { "success" => true })
    end

    def patch(path, body:)
      @calls << [ :patch, path, body ]
      LedgerMcpServer::ApiClient::Response.new(status: 200, body: { "success" => true })
    end

    private

    def token_info_response
      return LedgerMcpServer::ApiClient::Response.new(
        status: @token_info_status,
        body: { "success" => false }
      ) unless @token_info_status == 200
      return LedgerMcpServer::ApiClient::Response.new(
        status: 401,
        body: { "success" => false, "error" => { "code" => "unauthorized" } }
      ) if @scopes.nil?

      LedgerMcpServer::ApiClient::Response.new(
        status: 200,
        body: {
          "success" => true,
          "token" => { "name" => "spec", "scopes" => @scopes, "expires_at" => nil }
        }
      )
    end
  end

  let(:calls) { [] }
  let(:tokens) { { "test-token" => %w[read write] } }

  def build_app(allow_write: false, allowed_hosts: [ "ledger.test" ], scope_cache_ttl: 0, token_info_status: 200, error: nil)
    client_factory = lambda do |token|
      FakeMcpApiClient.new(
        token: token,
        scopes: tokens[token],
        calls: calls,
        token_info_status: token_info_status,
        error: error
      )
    end
    described_class.new(
      base_url: "http://app:3000",
      allow_write: allow_write,
      allowed_hosts: allowed_hosts,
      client_factory: client_factory,
      scope_cache_ttl: scope_cache_ttl
    )
  end

  def post_rpc(app, payload, token: "test-token", host: "ledger.test", protocol_version: "2025-11-25")
    env = {
      "CONTENT_TYPE" => "application/json",
      "HTTP_ACCEPT" => "application/json, text/event-stream",
      "HTTP_HOST" => host
    }
    env["HTTP_AUTHORIZATION"] = "Bearer #{token}" if token
    env["HTTP_MCP_PROTOCOL_VERSION"] = protocol_version if protocol_version
    Rack::MockRequest.new(app).post("/mcp", env.merge(input: JSON.generate(payload)))
  end

  def initialize_request
    {
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: {
        protocolVersion: "2025-11-25",
        capabilities: {},
        clientInfo: { name: "rspec", version: "1.0" }
      }
    }
  end

  def list_tools(app, token: "test-token")
    initialized = post_rpc(app, initialize_request, token: token)
    expect(initialized.status).to eq(200)
    response = post_rpc(app, { jsonrpc: "2.0", id: 2, method: "tools/list" }, token: token)
    expect(response.status).to eq(200)
    JSON.parse(response.body).dig("result", "tools").map { |tool| tool["name"] }
  end

  it "serves an unauthenticated health check without calling the Agent API" do
    response = Rack::MockRequest.new(build_app).get("/health")

    expect(response.status).to eq(200)
    expect(JSON.parse(response.body)).to eq("status" => "ok")
    expect(response.headers["cache-control"]).to eq("no-store")
    expect(calls).to be_empty
  end

  it "rejects missing and invalid bearer tokens with JSON and a Bearer challenge" do
    app = build_app

    missing = post_rpc(app, initialize_request, token: nil)
    expect(missing.status).to eq(401)
    expect(JSON.parse(missing.body)["error"]).to eq("unauthorized")
    expect(missing.headers["www-authenticate"]).to eq('Bearer realm="ledger-mcp"')
    expect(missing.headers["cache-control"]).to eq("no-store")
    expect(calls).to be_empty

    invalid = post_rpc(app, initialize_request, token: "invalid")
    expect(invalid.status).to eq(401)
    expect(calls).to eq([ [ :get, "/api/v1/agent/token", {} ] ])
  end

  it "fails closed when token introspection is unavailable" do
    app = build_app(token_info_status: 500)
    response = post_rpc(app, initialize_request)

    expect(response.status).to eq(503)
    expect(JSON.parse(response.body)["error"]).to eq("authentication_unavailable")
    expect(response.body).not_to include("/api/v1/agent/token")

    unavailable = build_app(error: LedgerMcpServer::ApiClient::ConnectionError.new("secret upstream details"))
    response = post_rpc(unavailable, initialize_request)
    expect(response.status).to eq(503)
    expect(response.body).not_to include("secret upstream details")
  end

  it "enforces the Host allowlist when DNS rebinding protection is enabled" do
    app = build_app

    initialize_response = post_rpc(app, initialize_request, host: "evil.example")
    expect(initialize_response.status).to eq(403)

    allowed_initialize = post_rpc(app, initialize_request, host: "ledger.test:4001")
    expect(allowed_initialize.status).to eq(200)
    expect(JSON.parse(allowed_initialize.body).dig("result", "serverInfo", "name")).to eq("ledger")
  end

  it "only exposes write tools when both the server flag and the token scope allow it" do
    tokens["read-token"] = %w[read]
    tokens["no-read-token"] = %w[write]
    read_app = build_app(allow_write: true)

    expect(list_tools(read_app, token: "read-token")).to eq(%w[get_context get_accounts list_transactions get_transaction])
    expect(list_tools(read_app, token: "test-token")).to include("create_transaction", "update_transaction")
    expect(list_tools(read_app, token: "no-read-token")).to eq(%w[create_transaction update_transaction])

    read_only_app = build_app(allow_write: false)
    expect(list_tools(read_only_app, token: "test-token")).to eq(%w[get_context get_accounts list_transactions get_transaction])
  end

  it "executes a tool through the Agent API" do
    app = build_app
    initialized = post_rpc(app, initialize_request)
    expect(initialized.status).to eq(200)

    response = post_rpc(
      app,
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "get_context", arguments: {} } }
    )

    expect(response.status).to eq(200)
    parsed = JSON.parse(response.body)
    expect(parsed.dig("result", "isError")).to be(false)
    expect(parsed.dig("result", "structuredContent", "success")).to be(true)
    expect(calls).to include([ :get, "/api/v1/agent/token", {} ], [ :get, "/api/v1/agent/context", {} ])
  end

  it "bounds request bodies before parsing" do
    app = build_app
    large_payload = initialize_request.merge(padding: "x" * 70_000)
    response = post_rpc(app, large_payload)

    expect(response.status).to eq(413)
  end

  it "caches token scopes briefly to avoid doubling Agent API traffic per MCP request" do
    app = build_app(scope_cache_ttl: 60)

    2.times do
      response = post_rpc(app, initialize_request)
      expect(response.status).to eq(200)
    end

    expect(calls.count { |call| call[1] == "/api/v1/agent/token" }).to eq(1)
  end
end
