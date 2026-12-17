# frozen_string_literal: true

# API Rate Limiting Configuration
# Protects against abuse and ensures fair usage

Rack::Attack.throttle("api/ip", limit: 100, period: 1.minute) do |req|
  req.ip if req.path.start_with?("/api/")
end

# Throttle POST requests more strictly
Rack::Attack.throttle("api/post", limit: 20, period: 1.minute) do |req|
  req.ip if req.post? && req.path.start_with?("/api/")
end

# Throttle transaction creation
Rack::Attack.throttle("transactions/create", limit: 30, period: 1.minute) do |req|
  req.ip if req.post? && req.path.include?("/transactions")
end

# Throttle each Agent API token independently of its IP address
AGENT_API_PATH_PREFIX = "/api/v1/agent/"
agent_token_digest = lambda do |req|
  match = req.env["HTTP_AUTHORIZATION"].to_s.match(/\ABearer\s+(\S+)\z/i)
  Digest::SHA256.hexdigest(match[1]) if match
end

Rack::Attack.throttle("agent/token", limit: 100, period: 1.minute) do |req|
  agent_token_digest.call(req) if req.path.start_with?(AGENT_API_PATH_PREFIX)
end

Rack::Attack.throttle("agent/token-write", limit: 20, period: 1.minute) do |req|
  if req.path.start_with?(AGENT_API_PATH_PREFIX) && %w[POST PATCH PUT DELETE].include?(req.request_method)
    agent_token_digest.call(req)
  end
end

# Block clearly malicious bots (only aggressive scanners, not search engines or monitoring)
Rack::Attack.blocklist("block malicious bots") do |req|
  req.user_agent&.match?(/(masscan|nikto|nmap|sqlmap|dirbuster|gobuster|zgrab)/i)
end

# Allow localhost in development
if Rails.env.development?
  Rack::Attack.safelist("allow localhost") do |req|
    req.ip == "127.0.0.1" || req.ip == "::1"
  end
end

# Don't throttle web vitals reporting (Turbo Native health monitoring)
Rack::Attack.safelist("allow vitals") do |req|
  req.path == "/api/vitals"
end

# Custom throttle response
Rack::Attack.throttled_responder = lambda do |request|
  match_data = request.env["rack.attack.match_data"] || {}
  period = match_data[:period].to_i
  period = 60 if period <= 0
  epoch_time = (match_data[:epoch_time] || Time.current.to_i).to_i
  retry_after = [ period - (epoch_time % period), 1 ].max
  body = if request.path.start_with?(AGENT_API_PATH_PREFIX)
    {
      success: false,
      error: { code: "rate_limited", message: "请求过于频繁，请稍后再试" }
    }
  else
    { error: "请求过于频繁，请稍后再试", retry_after: retry_after }
  end

  [
    429,
    { "Content-Type" => "application/json", "Retry-After" => retry_after.to_s },
    [ body.to_json ]
  ]
end
