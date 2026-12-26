# frozen_string_literal: true

require "rails_helper"

# 「实际资金来源」会自动生成三条互相关联的记录：
#   转出（资金来源账户 -X）、转入（目标账户 +X）、支出（目标账户 -X，parent_entry_id 指向转出）
# 编辑任意一条都应该同步其余两条，否则金额/日期会互相矛盾。
RSpec.describe "Transactions funding group sync", type: :request do
  before { login }

  let(:funding) { create(:account, name: "资金来源账户") }
  let(:target) { create(:account, name: "目标账户") }
  let(:category) { create(:category) }

  def create_funding_expense(amount: 500)
    post "/transactions", params: {
      transaction: {
        type: "EXPENSE",
        amount: amount,
        date: Date.current.to_s,
        account_id: target.id,
        category_id: category.id,
        note: "午餐"
      },
      funding_account_id: funding.id
    }
    expect(response).to have_http_status(:redirect)
  end

  # 三条记录：转出 / 转入 / 支出
  def group
    out = Entry.where(account_id: funding.id).order(:id).last
    income = Entry.where(transfer_id: out.transfer_id).where.not(id: out.id).first
    expense = Entry.find_by(parent_entry_id: out.id)
    { out: out, income: income, expense: expense }
  end

  context "when editing the expense record" do
    it "syncs the amount to both transfer legs" do
      create_funding_expense(amount: 500)
      g = group

      patch "/transactions/#{g[:expense].id}", params: {
        transaction: {
          type: "EXPENSE", amount: 800, date: Date.current.to_s,
          account_id: target.id, category_id: category.id, note: "午餐"
        }
      }

      expect(g[:expense].reload.amount.to_i).to eq(-800)
      expect(g[:income].reload.amount.to_i).to eq(800)
      expect(g[:out].reload.amount.to_i).to eq(-800)
    end

    it "syncs the date to both transfer legs" do
      create_funding_expense(amount: 500)
      g = group
      new_date = Date.current - 3

      patch "/transactions/#{g[:expense].id}", params: {
        transaction: {
          type: "EXPENSE", amount: 500, date: new_date.to_s,
          account_id: target.id, category_id: category.id
        }
      }

      expect(g[:expense].reload.date).to eq(new_date)
      expect(g[:income].reload.date).to eq(new_date)
      expect(g[:out].reload.date).to eq(new_date)
    end

    it "moves the expense and incoming transfer leg to a different destination account" do
      create_funding_expense(amount: 500)
      g = group
      new_target = create(:account, name: "新目标账户")

      patch "/transactions/#{g[:expense].id}", params: {
        transaction: {
          type: "EXPENSE", amount: 500, date: Date.current.to_s,
          account_id: new_target.id, category_id: category.id, note: "午餐"
        },
        funding_account_id: funding.id
      }

      expect(g[:expense].reload.account_id).to eq(new_target.id)
      expect(g[:income].reload.account_id).to eq(new_target.id)
      expect(g[:out].reload.account_id).to eq(funding.id)
      expect(g[:income].reload.name).to eq("自动补记资金来源 #{funding.name} -> #{new_target.name}（午餐）")
      expect(g[:out].reload.name).to eq(g[:income].name)
    end
  end

  context "when editing a transfer leg" do
    it "syncs the amount back to the expense" do
      create_funding_expense(amount: 500)
      g = group

      patch "/transactions/#{g[:income].id}", params: {
        transaction: {
          type: "TRANSFER", amount: 300, date: Date.current.to_s,
          account_id: funding.id, target_account_id: target.id
        }
      }

      expect(g[:income].reload.amount.to_i).to eq(300)
      expect(g[:out].reload.amount.to_i).to eq(-300)
      expect(g[:expense].reload.amount.to_i).to eq(-300)
      expect(g[:out].reload.account_id).to eq(funding.id)
      expect(g[:income].reload.account_id).to eq(target.id)
      expect(g[:expense].reload.account_id).to eq(target.id)
    end
  end

  context "when editing a plain two-leg transfer" do
    it "does not treat it as a funding group" do
      other = create(:account, name: "另一个账户")
      post "/transactions", params: {
        transaction: {
          type: "TRANSFER", amount: 100, date: Date.current.to_s,
          account_id: funding.id, target_account_id: other.id
        }
      }

      out_entry = Entry.where(account_id: funding.id, transfer_id: Entry.where.not(transfer_id: nil).last&.transfer_id).first
      expect(out_entry).to be_present

      patch "/transactions/#{out_entry.id}", params: {
        transaction: {
          type: "TRANSFER", amount: 150, date: Date.current.to_s,
          account_id: funding.id, target_account_id: other.id
        }
      }

      legs = Entry.where(transfer_id: out_entry.transfer_id).order(:amount)
      expect(legs.map { |e| e.amount.to_i }).to eq([ -150, 150 ])
    end
  end
