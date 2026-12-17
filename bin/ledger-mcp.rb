# frozen_string_literal: true

require_relative "../lib/ledger_mcp_server"

server = LedgerMcpServer.from_env
transport = MCP::Server::Transports::StdioTransport.new(server.build_server)
transport.open
