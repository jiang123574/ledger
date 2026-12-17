# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Agent API", type: :request do
  around do |example|
    previous_key = ENV["LEDGER_API_KEY"]
    ENV["LEDGER_API_KEY"] = "spec-external-key"
    example.run
  ensure
    ENV["LEDGER_API_KEY"] = previous_key
  end

  let!(:write_credentials) do
    AgentApiToken.issue!(name: "spec-write-#{SecureRandom.hex(4)}", scopes: %w[read write])
  end
  let(:write_token) { write_credentials.first }
  let(:write_raw) { write_credentials.last }

  let!(:account) do
    create(:account, name: "现金账户", initial_balance: 1000, currency: "CNY", sort_order: 1)
  end
  let!(:other_account) do
    create(:account, name: "备用账户", initial_balance: 200, currency: "CNY", sort_order: 2)
  end
  let!(:hidden_account) do
    create(:account, name: "隐藏账户", initial_balance: 0, hidden: true, sort_order: 3)
  end
  let!(:expense_parent) do
    create(:category, name: "日常", category_type: "EXPENSE", sort_order: 2)
  end
  let!(:expense_category) do
    create(:category, name: "餐饮", parent: expense_parent, category_type: "EXPENSE", sort_order: 1)
  end
  let!(:income_category) do
    create(:category, name: "工资", category_type: "INCOME", sort_order: 1)
  end
  let!(:inactive_category) do
    create(:category, name: "已停用", category_type: "EXPENSE", active: false, sort_order: 0)
  end
  let!(:other_expense_category) do
    create(:category, name: "交通", category_type: "EXPENSE", sort_order: 1)
  end

  let!(:expense_entry) do
    EntryCreationService.create_regular(
      type: "EXPENSE",
      account_id: account.id,
      amount: BigDecimal("25.50"),
      date: Date.current,
      category_id: expense_category.id,
      name: "午饭拉面",
      note: "同事聚餐"
    )
  end
  let!(:income_entry) do
    EntryCreationService.create_regular(
      type: "INCOME",
      account_id: account.id,
      amount: BigDecimal("5000"),
      date: 2.days.ago,
      category_id: income_category.id,
      name: "月薪"
    )
  end
  let!(:other_entry) do
    EntryCreationService.create_regular(
      type: "EXPENSE",
      account_id: other_account.id,
      amount: BigDecimal("10"),
      date: 3.days.ago,
      category_id: expense_category.id,
      name: "备用金支出"
    )
  end
  let!(:hidden_entry) do
    EntryCreationService.create_regular(
      type: "EXPENSE",
      account_id: hidden_account.id,
      amount: BigDecimal("9.99"),
      date: Date.current,
      category_id: expense_category.id,
      name: "隐藏交易"
    )
  end
  let!(:valuation_entry) do
    create(:entry, :valuation, account: account, name: "房产估值", amount: 100, date: 4.days.ago)
  end

  def headers_for(raw_token = write_raw, extra = {})
    { "Authorization" => "Bearer #{raw_token}", "ACCEPT" => "application/json" }.merge(extra)
  end

  def parsed
    JSON.parse(response.body)
  end

  def json_headers(raw_token = write_raw, extra = {})
    headers_for(raw_token, { "CONTENT_TYPE" => "application/json" }.merge(extra))
  end

  def create_transaction(payload = nil, key: SecureRandom.uuid, token: write_raw, extra_headers: {}, **inline_payload)
    payload ||= inline_payload
    post "/api/v1/agent/transactions",
      params: JSON.generate(payload),
      headers: json_headers(token, { "Idempotency-Key" => key }.merge(extra_headers))
  end

  def update_transaction(id, payload = nil, token: write_raw, extra_headers: {}, **inline_payload)
    payload ||= inline_payload
    patch "/api/v1/agent/transactions/#{id}",
      params: JSON.generate(payload),
      headers: json_headers(token, extra_headers)
  end

  def issue_token(scopes:, name: nil)
    AgentApiToken.issue!(
      name: name || "spec-#{scopes.join('-')}-#{SecureRandom.hex(4)}",
      scopes: scopes
    ).last
  end

  def make_entry(name: "待修改交易", category: expense_category, amount: BigDecimal("20"), date: Date.current)
    EntryCreationService.create_regular(
      type: "EXPENSE",
      account_id: account.id,
      amount: amount,
      date: date,
      category_id: category.id,
      name: name,
      note: "原备注"
    )
  end

  describe "authentication and scopes" do
    it "rejects a missing, invalid, or revoked token with JSON and no-store" do
      get "/api/v1/agent/context", headers: { "ACCEPT" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
      expect(parsed.dig("error", "code")).to eq("unauthorized")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["WWW-Authenticate"]).to be_present

      get "/api/v1/agent/context", headers: headers_for("lag_not-a-real-token")
      expect(response).to have_http_status(:unauthorized)

      token, raw = AgentApiToken.issue!(name: "revoked-#{SecureRandom.hex(4)}", scopes: %w[read])
      token.revoke!
      get "/api/v1/agent/context", headers: headers_for(raw)
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns token metadata for an active token without requiring read scope" do
      write_only_raw = issue_token(scopes: %w[write], name: "mcp-identity")

      get "/api/v1/agent/token", headers: headers_for(write_only_raw)

      expect(response).to have_http_status(:ok)
      expect(parsed).to eq(
        "success" => true,
        "token" => {
          "name" => "mcp-identity",
          "scopes" => [ "write" ],
          "expires_at" => nil
        }
      )
      expect(response.body).not_to include(write_only_raw)
      expect(response.body).not_to include("token_digest")
    end

    it "allows read endpoints for a read-only token but blocks writes" do
      read_raw = issue_token(scopes: %w[read])

      get "/api/v1/agent/context", headers: headers_for(read_raw)
      expect(response).to have_http_status(:ok)

      get "/api/v1/agent/transactions", headers: headers_for(read_raw)
      expect(response).to have_http_status(:ok)

      expect {
        create_transaction(
          { type: "expense", amount: 1, account_id: account.id, date: Date.current.iso8601 },
          token: read_raw
        )
      }.not_to change(Entry, :count)
      expect(response).to have_http_status(:forbidden)
      expect(parsed.dig("error", "code")).to eq("insufficient_scope")

      expect {
        update_transaction(expense_entry.id, { name: "越权修改" }, token: read_raw)
      }.not_to change { expense_entry.reload.name }
      expect(response).to have_http_status(:forbidden)
    end

    it "does not allow a write-only token to read" do
      write_only_raw = issue_token(scopes: %w[write])

      get "/api/v1/agent/transactions", headers: headers_for(write_only_raw)
      expect(response).to have_http_status(:forbidden)
      expect(parsed.dig("error", "code")).to eq("insufficient_scope")

      get "/api/v1/agent/transactions/#{expense_entry.id}", headers: headers_for(write_only_raw)
      expect(response).to have_http_status(:forbidden)
      expect(parsed.dig("error", "code")).to eq("insufficient_scope")
    end

    it "does not let a write-only token read transaction details through PATCH" do
      entry = make_entry
      write_only_raw = issue_token(scopes: %w[write])

      expect {
        update_transaction(entry.id, { name: "越权修改" }, token: write_only_raw)
      }.not_to change(AgentApiAuditLog, :count)

      expect(response).to have_http_status(:forbidden)
      expect(parsed.dig("error", "code")).to eq("insufficient_scope")
      expect(response.body).not_to include(entry.name)
      expect(entry.reload.name).to eq("待修改交易")
      expect(entry.entryable.reload.category_id).to eq(expense_category.id)
    end
  end

  describe "GET /api/v1/agent/context" do
    it "returns today, visible account balances, and all categories with paths" do
      get "/api/v1/agent/context", headers: headers_for

      expect(response).to have_http_status(:ok)
      expect(parsed["success"]).to be(true)
      expect(parsed["today"]).to eq(Date.current.iso8601)

      visible_ids = parsed["accounts"].pluck("id")
      expect(visible_ids).to eq([ account.id, other_account.id ])
      expect(visible_ids).not_to include(hidden_account.id)
      cash = parsed["accounts"].find { |row| row["id"] == account.id }
      expect(cash["balance"]).to eq("5974.50")
      expect(cash["type_label"]).to be_present

      child = parsed["categories"].find { |row| row["id"] == expense_category.id }
      expect(child["full_name"]).to eq("日常 > 餐饮")
      expect(child["type"]).to eq("EXPENSE")
      expect(parsed["categories"].map { |row| row["id"] }).to include(inactive_category.id)
      inactive = parsed["categories"].find { |row| row["id"] == inactive_category.id }
      expect(inactive["active"]).to be(false)
    end

    it "rejects unknown query parameters" do
      get "/api/v1/agent/context?include_hidden=1", headers: headers_for

      expect(response).to have_http_status(:unprocessable_content)
      expect(parsed.dig("error", "code")).to eq("invalid_request")
    end
  end

  describe "GET /api/v1/agent/accounts" do
    it "returns visible accounts with computed balances" do
      get "/api/v1/agent/accounts", headers: headers_for

      expect(response).to have_http_status(:ok)
      accounts = parsed.fetch("accounts")
      expect(accounts.pluck("id")).to eq([ account.id, other_account.id ])
      expect(accounts.find { |row| row["id"] == account.id }["balance"]).to eq("5974.50")
      expect(accounts.find { |row| row["id"] == other_account.id }["balance"]).to eq("190.00")
    end
  end

  describe "GET /api/v1/agent/transactions" do
    it "lists only visible regular transactions, newest first, without valuations" do
      get "/api/v1/agent/transactions", headers: headers_for

      expect(response).to have_http_status(:ok)
      expect(parsed["success"]).to be(true)
      ids = parsed.fetch("transactions").pluck("id")
      expect(ids).to eq([ expense_entry.id, income_entry.id, other_entry.id ])
      expect(ids).not_to include(hidden_entry.id, valuation_entry.id)
      expect(parsed.dig("pagination", "total")).to eq(3)
      expect(parsed.dig("pagination", "has_more")).to be(false)

      expense = parsed["transactions"].first
      expect(expense).to include(
        "name" => "午饭拉面",
        "notes" => "同事聚餐",
        "amount" => "25.50",
        "signed_amount" => "-25.50",
        "type" => "expense",
        "transfer" => false
      )
      expect(expense.dig("category", "id")).to eq(expense_category.id)
      expect(expense.dig("account", "id")).to eq(account.id)
    end

    it "filters by account, category subtree, type, dates, and keyword" do
      get "/api/v1/agent/transactions", params: { account_id: other_account.id }, headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ other_entry.id ])

      get "/api/v1/agent/transactions", params: { category_id: expense_parent.id }, headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ expense_entry.id, other_entry.id ])

      get "/api/v1/agent/transactions", params: { type: "income" }, headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ income_entry.id ])

      get "/api/v1/agent/transactions",
        params: { start_date: 2.days.ago.to_date.iso8601, end_date: Date.current.iso8601 },
        headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ expense_entry.id, income_entry.id ])

      get "/api/v1/agent/transactions", params: { q: "聚餐" }, headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ expense_entry.id ])

      get "/api/v1/agent/transactions", params: { q: "月薪" }, headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ income_entry.id ])
    end

    it "paginates with a stable total and has_more flag" do
      get "/api/v1/agent/transactions", params: { limit: 2, offset: 0 }, headers: headers_for
      expect(response).to have_http_status(:ok)
      expect(parsed["transactions"].pluck("id")).to eq([ expense_entry.id, income_entry.id ])
      expect(parsed.dig("pagination", "total")).to eq(3)
      expect(parsed.dig("pagination", "has_more")).to be(true)

      get "/api/v1/agent/transactions", params: { limit: 2, offset: 2 }, headers: headers_for
      expect(parsed["transactions"].pluck("id")).to eq([ other_entry.id ])
      expect(parsed.dig("pagination", "has_more")).to be(false)
    end

    it "returns validation errors for invalid filters" do
      get "/api/v1/agent/transactions?unexpected=1", headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)
      expect(parsed.dig("error", "code")).to eq("invalid_request")

      get "/api/v1/agent/transactions/#{expense_entry.id}?unexpected=1", headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)
      expect(parsed.dig("error", "code")).to eq("invalid_request")

      get "/api/v1/agent/transactions", params: { limit: 201 }, headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)

      get "/api/v1/agent/transactions", params: { type: "transfer" }, headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)

      get "/api/v1/agent/transactions", params: { start_date: "2026-02-30" }, headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)

      get "/api/v1/agent/transactions",
        params: { start_date: Date.current.iso8601, end_date: 1.day.ago.iso8601 },
        headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)

      get "/api/v1/agent/transactions", params: { q: "x" * 101 }, headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)

      get "/api/v1/agent/transactions", params: { account_id: hidden_account.id }, headers: headers_for
      expect(response).to have_http_status(:not_found)
      expect(parsed.dig("error", "code")).to eq("account_not_found")

      get "/api/v1/agent/transactions", params: { category_id: 0 }, headers: headers_for
      expect(response).to have_http_status(:unprocessable_content)

      huge_integer = "9" * 40
      %w[offset account_id category_id].each do |field|
        get "/api/v1/agent/transactions", params: { field => huge_integer }, headers: headers_for
        expect(response).to have_http_status(:unprocessable_content), "expected 422 for #{field}"
        expect(parsed.dig("error", "code")).to eq("invalid_request")
        expect(parsed.dig("error", "details").to_s).to include(field)
      end
    end
  end

  describe "GET /api/v1/agent/transactions/:id" do
    it "returns one visible regular transaction and marks transfer rows" do
      get "/api/v1/agent/transactions/#{expense_entry.id}", headers: headers_for
      expect(response).to have_http_status(:ok)
      expect(parsed.dig("transaction", "id")).to eq(expense_entry.id)

      EntryCreationService.create_transfer(
        from_account_id: account.id,
        to_account_id: other_account.id,
        amount: 50,
        date: Date.current
      )
      transfer_entry = Entry.visible.transactions_only.where.not(transfer_id: nil).first
      get "/api/v1/agent/transactions/#{transfer_entry.id}", headers: headers_for
      expect(response).to have_http_status(:ok)
      expect(parsed.dig("transaction", "transfer")).to be(true)
    end

    it "returns 404 for hidden, non-transaction, missing, and malformed ids" do
      [ hidden_entry.id, valuation_entry.id, 0, "abc", "9" * 40 ].each do |id|
        get "/api/v1/agent/transactions/#{id}", headers: headers_for
        expect(response).to have_http_status(:not_found)
        expect(parsed.dig("error", "code")).to eq("transaction_not_found")
      end
    end
  end

  describe "POST /api/v1/agent/transactions" do
    let(:valid_expense) do
      {
        type: "expense",
        amount: "12.30",
        account_id: account.id,
        category_id: expense_category.id,
        date: Date.current.iso8601,
        name: "咖啡",
        note: "下午提神"
      }
    end

    it "creates an expense, updates balance/budget, and writes an audit log" do
      single_budget = SingleBudget.create!(
        name: "餐饮预算",
        start_date: Date.current.beginning_of_month,
        end_date: Date.current.end_of_month,
        status: "active",
        total_amount: 0
      )
      budget_item = BudgetItem.create!(
        single_budget: single_budget,
        category: expense_category,
        name: "餐饮",
        amount: 500
      )

      key = SecureRandom.uuid
      expect {
        create_transaction(valid_expense, key: key, extra_headers: { "User-Agent" => "review-agent/1.0" })
      }.to change(Entry, :count).by(1)
        .and change(AgentApiIdempotencyKey, :count).by(1)
        .and change(AgentApiAuditLog, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotency-Replayed"]).to be_nil
      expect(response.headers["Cache-Control"]).to include("no-store")
      transaction = parsed.fetch("transaction")
      expect(transaction).to include(
        "name" => "咖啡",
        "notes" => "下午提神",
        "amount" => "12.30",
        "signed_amount" => "-12.30",
        "type" => "expense",
        "currency" => "CNY"
      )
      expect(transaction.dig("category", "id")).to eq(expense_category.id)
      expect(transaction.dig("account", "id")).to eq(account.id)

      entry = Entry.find(transaction["id"])
      expect(entry.amount).to eq(BigDecimal("-12.30"))
      expect(entry.entryable).to be_a(Entryable::Transaction)
      expect(entry.entryable.kind).to eq("expense")

      expect(budget_item.reload.spent_amount).to eq(BigDecimal("57.79"))

      get "/api/v1/agent/accounts", headers: headers_for
      expect(parsed["accounts"].find { |row| row["id"] == account.id }["balance"]).to eq("5962.20")

      audit = AgentApiAuditLog.order(:id).last
      expect(audit.agent_api_token).to eq(write_token)
      expect(audit.token_name).to eq(write_token.name)
      expect(audit.action).to eq("create_transaction")
      expect(audit.resource_type).to eq("Entry")
      expect(audit.resource_id).to eq(entry.id)
      expect(audit.request_id).to be_present
      expect(audit.metadata).to include(
        "account_id" => account.id,
        "type" => "expense",
        "category_id" => expense_category.id,
        "idempotency_key" => key,
        "amount" => "12.30",
        "currency" => "CNY",
        "name" => "咖啡",
        "notes" => "下午提神",
        "request_ip" => "127.0.0.1",
        "user_agent" => "review-agent/1.0"
      )
      expect(audit.metadata.to_s).not_to include(write_raw)
    end

    it "creates income with positive storage and optional category/name defaults" do
      create_transaction(
        type: "income",
        amount: 1234.5,
        account_id: account.id,
        date: Date.current.iso8601,
        note: "稿费"
      )

      expect(response).to have_http_status(:created)
      transaction = parsed.fetch("transaction")
      expect(transaction).to include(
        "type" => "income",
        "name" => "稿费",
        "amount" => "1234.50",
        "signed_amount" => "1234.50"
      )
      expect(transaction["category"]).to be_nil
      expect(Entry.find(transaction["id"]).amount).to eq(BigDecimal("1234.50"))
    end

    it "replays the exact response for the same token, key, and payload" do
      key = SecureRandom.uuid
      create_transaction(valid_expense, key: key)
      expect(response).to have_http_status(:created)
      first_body = response.body

      reversed_payload = valid_expense.to_a.reverse.to_h
      expect {
        create_transaction(reversed_payload, key: key)
      }.not_to change(Entry, :count)

      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotency-Replayed"]).to eq("true")
      expect(JSON.parse(response.body)).to eq(JSON.parse(first_body))
      expect(AgentApiIdempotencyKey.count).to eq(1)
      expect(AgentApiAuditLog.count).to eq(1)
    end

    it "invalidates account and entry caches again when replaying a committed create" do
      key = SecureRandom.uuid
      create_transaction(valid_expense, key: key)
      expect(response).to have_http_status(:created)

      allow(CacheBuster).to receive(:bump).and_call_original
      create_transaction(valid_expense, key: key)

      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotency-Replayed"]).to eq("true")
      expect(CacheBuster).to have_received(:bump).with(:entries)
      expect(CacheBuster).to have_received(:bump).with(:accounts)
    end

    it "expires idempotency records after seven days and allows the key to be reused" do
      key = SecureRandom.uuid
      create_transaction(valid_expense, key: key)
      expect(response).to have_http_status(:created)

      record = AgentApiIdempotencyKey.find_by!(key: key)
      expect(record.expires_at).to be_within(5.seconds).of(7.days.from_now)
      record.update_columns(expires_at: 1.second.ago)

      expect {
        create_transaction(valid_expense, key: key)
      }.to change(Entry, :count).by(1)
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotency-Replayed"]).to be_nil
      expect(AgentApiIdempotencyKey.where(key: key).count).to eq(1)
      expect(AgentApiIdempotencyKey.find_by!(key: key).expires_at).to be > Time.current
    end

    it "rejects reuse of a key with a different payload and scopes keys to the token" do
      key = SecureRandom.uuid
      create_transaction(valid_expense, key: key)
      expect(response).to have_http_status(:created)

      changed = valid_expense.merge(amount: "13.30")
      expect {
        create_transaction(changed, key: key)
      }.not_to change(Entry, :count)
      expect(response).to have_http_status(:conflict)
      expect(parsed.dig("error", "code")).to eq("idempotency_conflict")

      second_raw = issue_token(scopes: %w[read write])
      expect {
        create_transaction(valid_expense, key: key, token: second_raw)
      }.to change(Entry, :count).by(1)
      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotency-Replayed"]).to be_nil
    end

    it "allows retrying the same key after a validation failure" do
      key = SecureRandom.uuid
      invalid = valid_expense.merge(amount: "0")
      create_transaction(invalid, key: key)
      expect(response).to have_http_status(:unprocessable_content)
      expect(AgentApiIdempotencyKey.count).to eq(0)

      expect {
        create_transaction(valid_expense, key: key)
      }.to change(Entry, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "requires a valid Idempotency-Key header" do
      payload = JSON.generate(valid_expense)

      post "/api/v1/agent/transactions",
        params: payload,
        headers: json_headers
      expect(response).to have_http_status(:bad_request)
      expect(parsed.dig("error", "code")).to eq("missing_idempotency_key")

      post "/api/v1/agent/transactions",
        params: payload,
        headers: json_headers(write_raw, "Idempotency-Key" => "contains a space")
      expect(response).to have_http_status(:bad_request)
      expect(parsed.dig("error", "code")).to eq("invalid_idempotency_key")

      post "/api/v1/agent/transactions",
        params: payload,
        headers: json_headers(write_raw, "Idempotency-Key" => "x" * 201)
      expect(response).to have_http_status(:bad_request)
      expect(parsed.dig("error", "code")).to eq("invalid_idempotency_key")
    end

    it "requires JSON content type and a well-formed JSON object" do
      key = SecureRandom.uuid
      post "/api/v1/agent/transactions",
        params: JSON.generate(valid_expense),
        headers: headers_for(write_raw, "Idempotency-Key" => key)
      expect(response).to have_http_status(:unsupported_media_type)
      expect(parsed.dig("error", "code")).to eq("unsupported_media_type")

      post "/api/v1/agent/transactions",
        params: "{not-json",
        headers: json_headers(write_raw, "Idempotency-Key" => key)
      expect(response).to have_http_status(:bad_request)
      expect(parsed.dig("error", "code")).to eq("invalid_json")

      post "/api/v1/agent/transactions",
        params: "[]",
        headers: json_headers(write_raw, "Idempotency-Key" => key)
      expect(response).to have_http_status(:bad_request)
      expect(parsed.dig("error", "code")).to eq("invalid_json")
    end

    it "rejects JSON request bodies larger than 16 KiB before parsing them" do
      key = SecureRandom.uuid
      oversized = valid_expense.merge(note: "x" * 17_000)

      expect {
        create_transaction(oversized, key: key)
      }.not_to change(Entry, :count)

      expect(response).to have_http_status(413)
      expect(parsed.dig("error", "code")).to eq("payload_too_large")
      expect(AgentApiIdempotencyKey.where(key: key)).to be_empty
      expect(AgentApiAuditLog.where(request_id: request.request_id)).to be_empty
    end

    context "with funding_account_id" do
      let!(:funding_account) do
        create(:account, name: "工资卡", initial_balance: 1000, currency: "CNY", sort_order: 4)
      end
      let!(:spending_account) do
        create(:account, name: "支付宝消费", initial_balance: 0, currency: "CNY", sort_order: 5)
      end
      let(:foreign_account) do
        create(:account, name: "美元账户", initial_balance: 0, currency: "USD", sort_order: 6)
      end
      let(:funding_payload) do
        {
          type: "expense",
          amount: "111.00",
          account_id: spending_account.id,
          funding_account_id: funding_account.id,
          category_id: expense_category.id,
          date: Date.current.iso8601,
          name: "买咖啡胶囊",
          note: "日常补货"
        }
      end

      it "creates the actual expense plus its funding transfer and returns refreshed balances" do
        key = SecureRandom.uuid

        expect {
          create_transaction(funding_payload, key: key)
        }.to change(Entry, :count).by(3)
          .and change(AgentApiIdempotencyKey, :count).by(1)
          .and change(AgentApiAuditLog, :count).by(1)

        expect(response).to have_http_status(:created)
        transaction = parsed.fetch("transaction")
        expect(transaction).to include(
          "name" => "买咖啡胶囊",
          "amount" => "111.00",
          "signed_amount" => "-111.00",
          "type" => "expense"
        )
        expect(transaction.dig("account", "id")).to eq(spending_account.id)

        transfer = parsed.fetch("funding_transfer")
        transfer_out = Entry.find(transfer.fetch("transfer_out_entry_id"))
        transfer_in = Entry.find(transfer.fetch("transfer_in_entry_id"))
        expect(transfer.fetch("transfer_id")).to be_present
        expect(transfer_out).to have_attributes(
          account_id: funding_account.id,
          amount: BigDecimal("-111.00"),
          transfer_id: transfer.fetch("transfer_id")
        )
        expect(transfer_in).to have_attributes(
          account_id: spending_account.id,
          amount: BigDecimal("111.00"),
          transfer_id: transfer.fetch("transfer_id")
        )

        expense = Entry.find(transaction.fetch("id"))
        expect(expense.amount).to eq(BigDecimal("-111.00"))
        expect(expense.parent_entry_id).to eq(transfer_out.id)
        expect(expense.transfer_id).to be_nil
        expect(transfer.dig("from_account", "id")).to eq(funding_account.id)
        expect(transfer.dig("from_account", "balance")).to eq("889.00")
        expect(transfer.dig("to_account", "id")).to eq(spending_account.id)
        expect(transfer.dig("to_account", "balance")).to eq("0.00")

        audit = AgentApiAuditLog.order(:id).last
        expect(audit.metadata).to include(
          "account_id" => spending_account.id,
          "funding_account_id" => funding_account.id,
          "funding_transfer_id" => transfer.fetch("transfer_id"),
          "funding_transfer_out_entry_id" => transfer_out.id,
          "funding_transfer_in_entry_id" => transfer_in.id
        )
      end

      it "counts only the actual expense against budgets" do
        single_budget = SingleBudget.create!(
          name: "咖啡预算",
          start_date: Date.current.beginning_of_month,
          end_date: Date.current.end_of_month,
          status: "active",
          total_amount: 0
        )
        budget_item = BudgetItem.create!(
          single_budget: single_budget,
          category: expense_category,
          name: "咖啡",
          amount: 500
        )
        BudgetItem.refresh_for_category(expense_category.id)
        before_spent = budget_item.reload.spent_amount

        create_transaction(funding_payload)

        expect(response).to have_http_status(:created)
        expect(budget_item.reload.spent_amount - before_spent).to eq(BigDecimal("111.00"))
      end

      it "replays a composite create without duplicating entries and conflicts on changed funding" do
        key = SecureRandom.uuid
        create_transaction(funding_payload, key: key)
        expect(response).to have_http_status(:created)
        first_body = JSON.parse(response.body)

        expect {
          create_transaction(funding_payload, key: key)
        }.not_to change { [ Entry.count, AgentApiIdempotencyKey.count, AgentApiAuditLog.count ] }
        expect(response).to have_http_status(:created)
        expect(response.headers["Idempotency-Replayed"]).to eq("true")
        expect(JSON.parse(response.body)).to eq(first_body)

        changed = funding_payload.merge(funding_account_id: other_account.id)
        expect {
          create_transaction(changed, key: key)
        }.not_to change(Entry, :count)
        expect(response).to have_http_status(:conflict)
        expect(parsed.dig("error", "code")).to eq("idempotency_conflict")
      end

      it "rejects invalid funding_account_id values without side effects" do
        cases = [
          [ funding_payload.merge(funding_account_id: spending_account.id), 422 ],
          [ funding_payload.merge(funding_account_id: foreign_account.id), 422 ],
          [ funding_payload.merge(funding_account_id: hidden_account.id), 404 ],
          [ funding_payload.merge(funding_account_id: 9_999_999), 404 ],
          [ funding_payload.merge(funding_account_id: 10**30), 422 ],
          [ funding_payload.merge(funding_account_id: "abc"), 422 ],
          [ funding_payload.merge(funding_account_id: 0), 422 ],
          [ funding_payload.merge(type: "income", category_id: nil), 422 ]
        ]

        cases.each do |payload, status|
          expect {
            create_transaction(payload, key: SecureRandom.uuid)
          }.not_to change { [ Entry.count, AgentApiIdempotencyKey.count, AgentApiAuditLog.count ] }

          expect(response.status).to eq(status), "expected #{status}, got #{response.status}: #{response.body}"
          expect(parsed.dig("error", "details").to_s).to include("funding_account_id")
        end
      end

      it "rolls back entries, idempotency record, and audit when composite persistence fails" do
        payload = funding_payload
        key = SecureRandom.uuid
        created_entries = 0
        allow(Entry).to receive(:create!).and_wrap_original do |original, **attributes|
          created_entries += 1
          raise ActiveRecord::RecordInvalid.new(Entry.new) if created_entries == 3

          original.call(**attributes)
        end

        expect {
          create_transaction(payload, key: key)
        }.not_to change { [ Entry.count, AgentApiIdempotencyKey.count, AgentApiAuditLog.count ] }

        expect(response).to have_http_status(:unprocessable_content)
        expect(parsed.dig("error", "code")).to eq("validation_error")
        expect(AgentApiIdempotencyKey.where(key: key)).to be_empty
      end
    end

    it "rejects unknown fields and invalid amount/date/category/account values" do
      cases = [
        [ valid_expense.merge(unexpected: 1), "unexpected" ],
        [ valid_expense.merge(amount: "abc"), "amount" ],
        [ valid_expense.merge(amount: "0"), "amount" ],
        [ valid_expense.merge(amount: "-1"), "amount" ],
        [ valid_expense.merge(amount: "1.234"), "amount" ],
        [ valid_expense.merge(amount: "1000000000000.01"), "amount" ],
        [ valid_expense.merge(date: "2026-02-30"), "date" ],
        [ valid_expense.merge(date: "2026/01/01"), "date" ],
        [ valid_expense.merge(category_id: income_category.id), "category_id" ],
        [ valid_expense.merge(category_id: 9_999_999), "category_id" ],
        [ valid_expense.merge(currency: "USD"), "currency" ],
        [ valid_expense.merge(note: "a", notes: "b"), "note" ],
        [ valid_expense.except(:account_id), "account_id" ],
        [ valid_expense.merge(account_id: hidden_account.id), "account_id" ],
        [ valid_expense.merge(account_id: 10**30), "account_id" ],
        [ valid_expense.merge(category_id: 10**30), "category_id" ]
      ]

      cases.each do |payload, field|
        key = SecureRandom.uuid
        expect { create_transaction(payload, key: key) }.not_to change(Entry, :count)
        expect([ 404, 422 ]).to include(response.status), "expected 404/422 for #{field}, got #{response.status}: #{response.body}"
        expect(parsed.dig("error", "details").to_s).to include(field) unless parsed.dig("error", "code") == "account_not_found"
      end
    end
  end

  describe "PATCH /api/v1/agent/transactions/:id" do
    it "updates editable fields and records before/after audit metadata" do
      entry = make_entry
      old_category_id = expense_category.id

      expect {
        update_transaction(
          entry.id,
          { name: "晚餐", note: "家庭聚餐", category_id: other_expense_category.id },
          extra_headers: { "User-Agent" => "review-agent/1.0" }
        )
      }.to change(AgentApiAuditLog, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(parsed.dig("transaction", "id")).to eq(entry.id)
      expect(parsed.dig("transaction", "name")).to eq("晚餐")
      expect(parsed.dig("transaction", "notes")).to eq("家庭聚餐")
      expect(parsed.dig("transaction", "category", "id")).to eq(other_expense_category.id)
      expect(entry.reload.entryable.reload.category_id).to eq(other_expense_category.id)

      audit = AgentApiAuditLog.order(:id).last
      expect(audit.action).to eq("update_transaction")
      expect(audit.resource_id).to eq(entry.id)
      expect(audit.metadata).to include(
        "before" => { "category_id" => old_category_id, "name" => "待修改交易", "notes" => "原备注" },
        "after" => { "category_id" => other_expense_category.id, "name" => "晚餐", "notes" => "家庭聚餐" }
      )
      expect(audit.metadata["changed_fields"]).to contain_exactly("category_id", "name", "notes")
      expect(audit.metadata).to include(
        "request_ip" => "127.0.0.1",
        "user_agent" => "review-agent/1.0"
      )
      expect(audit.metadata.to_s).not_to include(write_raw)
    end

    it "clears category and notes with explicit null" do
      entry = make_entry
      update_transaction(entry.id, category_id: nil, note: nil)

      expect(response).to have_http_status(:ok)
      expect(parsed.dig("transaction", "category")).to be_nil
      expect(parsed.dig("transaction", "notes")).to be_nil
      entry.reload
      expect(entry.entryable.reload.category_id).to be_nil
      expect(entry.notes).to be_nil
    end

    it "does not write an audit row for a no-op update" do
      entry = make_entry

      expect {
        update_transaction(entry.id, name: entry.name, note: entry.notes)
      }.not_to change(AgentApiAuditLog, :count)
      expect(response).to have_http_status(:ok)
      expect(parsed.dig("transaction", "name")).to eq(entry.name)
    end

    it "refresh budget spent amount when moving a transaction between categories" do
      entry = make_entry(amount: BigDecimal("40"))
      single_budget = SingleBudget.create!(
        name: "交通预算",
        start_date: Date.current.beginning_of_month,
        end_date: Date.current.end_of_month,
        status: "active",
        total_amount: 0
      )
      food_item = BudgetItem.create!(
        single_budget: single_budget,
        category: expense_category,
        name: "餐饮",
        amount: 300
      )
      transport_item = BudgetItem.create!(
        single_budget: single_budget,
        category: other_expense_category,
        name: "交通",
        amount: 300
      )
      BudgetItem.refresh_for_category(expense_category.id)
      BudgetItem.refresh_for_category(other_expense_category.id)
      before_food = food_item.reload.spent_amount
      before_transport = transport_item.reload.spent_amount

      update_transaction(entry.id, category_id: other_expense_category.id)
      expect(response).to have_http_status(:ok)

      expect(food_item.reload.spent_amount).to eq(before_food - 40)
      expect(transport_item.reload.spent_amount).to eq(before_transport + 40)
    end

    it "rolls back the entry, audit, and budget refresh together when a budget refresh fails" do
      entry = make_entry(amount: BigDecimal("40"))
      single_budget = SingleBudget.create!(
        name: "回滚测试预算",
        start_date: Date.current.beginning_of_month,
        end_date: Date.current.end_of_month,
        status: "active",
        total_amount: 0
      )
      food_item = BudgetItem.create!(
        single_budget: single_budget,
        category: expense_category,
        name: "餐饮",
        amount: 300
      )
      transport_item = BudgetItem.create!(
        single_budget: single_budget,
        category: other_expense_category,
        name: "交通",
        amount: 300
      )
      food_before = food_item.reload.spent_amount
      transport_before = transport_item.reload.spent_amount
      refresh_calls = 0
      allow(BudgetItem).to receive(:refresh_for_category).and_wrap_original do |original_method, category_id, **options|
        refresh_calls += 1
        raise "budget refresh failed" if refresh_calls == 2

        original_method.call(category_id, **options)
      end

      expect {
        update_transaction(entry.id, category_id: other_expense_category.id, name: "不应保存")
      }.to raise_error(RuntimeError, "budget refresh failed")

      expect(entry.reload.name).to eq("待修改交易")
      expect(entry.entryable.reload.category_id).to eq(expense_category.id)
      expect(AgentApiAuditLog.where(resource_id: entry.id, action: "update_transaction")).to be_empty
      expect(food_item.reload.spent_amount).to eq(food_before)
      expect(transport_item.reload.spent_amount).to eq(transport_before)
      expect(refresh_calls).to eq(2)
    end

    it "rejects invalid update payloads without changing the transaction" do
      entry = make_entry
      original_name = entry.name

      cases = [
        [ {}, "request", "invalid_request" ],
        [ { unexpected: 1 }, "unexpected", "invalid_request" ],
        [ { name: nil }, "name", "invalid_request" ],
        [ { name: " " }, "name", "invalid_request" ],
        [ { name: "x" * 201 }, "name", "invalid_request" ],
        [ { category_id: 0 }, "category_id", "invalid_request" ],
        [ { category_id: 9_999_999 }, "category_id", "category_not_found" ],
        [ { category_id: 10**30 }, "category_id", "invalid_request" ],
        [ { category_id: income_category.id }, "category_id", "invalid_request" ],
        [ { note: 123 }, "note", "invalid_request" ],
        [ { note: "x" * 2001 }, "note", "invalid_request" ],
        [ { note: "a", notes: "b" }, "note", "invalid_request" ]
      ]

      cases.each do |payload, field, code|
        expect { update_transaction(entry.id, payload) }.not_to change(AgentApiAuditLog, :count)
        expect(response).to have_http_status(:unprocessable_content), "expected 422 for #{payload.inspect}"
        expect(parsed.dig("error", "code")).to eq(code)
        expect(parsed.dig("error", "details").to_s).to include(field)
        expect(entry.reload.name).to eq(original_name)
        expect(entry.entryable.reload.category_id).to eq(expense_category.id)
      end
    end

    it "returns 404 for hidden, valuation, missing, or malformed ids" do
      [ hidden_entry.id, valuation_entry.id, 0, "abc", "9" * 40 ].each do |id|
        update_transaction(id, name: "新名称")
        expect(response).to have_http_status(:not_found)
        expect(parsed.dig("error", "code")).to eq("transaction_not_found")
      end
    end

    it "refuses to edit transfer rows" do
      EntryCreationService.create_transfer(
        from_account_id: account.id,
        to_account_id: other_account.id,
        amount: 50,
        date: Date.current
      )
      transfer_entry = Entry.visible.transactions_only.where.not(transfer_id: nil).first

      expect {
        update_transaction(transfer_entry.id, name: "改转账")
      }.not_to change(AgentApiAuditLog, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(parsed.dig("error", "code")).to eq("unsupported_transaction")
    end

    it "requires JSON content type and an object body" do
      entry = make_entry
      patch "/api/v1/agent/transactions/#{entry.id}",
        params: "not-json",
        headers: headers_for
      expect(response).to have_http_status(:unsupported_media_type)

      patch "/api/v1/agent/transactions/#{entry.id}",
        params: "{bad",
        headers: json_headers
      expect(response).to have_http_status(:bad_request)
      expect(parsed.dig("error", "code")).to eq("invalid_json")
    end
  end
end