end

# 编辑弹窗需要呈现「支出类别 + 支出账户 + 实际资金来源」，与新建交易一致
RSpec.describe "Transactions funding group edit form", type: :request do
  before { login }

  let(:funding) { create(:account, name: "资金来源账户") }
  let(:target) { create(:account, name: "目标账户") }
  let(:category) { create(:category) }
  let(:xhr) { { "X-Requested-With" => "XMLHttpRequest" } }

  def create_funding_expense(amount: 500)
    post "/transactions", params: {
      transaction: {
        type: "EXPENSE", amount: amount, date: Date.current.to_s,
        account_id: target.id, category_id: category.id, note: "午餐"
      },
      funding_account_id: funding.id
    }
    out = Entry.where(account_id: funding.id).order(:id).last
    income = Entry.where(transfer_id: out.transfer_id).where.not(id: out.id).first
    expense = Entry.find_by(parent_entry_id: out.id)
    { out: out, income: income, expense: expense }
  end

  it "shows the funding source field when editing the expense record" do
    g = create_funding_expense

    get "/transactions/#{g[:expense].id}/edit", headers: xhr

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="edit-funding-account-field"')
    expect(response.body).to include(funding.name)
  end

  it "uses an edit-specific id for the account hidden input" do
    g = create_funding_expense

    get "/transactions/#{g[:expense].id}/edit", headers: xhr

    expect(response.body).to include('id="edit_transaction_account_id"')
    expect(response.body).not_to include('id="transaction_account_id"')
  end

  it "renders the expense form even when editing a transfer leg" do
    g = create_funding_expense

    get "/transactions/#{g[:income].id}/edit", headers: xhr

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="edit-funding-account-field"')
    # 表单提交目标是支出记录，而不是被点击的转账腿
    expect(response.body).to include("/transactions/#{g[:expense].id}")
  end

  it "does not show the funding field for plain transfers" do
    other = create(:account, name: "普通转入账户")
    post "/transactions", params: {
      transaction: {
        type: "TRANSFER", amount: 100, date: Date.current.to_s,
        account_id: funding.id, target_account_id: other.id
      }
    }
    leg = Entry.where(account_id: funding.id).order(:id).last

    get "/transactions/#{leg.id}/edit", headers: xhr

    expect(response.body).not_to include('id="edit-funding-account-field"')
  end

  it "moves the transfer leg to a different funding account" do
    g = create_funding_expense
    new_funding = create(:account, name: "新资金来源")

    patch "/transactions/#{g[:expense].id}", params: {
      transaction: {
        type: "EXPENSE", amount: 500, date: Date.current.to_s,
        account_id: target.id, category_id: category.id, note: "午餐"
      },
      funding_account_id: new_funding.id
    }

    expect(g[:out].reload.account_id).to eq(new_funding.id)
    expect(g[:expense].reload.account_id).to eq(target.id)
    expect(g[:income].reload.account_id).to eq(target.id)
  end
end
