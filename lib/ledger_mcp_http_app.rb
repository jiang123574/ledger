# frozen_string_literal: true

require "digest"
require "json"
require "rack"
require_relative "ledger_mcp_server"
require "mcp/server/transports/streamable_http_transport"

class LedgerMcpHttpApp
  TOKEN_INFO_PATH = "/api/v1/agent/token"
  MAX_REQUEST_BYTES = 64 * 1024

  class AuthenticationUnavailable < StandardError; end

  def self.from_env(env = ENV)
    allowed_hosts = env.fetch("LEDGER_MCP_ALLOWED_HOSTS", "").split(",").map(&:strip).reject(&:empty?)
    allow_write = %w[1 true yes].include?(env.fetch("LEDGER_MCP_ALLOW_WRITE", "0").to_s.strip.downcase)

    new(
      base_url: env.fetch("LEDGER_BASE_URL", "http://127.0.0.1:3000"),
      allow_write: allow_write,
      allowed_hosts: allowed_hosts
    )
  end

  def initialize(base_url:, allow_write: false, allowed_hosts: [], client_factory: nil, scope_cache_ttl: 30)
    @base_url = base_url
    @allow_write = allow_write
    @allowed_hosts = Array(allowed_hosts).map(&:downcase)
    @client_factory = client_factory || ->(token) { LedgerMcpServer::ApiClient.new(base_url: base_url, token: token) }
    @scope_cache_ttl = scope_cache_ttl
    @scope_cache = {}
    @scope_cache_mutex = Mutex.new
  end

  def call(env)
    request = Rack::Request.new(env)
    return json_response(200, { "status" => "ok" }) if request.get? && request.path_info == "/health"
    return json_response(404, { "error" => "not_found" }) unless request.path_info == "/mcp"

    token = bearer_token(env["HTTP_AUTHORIZATION"])
    return unauthorized if token.nil?

    client = @client_factory.call(token)
    scopes = authorized_scopes(client, token)
    return unauthorized if scopes.nil?

    server = LedgerMcpServer.new(
      base_url: @base_url,
      token: token,
      allow_write: @allow_write && scopes.include?("write"),
      allow_read: scopes.include?("read"),
      client: client
    ).build_server

    transport_for(server).call(env)
  rescue AuthenticationUnavailable
    json_response(503, { "error" => "authentication_unavailable", "message" => "暂时无法验证 MCP Token，请稍后再试" })
  end

  private

  def transport_for(server)
    MCP::Server::Transports::StreamableHTTPTransport.new(
      server,
      stateless: true,
      enable_json_response: true,
      serve_subscriptions_listen: false,
      allowed_hosts: @allowed_hosts,
      max_request_bytes: MAX_REQUEST_BYTES
    )
  end

  def authorized_scopes(client, token)
    cache_key = Digest::SHA256.hexdigest(token)
    cached = cached_scopes(cache_key)
    return cached if cached

    response = client.get(TOKEN_INFO_PATH)
    return nil if response.status == 401
    unless response.status == 200 && response.body["success"] == true && response.body.dig("token", "scopes").is_a?(Array)
      raise AuthenticationUnavailable
    end

    scopes = response.body.dig("token", "scopes").map(&:to_s)
    cache_scopes(cache_key, scopes)
    scopes
  rescue LedgerMcpServer::ApiClient::ConnectionError
    raise AuthenticationUnavailable
  end

  def cached_scopes(cache_key)
    @scope_cache_mutex.synchronize do
      entry = @scope_cache[cache_key]
      return if entry.nil?
      return entry[:scopes] if monotonic_now < entry[:expires_at]

      @scope_cache.delete(cache_key)
      nil
    end
  end

  def cache_scopes(cache_key, scopes)
    return unless @scope_cache_ttl.positive?

    @scope_cache_mutex.synchronize do
      @scope_cache[cache_key] = { scopes: scopes, expires_at: monotonic_now + @scope_cache_ttl }
      @scope_cache.delete(@scope_cache.keys.first) if @scope_cache.size > 1_000
    end
  end

  def monotonic_now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def bearer_token(authorization)
    match = authorization.to_s.match(/\ABearer\s+(\S+)\z/i)
    match && match[1]
  end

  def unauthorized
    json_response(
      401,
      { "error" => "unauthorized", "message" => "缺少或无效的 MCP Token" },
      { "www-authenticate" => 'Bearer realm="ledger-mcp"' }
    )
  end

  def json_response(status, body, extra_headers = {})
    [
      status,
      {
        "content-type" => "application/json; charset=utf-8",
        "cache-control" => "no-store",
        "pragma" => "no-cache"
      }.merge(extra_headers),
      [ JSON.generate(body) ]
    ]
  end
end
