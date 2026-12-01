# frozen_string_literal: true

require "rails_helper"

# 账单明细改为服务端渲染（C 阶段 3）
RSpec.describe "Accounts bill entries as turbo_stream", type: :request do
  before { login }

  let(:account) { create(:account, :credit_card) }
  let(:turbo_headers) { { "Accept" => "text/vnd.turbo-stream.html" } }
  let(:range) do
    {
      start_date: Date.current.beginning_of_month.to_s,
      end_date: Date.current.end_of_month.to_s
    }
  end

  before do
    3.times do |i|
      create(:entry,
        account: account,
        entryable: create(:entryable_transaction, kind: "EXPENSE"),
        amount: -(100 + i),
        date: Date.current,
        name: "账单消费 #{i}")
    end
  end

  def fetch_bill_entries(extra = {})
    get "/accounts/#{account.id}/bills_entries",
        params: range.merge(extra),
        headers: turbo_headers
  end

  it "replaces the bill entries container" do
    fetch_bill_entries

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/vnd.turbo-stream.html")
    expect(response.body).to include('action="replace"')
    expect(response.body).to include('target="bill-entries-container"')
  end

  it "renders rows with amount sign markers used by the repay/spend filter" do
    fetch_bill_entries

    expect(response.body).to include('data-entry-amount-sign="out"')
    expect(response.body.scan(/data-entry-id=/).size).to eq(3)
  end

  it "renders the running balance column" do
    fetch_bill_entries

    expect(response.body).to include('data-field="balance"')
  end

  it "returns an empty container when the account is not a credit card" do
    cash = create(:account, name: "Cash Only")

    get "/accounts/#{cash.id}/bills_entries", params: range, headers: turbo_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('target="bill-entries-container"')
    expect(response.body).not_to include("data-entry-id=")
  end
end
