# frozen_string_literal: true

require "json"
require "mcp"
require "net/http"
require "uri"
require "active_support/core_ext/object/blank"

class LedgerMcpServer
  class ApiClient
    Response = Struct.new(:status, :body, keyword_init: true) do
      def ok?
        status.between?(200, 299)
      end
    end

    class ConnectionError < StandardError; end

    def initialize(base_url:, token:, open_timeout: 5, read_timeout: 20)
      @base_uri = URI.parse(base_url)
      unless @base_uri.is_a?(URI::HTTP) && @base_uri.host.present?
        raise ArgumentError, "LEDGER_BASE_URL 必须是 http(s)://host[:port]"
      end

      @base_uri = @base_uri.dup
      @base_uri.path = "#{@base_uri.path.chomp('/')}/"
      @base_uri.query = nil
      @base_uri.fragment = nil
      @token = token
      @open_timeout = open_timeout
      @read_timeout = read_timeout
    end

    def get(path, query: {})
      uri = build_uri(path)
      params = query.to_h.transform_keys(&:to_s).reject { |_key, value| value.nil? }
      uri.query = URI.encode_www_form(params) if params.any?
      perform(Net::HTTP::Get.new(uri), uri)
    end

    def post(path, body:, headers: {})
      uri = build_uri(path)
      request = Net::HTTP::Post.new(uri)
      request.body = JSON.generate(body)
      perform(request, uri, headers)
    end

    def patch(path, body:)
      uri = build_uri(path)
      request = Net::HTTP::Patch.new(uri)
      request.body = JSON.generate(body)
      perform(request, uri)
    end

    private

    def build_uri(path)
      @base_uri.merge(path.sub(%r{\A/}, ""))
    end

    def perform(request, uri, extra_headers = {})
      request["Authorization"] = "Bearer #{@token}"
      request["Accept"] = "application/json"
      request["User-Agent"] = "ledger-mcp/#{LedgerMcpServer::VERSION}"
      extra_headers.each { |key, value| request[key] = value }
      request["Content-Type"] = "application/json" if request.body

      response = Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: @open_timeout,
        read_timeout: @read_timeout
      ) { |http| http.request(request) }

      Response.new(status: response.code.to_i, body: parse_body(response.body))
    rescue StandardError => e
      raise ConnectionError, e.message
    end

    def parse_body(raw_body)
      return {} if raw_body.blank?

      JSON.parse(raw_body)
    rescue JSON::ParserError
      { "raw" => raw_body.to_s }
    end
  end

  VERSION = "1.1.0"

  READ_ANNOTATIONS = {
    read_only_hint: true,
    destructive_hint: false,
    idempotent_hint: true,
    open_world_hint: false
  }.freeze
  WRITE_ANNOTATIONS = {
    read_only_hint: false,
    destructive_hint: false,
    idempotent_hint: true,
    open_world_hint: false
  }.freeze

  def self.from_env(env = ENV)
    base_url = env.fetch("LEDGER_BASE_URL", "http://127.0.0.1:3000")
    token = env["LEDGER_AGENT_TOKEN"].to_s.strip
    if token.empty?
      raise ArgumentError, "缺少 LEDGER_AGENT_TOKEN 环境变量"
    end

    allow_write = %w[1 true yes].include?(env.fetch("LEDGER_MCP_ALLOW_WRITE", "0").to_s.strip.downcase)
    new(base_url: base_url, token: token, allow_write: allow_write)
  end

  def initialize(base_url:, token:, allow_write: false, allow_read: true, client: nil)
    @client = client || ApiClient.new(base_url: base_url, token: token)
    @allow_write = allow_write
    @allow_read = allow_read
  end

  def build_server
    server = MCP::Server.new(
      name: "ledger",
      title: "Ledger",
      version: VERSION,
      description: "Personal finance ledger with accounts, categories and transactions",
      instructions: instructions
    )
    define_read_tools(server) if @allow_read
    define_write_tools(server) if @allow_write
    server
  end

  private

  def instructions
    text = if @allow_read
      <<~TEXT
        Ledger 是用户的个人记账系统。先调用 get_context 获取账户、分类和今天日期；
        写交易前先用 get_accounts 确认 account_id，用 get_context 确认 category_id 与分类类型匹配。
        若 expense 由另一个资金账户实际出款，必须传 funding_account_id；account_id 是记账/消费账户，
        funding_account_id 是实际出款账户（仅 expense、两者不同且同币种）。
        金额始终传正数，交易类型决定收入/支出方向；日期使用 YYYY-MM-DD。
        不得声称已完成工具未成功返回的操作。
        调用任何写入工具前，必须先向用户说明将写入的账户、金额、分类和日期，并获得用户明确确认。
      TEXT
    else
      <<~TEXT
        Ledger 是用户的个人记账系统。当前 Token 没有读取权限，只能使用写入工具。
        金额始终传正数，交易类型决定收入/支出方向；日期使用 YYYY-MM-DD。
        不得声称已完成工具未成功返回的操作。
        调用任何写入工具前，必须先向用户说明将写入的账户、金额、分类和日期，并获得用户明确确认。
      TEXT
    end
    return text unless @allow_write

    text + "create_transaction 每次重试都必须复用同一个 idempotency_key；修改前先读取当前交易。"
  end

  def define_read_tools(server)
    define_tool(
      server,
      name: "get_context",
      description: "获取当前日期、可见账户（含余额）、分类及分类层级。开始查询或记账前先调用。",
      input_schema: empty_schema,
      annotations: READ_ANNOTATIONS
    ) do |_args|
      call_api { @client.get("/api/v1/agent/context") }
    end

    define_tool(
      server,
      name: "get_accounts",
      description: "获取所有可见账户及当前余额。",
      input_schema: empty_schema,
      annotations: READ_ANNOTATIONS
    ) do |_args|
      call_api { @client.get("/api/v1/agent/accounts") }
    end

    define_tool(
      server,
      name: "list_transactions",
      description: "分页查询交易，可按账户、分类、收支类型、日期范围和关键词筛选；按日期倒序。",
      input_schema: list_transactions_schema,
      annotations: READ_ANNOTATIONS
    ) do |args|
      query = args.slice(:account_id, :category_id, :type, :start_date, :end_date, :q, :limit, :offset)
      call_api { @client.get("/api/v1/agent/transactions", query: query) }
    end

    define_tool(
      server,
      name: "get_transaction",
      description: "按交易 ID 获取单笔交易详情。",
      input_schema: {
        type: "object",
        properties: {
          id: { type: "integer", minimum: 1, description: "交易 ID" }
        },
        required: [ "id" ],
        additionalProperties: false
      },
      annotations: READ_ANNOTATIONS
    ) do |args|
      call_api { @client.get("/api/v1/agent/transactions/#{args.fetch(:id)}") }
    end
  end

  def define_write_tools(server)
    define_tool(
      server,
      name: "create_transaction",
      description: "创建一笔收入或支出。若 expense 的实际出款账户与记账账户不同，传 funding_account_id，" \
                   "同一事务自动补记资金来源转账。写入前必须获得用户确认；重试同一操作时复用同一个 idempotency_key。",
      input_schema: create_transaction_schema,
      annotations: WRITE_ANNOTATIONS
    ) do |args|
      idempotency_key = args.fetch(:idempotency_key).to_s
      body = args.slice(
        :type, :amount, :account_id, :funding_account_id, :category_id, :date, :name, :note, :notes, :currency
      )
      call_api do
        @client.post(
          "/api/v1/agent/transactions",
          body: body,
          headers: { "Idempotency-Key" => idempotency_key }
        )
      end
    end

    define_tool(
      server,
      name: "update_transaction",
      description: "修改普通交易的分类、名称或备注；传 null 可清除分类或备注。写入前先读取当前交易并确认变更。",
      input_schema: update_transaction_schema,
      annotations: WRITE_ANNOTATIONS
    ) do |args|
      body = args.slice(:category_id, :name, :note, :notes)
      call_api { @client.patch("/api/v1/agent/transactions/#{args.fetch(:id)}", body: body) }
    end
  end

  def define_tool(server, name:, description:, input_schema:, annotations:, &block)
    server.define_tool(
      name: name,
      description: description,
      input_schema: input_schema,
      annotations: annotations,
      &lambda do |**args|
        block.call(args.transform_keys(&:to_sym))
      end
    )
  end

  def empty_schema
    { type: "object", properties: {}, additionalProperties: false }
  end

  def list_transactions_schema
    {
      type: "object",
      properties: {
        account_id: { type: "integer", minimum: 1, description: "账户 ID" },
        category_id: { type: "integer", minimum: 1, description: "分类 ID" },
        type: { type: "string", enum: %w[income expense], description: "income=收入，expense=支出" },
        start_date: { type: "string", description: "起始日期（含），YYYY-MM-DD" },
        end_date: { type: "string", description: "结束日期（含），YYYY-MM-DD" },
        q: { type: "string", maxLength: 100, description: "名称或备注关键词" },
        limit: { type: "integer", minimum: 1, maximum: 200, default: 50 },
        offset: { type: "integer", minimum: 0, default: 0 }
      },
      additionalProperties: false
    }
  end

  def create_transaction_schema
    {
      type: "object",
      properties: {
        idempotency_key: {
          type: "string",
          minLength: 1,
          maxLength: 200,
          pattern: "^[!-~]+$",
          description: "本次写入的唯一幂等键（建议 UUID）；重试必须保持不变"
        },
        type: { type: "string", enum: %w[income expense], description: "income=收入，expense=支出" },
        amount: {
          type: [ "number", "string" ],
          description: "正数金额，最多两位小数；大额或需精确小数建议传字符串"
        },
        account_id: { type: "integer", minimum: 1, description: "账户 ID" },
        funding_account_id: {
          type: "integer",
          minimum: 1,
          description: "实际出款账户 ID；仅 expense 使用，必须与 account_id 不同且币种一致"
        },
        category_id: { type: "integer", minimum: 1, description: "分类 ID，类型须与交易类型一致" },
        date: { type: "string", description: "交易日期，YYYY-MM-DD" },
        name: { type: "string", maxLength: 200, description: "交易名称" },
        note: { type: "string", maxLength: 2000, description: "备注（兼容别名字段 notes）" },
        notes: { type: "string", maxLength: 2000, description: "备注（与 note 二选一）" },
        currency: { type: "string", pattern: "^[A-Za-z]{3}$", description: "币种，省略时使用账户币种" }
      },
      required: %w[idempotency_key type amount account_id date],
      additionalProperties: false
    }
  end

  def update_transaction_schema
    {
      type: "object",
      properties: {
        id: { type: "integer", minimum: 1, description: "交易 ID" },
        category_id: {
          type: [ "integer", "null" ],
          description: "新分类 ID；null 表示清除分类，必须与交易类型匹配"
        },
        name: { type: "string", minLength: 1, maxLength: 200, description: "新交易名称" },
        note: { type: [ "string", "null" ], maxLength: 2000, description: "新备注；null 表示清除备注" },
        notes: { type: [ "string", "null" ], maxLength: 2000, description: "新备注；null 表示清除备注（与 note 二选一）" }
      },
      required: [ "id" ],
      additionalProperties: false
    }
  end

  def call_api
    response = yield
    if response.ok?
      success_response(response.body)
    else
      error_response_from_api(response.status, response.body)
    end
  rescue ApiClient::ConnectionError
    error_response("api_unavailable", "无法连接 Ledger API，请确认服务已启动且 LEDGER_BASE_URL 配置正确")
  end

  def success_response(payload)
    MCP::Tool::Response.new(
      [ { type: "text", text: JSON.pretty_generate(payload) } ],
      structured_content: payload
    )
  end

  def error_response_from_api(status, payload)
    structured = if payload.is_a?(Hash) && payload["error"].is_a?(Hash)
      payload
    else
      {
        "success" => false,
        "error" => {
          "code" => "api_error",
          "message" => "Ledger API 返回 HTTP #{status}",
          "details" => payload.presence
        }.compact
      }
    end
    MCP::Tool::Response.new(
      [ { type: "text", text: JSON.pretty_generate(structured) } ],
      error: true,
      structured_content: structured
    )
  end

  def error_response(code, message)
    structured = {
      "success" => false,
      "error" => { "code" => code, "message" => message }
    }
    MCP::Tool::Response.new(
      [ { type: "text", text: JSON.pretty_generate(structured) } ],
      error: true,
      structured_content: structured
    )
  end
end
