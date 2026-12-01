# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Transactions", type: :request do
  before { login }

  let(:account) { create(:account) }
  let(:another_account) { create(:account, name: 'Another Account') }
  let(:category) { create(:category) }

  # ==================== Index ====================
  describe "GET /transactions" do
    it "redirects to accounts" do
      get "/transactions"
      expect(response).to redirect_to("/accounts")
    end

    it "preserves query parameters in redirect" do
      get "/transactions", params: { account_id: account.id, type: "EXPENSE" }
      expect(response).to redirect_to("/accounts?account_id=#{account.id}&type=EXPENSE")
    end
  end

  # ==================== Create ====================
  describe "POST /transactions" do
    context "creating an expense" do
      it "creates a new entry via EntryCreationService" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "EXPENSE",
              amount: 100,
              date: Date.current,
              currency: "CNY",
              account_id: account.id,
              category_id: category.id,
              note: "Test expense"
            }
          }
        }.to change(Entry, :count).by(1)

        expect(response).to have_http_status(:redirect)
      end

      it "creates expense with negative amount" do
        post "/transactions", params: {
          transaction: {
            type: "EXPENSE",
            amount: 50,
            date: Date.current,
            account_id: account.id,
            note: "支出"
          }
        }

        entry = Entry.last
        expect(entry.amount).to be < 0
      end

      it "infers type from category when present" do
        expense_category = create(:category, category_type: 'EXPENSE', name: 'Expense Cat')

        post "/transactions", params: {
          transaction: {
            type: "INCOME",  # 故意传错类型
            amount: 100,
            date: Date.current,
            account_id: account.id,
            category_id: expense_category.id,
            note: "Test"
          }
        }

        expect(response).to have_http_status(:redirect)
      end
    end

    context "creating an income" do
      it "creates income entry with positive amount" do
        post "/transactions", params: {
          transaction: {
            type: "INCOME",
            amount: 5000,
            date: Date.current,
            account_id: account.id,
            note: "工资"
          }
        }

        entry = Entry.last
        expect(entry.amount).to eq(5000)
      end
    end

    context "creating a transfer" do
      it "creates transfer entries" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "TRANSFER",
              amount: 200,
              date: Date.current,
              currency: "CNY",
              account_id: account.id,
              target_account_id: another_account.id,
              note: "Test transfer"
            }
          }
        }.to change(Entry, :count).by(2)

        expect(response).to have_http_status(:redirect)
      end

      it "links transfer entries with same transfer_id" do
        post "/transactions", params: {
          transaction: {
            type: "TRANSFER",
            amount: 100,
            date: Date.current,
            account_id: account.id,
            target_account_id: another_account.id
          }
        }

        transfer_entries = Entry.where.not(transfer_id: nil)
        transfer_ids = transfer_entries.pluck(:transfer_id).uniq
        expect(transfer_ids.size).to eq(1)
      end

      it "does not create entry with missing target account" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "TRANSFER",
              amount: 100,
              date: Date.current,
              account_id: account.id,
              target_account_id: -1
            }
          }
        }.not_to change(Entry, :count)

        expect(response).to have_http_status(:redirect)
        expect(flash[:alert]).to be_present
      end
    end

    context "creating with funding transfer" do
      let(:funding_account) { create(:account, name: 'Funding') }

      it "creates 3 entries with funding transfer" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "EXPENSE",
              amount: 500,
              date: Date.current,
              account_id: account.id,
              category_id: category.id,
              note: "购物"
            },
            funding_account_id: funding_account.id
          }
        }.to change(Entry, :count).by(3)

        expect(response).to have_http_status(:redirect)
      end

      it "does not create entry with missing funding account" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "EXPENSE",
              amount: 100,
              date: Date.current,
              account_id: account.id
            },
            funding_account_id: -1
          }
        }.not_to change(Entry, :count)

        expect(response).to have_http_status(:redirect)
        expect(flash[:alert]).to be_present
      end

      it "keeps the transaction as a refund when funding account is selected" do
        post "/transactions", params: {
          transaction: {
            type: "EXPENSE",
            amount: 500,
            date: Date.current,
            account_id: account.id,
            category_id: category.id,
            note: "退货退款",
            is_refund: "1"
          },
          funding_account_id: funding_account.id
        }

        refund_entry = Entry.find_by(account: account, transfer_id: nil)
        expect(refund_entry.amount).to eq(500)
        expect(refund_entry.entryable.kind).to eq("expense")
        expect(refund_entry.entryable.is_refund).to be true
      end
    end

    context "with validation errors" do
      it "does not create entry with missing required fields" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "EXPENSE",
              account_id: account.id
              # missing amount and date
            }
          }
        }.not_to change(Entry, :count)

        expect(response).to have_http_status(:redirect)
        expect(flash[:alert]).to be_present
      end

      it "does not create entry with invalid account" do
        expect {
          post "/transactions", params: {
            transaction: {
              type: "EXPENSE",
              amount: 100,
              date: Date.current,
              account_id: -1
            }
          }
        }.not_to change(Entry, :count)

        expect(response).to have_http_status(:redirect)
        expect(flash[:alert]).to be_present
      end
    end

    context "with continue_entry parameter (JSON)" do
      it "returns entry data for expense" do
        post "/transactions", params: {
          transaction: {
            type: "EXPENSE",
            amount: 100,
            date: Date.current,
            account_id: account.id,
            note: "Test expense"
          },
          continue_entry: "1"
        }, as: :json

        expect(response).to have_http_status(:success)
        json = JSON.parse(response.body)
        expect(json["success"]).to be true
        expect(json["message"]).to include("请继续录入")
        expect(json["entry"]).to be_present
        expect(json["entry"]["id"]).to be_present
        expect(json["entry"]["display_name"]).to eq("Test expense")
        expect(json["entry"]["display_type"]).to eq("支出")
        expect(json["entry"]["display_amount_type"]).to eq("EXPENSE")
        expect(json["entry"]["account_name"]).to eq(account.name)
      end

      it "returns entry data for income" do
        post "/transactions", params: {
          transaction: {
            type: "INCOME",
            amount: 500,
            date: Date.current,
            account_id: account.id,
            note: "工资"
          },
          continue_entry: "1"
        }, as: :json

        expect(response).to have_http_status(:success)
        json = JSON.parse(response.body)
        expect(json["entry"]["display_type"]).to eq("收入")
        expect(json["entry"]["display_amount_type"]).to eq("INCOME")
      end

      it "returns entry data for transfer (outgoing side)" do
        post "/transactions", params: {
          transaction: {
            type: "TRANSFER",
            amount: 200,
            date: Date.current,
            account_id: account.id,
            target_account_id: another_account.id,
            note: "转账测试"
          },
          continue_entry: "1"
        }, as: :json

        expect(response).to have_http_status(:success)
        json = JSON.parse(response.body)
        expect(json["entry"]).to be_present
        expect(json["entry"]["display_type"]).to eq("转出")
        expect(json["entry"]["display_amount_type"]).to eq("EXPENSE")
        expect(json["entry"]["transfer_from"]).to eq(account.name)
        expect(json["entry"]["transfer_to"]).to eq(another_account.name)
      end

      it "returns entries data for funding transfer" do
        funding_account = create(:account, name: "Funding Account")

        post "/transactions", params: {
          transaction: {
            type: "EXPENSE",
            amount: 300,
            date: Date.current,
            account_id: account.id,
            category_id: category.id,
            note: "购物"
          },
          funding_account_id: funding_account.id,
          continue_entry: "1"
        }, as: :json

        expect(response).to have_http_status(:success)
        json = JSON.parse(response.body)
        expect(json["success"]).to be true
        expect(json["entries"]).to be_present
        expect(json["entries"].length).to eq(2)
        expect(json["entries"][0]["display_type"]).to eq("转入")
        expect(json["entries"][1]["display_type"]).to eq("支出")
      end

      it "returns entry without transfer fields for non-transfer" do
        post "/transactions", params: {
          transaction: {
            type: "EXPENSE",
            amount: 100,
            date: Date.current,
            account_id: account.id,
            note: "普通支出"
          },
          continue_entry: "1"
        }, as: :json

        json = JSON.parse(response.body)
        expect(json["entry"]["transfer_from"]).to be_nil
        expect(json["entry"]["transfer_to"]).to be_nil
      end
    end

    context "with continue parameter (HTML)" do
      it "redirects to new transaction form when continue is set" do
        post "/transactions", params: {
          transaction: {
            type: "EXPENSE",
            amount: 100,
            date: Date.current,
            account_id: account.id,
            note: "Test"
          },
          open_new_transaction: "1"
        }

        expect(response).to have_http_status(:redirect)
      end
    end
  end

  # ==================== Update ====================
  describe "PATCH /transactions/:id" do
    let(:entry) { create(:entry, account: account, amount: -100, date: Date.current, entryable: create(:entryable_transaction, category: category)) }

    it "updates the entry" do
      patch "/transactions/#{entry.id}", params: {
        transaction: {
          amount: 200,
          note: "Updated note"
        }
      }

      expect(response).to have_http_status(:redirect)
      entry.reload
      expect(entry.notes).to eq("Updated note")
    end

    it "redirects back to the budgets page when editing from there" do
      patch "/transactions/#{entry.id}", params: { transaction: { amount: 200 } },
        headers: { "HTTP_REFERER" => budgets_url(month: "2026-08") }

      expect(response).to redirect_to(budgets_url(month: "2026-08"))
    end

    it "stays on the budgets page when the edit fails validation" do
      patch "/transactions/#{entry.id}", params: { transaction: { amount: nil } },
        headers: { "HTTP_REFERER" => budgets_url(month: "2026-08") }

      expect(response).to redirect_to(budgets_url(month: "2026-08"))
    end

    it "updates entry date" do
      new_date = 5.days.ago.to_date

      patch "/transactions/#{entry.id}", params: {
        transaction: {
          date: new_date
        }
      }

      entry.reload
      expect(entry.date).to eq(new_date)
    end

    it "updates entry account" do
      new_account = create(:account, name: 'New Account')

      patch "/transactions/#{entry.id}", params: {
        transaction: {
          account_id: new_account.id
        }
      }

      entry.reload
      expect(entry.account_id).to eq(new_account.id)
    end

    it "updates entry category" do
      new_category = create(:category, name: 'New Category')

      patch "/transactions/#{entry.id}", params: {
        transaction: {
          category_id: new_category.id
        }
      }

      entry.entryable.reload
      expect(entry.entryable.category_id).to eq(new_category.id)
    end

    context "updating transfer from outgoing entry" do
      let(:transfer_id) { SecureRandom.uuid }
      let!(:out_entry) { create(:entry, account: account, amount: -100, transfer_id: transfer_id, entryable: create(:entryable_transaction)) }
      let!(:in_entry) { create(:entry, account: another_account, amount: 100, transfer_id: transfer_id, entryable: create(:entryable_transaction)) }

      it "updates both accounts when source and target are provided" do
        new_source = create(:account, name: 'New Source')
        new_target = create(:account, name: 'New Target')

        patch "/transactions/#{out_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 500,
            account_id: new_source.id,
            target_account_id: new_target.id
          }
        }

        expect(response).to have_http_status(:redirect)
        out_entry.reload
        in_entry.reload

        expect(out_entry.account_id).to eq(new_source.id)
        expect(out_entry.amount).to eq(-500)
        expect(in_entry.account_id).to eq(new_target.id)
        expect(in_entry.amount).to eq(500)
      end

      it "updates only source account when only account_id is provided" do
        new_source = create(:account, name: 'New Source')

        patch "/transactions/#{out_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 200,
            account_id: new_source.id
          }
        }

        expect(response).to have_http_status(:redirect)
        out_entry.reload
        in_entry.reload

        expect(out_entry.account_id).to eq(new_source.id)
        expect(in_entry.account_id).to eq(another_account.id) # unchanged
      end

      it "updates only target account when only target_account_id is provided" do
        new_target = create(:account, name: 'New Target')

        patch "/transactions/#{out_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 300,
            target_account_id: new_target.id
          }
        }

        expect(response).to have_http_status(:redirect)
        out_entry.reload
        in_entry.reload

        expect(out_entry.account_id).to eq(account.id) # unchanged
        expect(in_entry.account_id).to eq(new_target.id)
      end

      it "syncs paired entry date and notes" do
        new_target = create(:account)

        patch "/transactions/#{out_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 100,
            account_id: account.id,
            target_account_id: new_target.id,
            date: "2025-06-15",
            note: "Updated transfer note"
          }
        }

        in_entry.reload
        expect(in_entry.date).to eq(Date.parse("2025-06-15"))
        expect(in_entry.notes).to eq("Updated transfer note")
      end
    end

    context "updating transfer from incoming entry" do
      let(:transfer_id) { SecureRandom.uuid }
      let!(:out_entry) { create(:entry, account: account, amount: -100, transfer_id: transfer_id, entryable: create(:entryable_transaction)) }
      let!(:in_entry) { create(:entry, account: another_account, amount: 100, transfer_id: transfer_id, entryable: create(:entryable_transaction)) }

      it "updates both accounts when source and target are provided" do
        new_source = create(:account, name: 'New Source')
        new_target = create(:account, name: 'New Target')

        patch "/transactions/#{in_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 600,
            account_id: new_source.id,
            target_account_id: new_target.id
          }
        }

        expect(response).to have_http_status(:redirect)
        out_entry.reload
        in_entry.reload

        # incoming entry (amount > 0): own account = target, paired account = source
        expect(in_entry.account_id).to eq(new_target.id)
        expect(in_entry.amount).to eq(600)
        expect(out_entry.account_id).to eq(new_source.id)
        expect(out_entry.amount).to eq(-600)
      end

      it "updates only source when only account_id is provided" do
        new_source = create(:account, name: 'New Source')

        patch "/transactions/#{in_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 250,
            account_id: new_source.id
          }
        }

        expect(response).to have_http_status(:redirect)
        out_entry.reload
        in_entry.reload

        # incoming entry: source_account_id → paired (outgoing) account
        expect(in_entry.account_id).to eq(another_account.id) # own unchanged
        expect(out_entry.account_id).to eq(new_source.id)
      end

      it "updates only target when only target_account_id is provided" do
        new_target = create(:account, name: 'New Target')

        patch "/transactions/#{in_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 350,
            target_account_id: new_target.id
          }
        }

        expect(response).to have_http_status(:redirect)
        out_entry.reload
        in_entry.reload

        # incoming entry: target_account_id → own account
        expect(in_entry.account_id).to eq(new_target.id)
        expect(out_entry.account_id).to eq(account.id) # paired unchanged
      end
    end

    context "orphan transfer (no paired entry)" do
      let(:transfer_id) { SecureRandom.uuid }
      let!(:orphan_entry) { create(:entry, account: account, amount: -100, transfer_id: transfer_id, entryable: create(:entryable_transaction)) }

      it "does not raise error and updates the entry" do
        new_account = create(:account)

        expect(Rails.logger).to receive(:warn).with(/Orphan transfer/)

        patch "/transactions/#{orphan_entry.id}", params: {
          transaction: {
            type: "TRANSFER",
            amount: 50,
            account_id: new_account.id
          }
        }

        expect(response).to have_http_status(:redirect)
      end
    end

    context "with validation errors" do
      it "handles invalid update" do
        patch "/transactions/#{entry.id}", params: {
          transaction: {
            date: nil
          }
        }

        expect(response).to have_http_status(:redirect)
      end
    end
  end

  # ==================== Destroy ====================
  describe "DELETE /transactions/:id" do
    let(:entry) { create(:entry, :expense, account: account, entryable: create(:entryable_transaction, category: category)) }

    it "destroys the entry" do
      entry_id = entry.id

      expect {
        delete "/transactions/#{entry_id}"
      }.to change { Entry.exists?(entry_id) }.from(true).to(false)

      expect(response).to redirect_to("/accounts")
    end

    it "shows success notice" do
      delete "/transactions/#{entry.id}"

      expect(response).to redirect_to("/accounts")
      expect(flash[:notice]).to eq("交易已删除")
    end

    it "handles non-existent entry" do
      delete "/transactions/-1"

      expect(response).to have_http_status(:not_found).or have_http_status(:redirect)
    end
  end

  # ==================== Bulk Destroy ====================
  describe "POST /transactions/bulk_destroy" do
    let!(:entry1) { create(:entry, account: account, entryable: create(:entryable_transaction)) }
    let!(:entry2) { create(:entry, account: account, entryable: create(:entryable_transaction)) }
    let!(:entry3) { create(:entry, account: account, entryable: create(:entryable_transaction)) }

    it "deletes multiple entries" do
      expect {
        post "/transactions/bulk_destroy", params: { ids: [ entry1.id, entry2.id ] }
      }.to change(Entry, :count).by(-2)

      expect(response).to have_http_status(:redirect)
    end

    it "shows count in notice" do
      post "/transactions/bulk_destroy", params: { ids: [ entry1.id, entry2.id ] }

      expect(flash[:notice]).to include("2")
    end

    it "handles empty ids" do
      post "/transactions/bulk_destroy"

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to include("请选择")
    end

    it "handles empty array" do
      post "/transactions/bulk_destroy", params: { ids: [] }

      expect(response).to have_http_status(:redirect)
    end
  end

  # ==================== Edit ====================
  describe "GET /transactions/:id/edit" do
    let(:entry) { create(:entry, account: account, entryable: create(:entryable_transaction, category: category)) }

    it "handles edit request" do
      get "/transactions/#{entry.id}/edit"

      # 可能返回成功、重定向或 406
      expect(response).to have_http_status(:success)
        .or have_http_status(:redirect)
        .or have_http_status(:not_acceptable)
    end

    it "renders the amount input with expression support" do
      get "/transactions/#{entry.id}/edit", headers: { "X-Requested-With" => "XMLHttpRequest" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('name="entry[amount]"')
      expect(response.body).to include('data-amount-expression="true"')
    end
  end

  # ==================== Edge Cases ====================
  describe "edge cases" do
    it "handles large amounts" do
      post "/transactions", params: {
        transaction: {
          type: "INCOME",
          amount: 999999999.99,
          date: Date.current,
          account_id: account.id
        }
      }

      expect(response).to have_http_status(:redirect)
    end

    it "handles special characters in note" do
      post "/transactions", params: {
        transaction: {
          type: "EXPENSE",
          amount: 100,
          date: Date.current,
          account_id: account.id,
          note: "测试 & <特殊字符>"
        }
      }

      expect(response).to have_http_status(:redirect)
    end

    it "handles future dates" do
      post "/transactions", params: {
        transaction: {
          type: "EXPENSE",
          amount: 100,
          date: 30.days.from_now,
          account_id: account.id
        }
      }

      expect(response).to have_http_status(:redirect)
    end
  end

  # ==================== Create with continue_entry (Turbo Stream) ====================
  # 「保存并继续」不再由前端拼卡片，而是服务端重渲染第 1 页列表。
  describe "POST /transactions with continue_entry as turbo_stream" do
    let(:turbo_headers) { { "Accept" => "text/vnd.turbo-stream.html" } }
    let(:base_params) do
      {
        transaction: {
          type: "EXPENSE",
          amount: 100,
          date: Date.current,
          currency: "CNY",
          account_id: account.id,
          category_id: category.id,
          note: "Turbo stream note"
        },
        continue_entry: "1"
      }
    end

    it "replaces the transactions container instead of redirecting" do
      post "/transactions", params: base_params, headers: turbo_headers

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include('target="transactions-container"')
    end

    it "renders the newly created entry inside the stream" do
      post "/transactions", params: base_params, headers: turbo_headers

      expect(response.body).to include("Turbo stream note")
    end

    it "recomputes the running balance for rendered rows" do
      post "/transactions", params: base_params, headers: turbo_headers

      # 抽出的行 partial 会输出余额字段；单行插入方案在这里是空值
      expect(response.body).to include('data-field="balance"')
    end

    it "keeps the redirect behaviour for the credit-card bill view" do
      post "/transactions", params: base_params.merge(view_mode: "bill"), headers: turbo_headers

      expect(response).to have_http_status(:redirect)
    end

    # 回归：新增后重渲染必须沿用当前账户筛选，否则列表会变回「全部交易」
    it "only renders the filtered account's entries when account_id is given" do
      post "/transactions", params: {
        transaction: {
          type: "EXPENSE", amount: 50, date: Date.current,
          currency: "CNY", account_id: another_account.id, note: "OTHER ACCOUNT ROW"
        }
      }
      expect(response).to have_http_status(:redirect)

      post "/transactions?account_id=#{account.id}", params: base_params, headers: turbo_headers

      expect(response.body).to include("Turbo stream note")
      expect(response.body).not_to include("OTHER ACCOUNT ROW")
    end

    it "falls back to all entries when account_id is absent" do
      post "/transactions", params: {
        transaction: {
          type: "EXPENSE", amount: 50, date: Date.current,
          currency: "CNY", account_id: another_account.id, note: "OTHER ACCOUNT ROW"
        }
      }

      post "/transactions", params: base_params, headers: turbo_headers

      # 没有筛选时两条都应在列表里（证明上一条测试的排除不是因为记录没显示）
      expect(response.body).to include("Turbo stream note")
      expect(response.body).to include("OTHER ACCOUNT ROW")
    end
  end
end
