# frozen_string_literal: true

threads 5, 5
workers 0
bind "tcp://0.0.0.0:#{ENV.fetch('LEDGER_MCP_PORT', '3001')}"
environment ENV.fetch("RAILS_ENV", "production")
