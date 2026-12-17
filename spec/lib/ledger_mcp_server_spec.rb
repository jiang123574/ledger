# frozen_string_literal: true

require "rails_helper"
require "socket"
require_relative "../../lib/ledger_mcp_server"

RSpec.describe LedgerMcpServer do
  class RecordingApiClient
    attr_reader :calls

    def initialize(response: nil, error: nil)
      @response = response || LedgerMcpServer::ApiClient::Response.new(
        status: 200,
        body: { "success" => true, "today" => "2026-12-17" }
      )
      @error = error
      @calls = []
    end

    def get(path, query: {})
      record([ :get, path, query ])
    end

    def post(path, body:, headers: {})
      record([ :post, path, body, headers ])
    end

    def patch(path, body:)
      record([ :patch, path, body ])
    end

    private

    def record(call)
      raise @error if @error

      @calls << call
      @response
    end
  end

  let(:client) { RecordingApiClient.new }
  let(:allow_write) { false }

  def build_server(allow_write: self.allow_write, client: self.client)
    described_class.new(
      base_url: "http://127.0.0.1:3000",
      token: "test-token",
      allow_write: allow_write,
      client: client
    ).build_server
  end

  def rpc(server, method, params = {}, id: 1)
    JSON.parse(server.handle_json(JSON.generate({
      jsonrpc: "2.0",
      id: id,
      method: method,
      params: params
    })))
  end

  def call_tool(server, name, arguments = {}, id: 1)
    rpc(server, "tools/call", { name: name, arguments: arguments }, id: id)
  end

  def tool_names(server)
    rpc(server, "tools/list").dig("result", "tools").map { |tool| tool["name"] }
  end

  describe "environment configuration" do
    it "requires LEDGER_AGENT_TOKEN" do
      expect { described_class.from_env({}) }.to raise_error(ArgumentError, /LEDGER_AGENT_TOKEN/)
      expect { described_class.from_env({ "LEDGER_AGENT_TOKEN" => "  " }) }.to raise_error(ArgumentError, /LEDGER_AGENT_TOKEN/)
    end

    it "defaults to read-only and enables writes only for explicit truthy values" do
      read_only = described_class.from_env({ "LEDGER_AGENT_TOKEN" => "token" }).build_server
      expect(tool_names(read_only)).to eq(%w[get_context get_accounts list_transactions get_transaction])

      write_enabled = described_class.from_env({
        "LEDGER_AGENT_TOKEN" => "token",
        "LEDGER_MCP_ALLOW_WRITE" => " TRUE "
      }).build_server
      expect(tool_names(write_enabled)).to include("create_transaction", "update_transaction")

      disabled = described_class.from_env({
        "LEDGER_AGENT_TOKEN" => "token",
        "LEDGER_MCP_ALLOW_WRITE" => "0"
      }).build_server
      expect(tool_names(disabled)).not_to include("create_transaction")
    end
  end

  describe "tool discovery" do
    it "exposes only read tools by default with read annotations" do
      tools = rpc(build_server, "tools/list").dig("result", "tools")

      expect(tools.map { |tool| tool["name"] }).to eq(%w[get_context get_accounts list_transactions get_transaction])
      tools.each do |tool|
        expect(tool.dig("annotations", "readOnlyHint")).to be(true)
        expect(tool.dig("annotations", "destructiveHint")).to be(false)
        expect(tool.dig("annotations", "idempotentHint")).to be(true)
        expect(tool.dig("annotations", "openWorldHint")).to be(false)
      end
    end

    it "adds write tools with non-read annotations when allow_write is enabled" do
      tools = rpc(build_server(allow_write: true), "tools/list").dig("result", "tools")

      expect(tools.map { |tool| tool["name"] }).to eq(%w[
        get_context get_accounts list_transactions get_transaction create_transaction update_transaction
      ])
      write_tools = tools.select { |tool| tool["name"].in?(%w[create_transaction update_transaction]) }
      write_tools.each do |tool|
        expect(tool.dig("annotations", "readOnlyHint")).to be(false)
        expect(tool.dig("annotations", "destructiveHint")).to be(false)
        expect(tool.dig("annotations", "idempotentHint")).to be(true)
        expect(tool.dig("annotations", "openWorldHint")).to be(false)
      end
    end

    it "documents funding_account_id as the account that actually pays for an expense" do
      server = build_server(allow_write: true)
      tools = rpc(server, "tools/list").dig("result", "tools")
      create_tool = tools.find { |tool| tool["name"] == "create_transaction" }
      funding_property = create_tool.dig("inputSchema", "properties", "funding_account_id")

      expect(create_tool["description"]).to include("funding_account_id")
      expect(funding_property).to include("type" => "integer", "minimum" => 1)
      expect(funding_property["description"]).to include("实际出款账户", "仅 expense")
      expect(server.instructions).to include("funding_account_id")
    end

    it "does not expose write tools when writes are disabled" do
      response = call_tool(build_server, "create_transaction", {})

      expect(response["error"]).to be_present
      expect(response).not_to have_key("result")
      expect(client.calls).to be_empty
    end
  end

  describe "read tools" do
    it "returns context as structured content and a text content block" do
      result = call_tool(build_server, "get_context").fetch("result")

      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]).to eq("success" => true, "today" => "2026-12-17")
      expect(result.dig("content", 0, "type")).to eq("text")
      expect(JSON.parse(result.dig("content", 0, "text"))).to eq(result["structuredContent"])
      expect(client.calls).to eq([ [ :get, "/api/v1/agent/context", {} ] ])
    end

    it "forwards account listing and transaction show paths" do
      call_tool(build_server, "get_accounts")
      call_tool(build_server, "get_transaction", { id: 42 })

      expect(client.calls).to eq([
        [ :get, "/api/v1/agent/accounts", {} ],
        [ :get, "/api/v1/agent/transactions/42", {} ]
      ])
    end

    it "forwards every supported transaction filter without leaking unknown keys" do
      arguments = {
        account_id: 7,
        category_id: 8,
        type: "expense",
        start_date: "2026-12-01",
        end_date: "2026-12-17",
        q: "午餐",
        limit: 20,
        offset: 40
      }

      call_tool(build_server, "list_transactions", arguments)

      expect(client.calls.last).to eq([ :get, "/api/v1/agent/transactions", arguments ])
    end

    it "rejects invalid arguments before calling the API" do
      invalid_type = call_tool(build_server, "list_transactions", { type: "transfer" })
      unknown_argument = call_tool(build_server, "get_accounts", { extra: true })
      missing_id = call_tool(build_server, "get_transaction", {})

      expect(invalid_type.dig("result", "isError")).to be(true)
      expect(unknown_argument.dig("result", "isError")).to be(true)
      expect(missing_id.dig("result", "isError")).to be(true)
      expect(missing_id.dig("result", "content", 0, "text")).to include("Missing required arguments: id")
      expect(client.calls).to be_empty
    end
  end

  describe "write tools" do
    let(:allow_write) { true }

    it "creates a transaction with the idempotency key in the header, not the body" do
      result = call_tool(build_server, "create_transaction", {
        idempotency_key: "9b6d4ab0-43aa-4ec3-9d6f-58a1bf4f7b3f",
        type: "expense",
        amount: "12.30",
        account_id: 2,
        funding_account_id: 9,
        category_id: 3,
        date: "2026-12-17",
        name: "午餐",
        note: "和同事",
        currency: "CNY"
      })

      expect(result.dig("result", "isError")).to be(false)
      expect(client.calls).to eq([ [
        :post,
        "/api/v1/agent/transactions",
        {
          type: "expense",
          amount: "12.30",
          account_id: 2,
          funding_account_id: 9,
          category_id: 3,
          date: "2026-12-17",
          name: "午餐",
          note: "和同事",
          currency: "CNY"
        },
        { "Idempotency-Key" => "9b6d4ab0-43aa-4ec3-9d6f-58a1bf4f7b3f" }
      ] ])
    end

    it "updates a transaction and preserves an explicit null category" do
      result = call_tool(build_server, "update_transaction", {
        id: 42,
        category_id: nil,
        name: "调整后的名称",
        note: "补充备注"
      })

      expect(result.dig("result", "isError")).to be(false)
      expect(client.calls).to eq([ [
        :patch,
        "/api/v1/agent/transactions/42",
        { category_id: nil, name: "调整后的名称", note: "补充备注" }
      ] ])
    end

    it "clears a note with explicit null for either alias" do
      note_result = call_tool(build_server, "update_transaction", { id: 42, note: nil })
      notes_result = call_tool(build_server, "update_transaction", { id: 42, notes: nil }, id: 2)

      expect(note_result.dig("result", "isError")).to be(false)
      expect(notes_result.dig("result", "isError")).to be(false)
      expect(client.calls).to eq([
        [ :patch, "/api/v1/agent/transactions/42", { note: nil } ],
        [ :patch, "/api/v1/agent/transactions/42", { notes: nil } ]
      ])
    end
  end

  describe "error mapping" do
    it "preserves a structured API error and marks the tool result as an error" do
      api_error = {
        "success" => false,
        "error" => { "code" => "category_not_found", "message" => "找不到指定分类", "details" => [ "category_id: 999" ] }
      }
      client = RecordingApiClient.new(
        response: LedgerMcpServer::ApiClient::Response.new(status: 404, body: api_error)
      )

      result = call_tool(build_server(client: client), "get_transaction", { id: 42 }).fetch("result")

      expect(result["isError"]).to be(true)
      expect(result["structuredContent"]).to eq(api_error)
      expect(JSON.parse(result.dig("content", 0, "text"))).to eq(api_error)
    end

    it "wraps a nonstandard API error response" do
      client = RecordingApiClient.new(
        response: LedgerMcpServer::ApiClient::Response.new(status: 503, body: { "message" => "maintenance" })
      )

      result = call_tool(build_server(client: client), "get_accounts").fetch("result")

      expect(result["isError"]).to be(true)
      expect(result.dig("structuredContent", "error", "code")).to eq("api_error")
      expect(result.dig("structuredContent", "error", "message")).to include("HTTP 503")
      expect(result.dig("structuredContent", "error", "details")).to eq("message" => "maintenance")
    end

    it "maps connection failures to api_unavailable" do
      client = RecordingApiClient.new(error: LedgerMcpServer::ApiClient::ConnectionError.new("connection refused"))

      result = call_tool(build_server(client: client), "get_context").fetch("result")

      expect(result["isError"]).to be(true)
      expect(result.dig("structuredContent", "error", "code")).to eq("api_unavailable")
      expect(result.dig("structuredContent", "error", "message")).to eq("无法连接 Ledger API，请确认服务已启动且 LEDGER_BASE_URL 配置正确")
      expect(result.dig("structuredContent", "error", "message")).not_to include("connection refused")
    end
  end
