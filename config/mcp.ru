# frozen_string_literal: true

require "bundler/setup"
require_relative "../lib/ledger_mcp_http_app"

run LedgerMcpHttpApp.from_env