end

RSpec.describe LedgerMcpServer::ApiClient do
  class OneShotHttpServer
    attr_reader :request, :port

    def initialize(status: 200, body: '{"success":true}', headers: {})
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @status = status
      @body = body
      @headers = { "Content-Type" => "application/json" }.merge(headers)
      @thread = Thread.new { serve_one }
    end

    def join
      @thread.join(3) or raise "HTTP test server did not finish"
    ensure
      @server.close unless @server.closed?
    end

    private

    def serve_one
      socket = @server.accept
      request_line = socket.gets
      method, target, _version = request_line.split(" ", 3)
      parsed_headers = {}
      while (line = socket.gets) && line != "\r\n"
        key, value = line.split(":", 2)
        parsed_headers[key.downcase] = value.strip
      end
      body = socket.read(parsed_headers.fetch("content-length", "0").to_i)
      @request = { method: method, target: target, headers: parsed_headers, body: body }

      reason = Rack::Utils::HTTP_STATUS_CODES.fetch(@status, "OK")
      socket.write("HTTP/1.1 #{@status} #{reason}\r\n")
      @headers.each { |key, value| socket.write("#{key}: #{value}\r\n") }
      socket.write("Content-Length: #{@body.bytesize}\r\nConnection: close\r\n\r\n#{@body}")
      socket.close
    end
  end

  it "rejects non-HTTP base URLs" do
    expect { described_class.new(base_url: "ftp://example.com", token: "token") }
      .to raise_error(ArgumentError, /LEDGER_BASE_URL/)
    expect { described_class.new(base_url: "/relative", token: "token") }
      .to raise_error(ArgumentError, /LEDGER_BASE_URL/)
  end

  it "sends authenticated JSON POST requests with idempotency and parses the response" do
    server = OneShotHttpServer.new(
      status: 201,
      body: '{"success":true,"transaction":{"id":9}}',
      headers: { "Content-Type" => "application/json; charset=utf-8" }
    )
    client = described_class.new(
      base_url: "http://127.0.0.1:#{server.port}",
      token: "secret-token",
      open_timeout: 1,
      read_timeout: 2
    )

    response = client.post(
      "/api/v1/agent/transactions",
      body: { type: "expense", amount: "12.30" },
      headers: { "Idempotency-Key" => "key-1" }
    )
    server.join

    expect(response.status).to eq(201)
    expect(response.body).to eq("success" => true, "transaction" => { "id" => 9 })
    expect(server.request[:method]).to eq("POST")
    expect(server.request[:target]).to eq("/api/v1/agent/transactions")
    expect(server.request[:headers]).to include(
      "authorization" => "Bearer secret-token",
      "content-type" => "application/json",
      "accept" => "application/json",
      "idempotency-key" => "key-1"
    )
    expect(server.request[:headers]["user-agent"]).to include("ledger-mcp/#{LedgerMcpServer::VERSION}")
    expect(JSON.parse(server.request[:body])).to eq("type" => "expense", "amount" => "12.30")
  end

  it "encodes GET query parameters, drops nil filters, and keeps a base path prefix" do
    server = OneShotHttpServer.new(body: '{"success":true,"transactions":[]}')
    client = described_class.new(
      base_url: "http://127.0.0.1:#{server.port}/ledger/",
      token: "token",
      open_timeout: 1,
      read_timeout: 2
    )

    response = client.get(
      "/api/v1/agent/transactions",
      query: { type: "expense", q: "午餐 和咖啡", account_id: 2, category_id: nil }
    )
    server.join

    expect(response.status).to eq(200)
    expect(server.request[:method]).to eq("GET")
    expect(server.request[:target]).to eq(
      "/ledger/api/v1/agent/transactions?type=expense&q=%E5%8D%88%E9%A4%90+%E5%92%8C%E5%92%96%E5%95%A1&account_id=2"
    )
    expect(server.request[:headers]["authorization"]).to eq("Bearer token")
    expect(server.request[:headers]).not_to have_key("idempotency-key")
  end

  it "returns a raw-body fallback when the API does not return JSON" do
    server = OneShotHttpServer.new(status: 502, body: "bad gateway", headers: { "Content-Type" => "text/plain" })
    client = described_class.new(
      base_url: "http://127.0.0.1:#{server.port}",
      token: "token",
      open_timeout: 1,
      read_timeout: 2
    )

    response = client.patch("/api/v1/agent/transactions/1", body: { name: "新名称" })
    server.join

    expect(response.status).to eq(502)
    expect(response.body).to eq("raw" => "bad gateway")
    expect(JSON.parse(server.request[:body])).to eq("name" => "新名称")
    expect(server.request[:headers]["content-type"]).to eq("application/json")
  end
end
