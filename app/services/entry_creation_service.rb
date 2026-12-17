# frozen_string_literal: true

# Entry 创建服务
# 封装普通交易创建、转账创建、带资金来源的支出创建
class EntryCreationService
  class CreationError < StandardError; end

  # 获取指定日期的最大 sort_order
  def self.next_sort_order(account_id, date)
    max_order = Entry.where(account_id: account_id, date: date).maximum(:sort_order) || 0
    max_order + 1
  end

  # 创建普通收支 Entry
  def self.create_regular(type:, account_id:, amount:, date:, currency: "CNY", note: nil, name: nil, category_id: nil,
                          is_refund: false, refund_of_entry_id: nil)
    kind = type.downcase

    entry = nil
    Entry.transaction do
      sort_order = next_sort_order(account_id, date)

      entryable = Entryable::Transaction.create!(
        kind: kind,
        category_id: category_id,
        is_refund: is_refund,
        refund_of_entry_id: refund_of_entry_id
      )

      # 金额存储规则：
      # - 正常支出 (kind=expense, is_refund=false): -amount
      # - 买家退款 (kind=expense, is_refund=true): +amount (余额增加)
      # - 正常收入 (kind=income, is_refund=false): +amount
      # - 卖家退款 (kind=income, is_refund=true): -amount (余额减少)
      stored_amount = if kind == "income"
        is_refund ? -amount.to_d : amount.to_d
      else
        is_refund ? amount.to_d : -amount.to_d
      end

      entry = Entry.create!(
        account_id: account_id,
        date: date,
        name: name.presence || note.presence || "#{type == 'INCOME' ? '收入' : '支出'} #{amount}",
        amount: stored_amount,
        currency: currency,
        notes: note,
        entryable: entryable,
        sort_order: sort_order
      )
    end
    entry
  end

  # 创建转账 Entry 对（转出 + 转入）
  def self.create_transfer(from_account_id:, to_account_id:, amount:, date:, currency: "CNY", note: nil)
    amount = amount.to_d
    from_account = Account.find(from_account_id)
    to_account = Account.find(to_account_id)

    transfer_id = SecureRandom.uuid
    transfer_note = note.presence || "转账: #{from_account.name} → #{to_account.name}"

    Entry.transaction do
      # 在事务内获取 sort_order，避免并发竞态
      sort_order_out = next_sort_order(from_account_id, date)
      sort_order_in = next_sort_order(to_account_id, date)

      Entry.create!(
        account_id: from_account_id,
        date: date,
        name: transfer_note,
        amount: -amount,
        currency: currency,
        notes: note.presence,
        entryable: Entryable::Transaction.create!(kind: "expense"),
        transfer_id: transfer_id,
        sort_order: sort_order_out
      )

      Entry.create!(
        account_id: to_account_id,
        date: date,
        name: transfer_note,
        amount: amount,
        currency: currency,
        notes: note.presence,
        entryable: Entryable::Transaction.create!(kind: "income"),
        transfer_id: transfer_id,
        sort_order: sort_order_in
      )
    end

    transfer_id
  end

  # 创建带资金来源转账的支出/退款（先从资金来源账户转账到消费账户，再创建交易）
  def self.create_with_funding_transfer(funding_account_id:, destination_account_id:,
                                         amount:, date:, currency: "CNY", note: nil, category_id: nil,
                                         is_refund: false, refund_of_entry_id: nil, name: nil)
    amount = amount.to_d
    source_account = Account.find(funding_account_id)
    destination_account = Account.find(destination_account_id)

    transfer_in = nil
    expense_entry = nil
    transfer_out_entry = nil

    Entry.transaction do
      transfer_id = SecureRandom.uuid
      transfer_note = [
        "自动补记资金来源",
        source_account.name,
        "->",
        destination_account.name,
        (note.present? ? "（#{note}）" : nil)
      ].compact.join(" ")

      # 获取 sort_order
      sort_order_out = next_sort_order(source_account.id, date)
      sort_order_in = next_sort_order(destination_account.id, date)

      # 资金来源转账：转出（记录引用，用于关联实际支出的 parent_entry_id）
      transfer_out_entry = Entry.create!(
        account_id: source_account.id,
        date: date,
        name: transfer_note,
        amount: -amount,
        currency: currency,
        notes: note.presence,
        entryable: Entryable::Transaction.create!(kind: "expense"),
        transfer_id: transfer_id,
        sort_order: sort_order_out
      )

      # 资金来源转账：转入
      transfer_in = Entry.create!(
        account_id: destination_account.id,
        date: date,
        name: transfer_note,
        amount: amount,
        currency: currency,
        notes: note.presence,
        entryable: Entryable::Transaction.create!(kind: "income"),
        transfer_id: transfer_id,
        sort_order: sort_order_in
      )

      # 实际支出/退款（parent_entry_id 指向资金来源转出，用于全局视图排序聚合）
      sort_order_expense = next_sort_order(destination_account.id, date)
      expense_entryable = Entryable::Transaction.create!(
        kind: "expense",
        category_id: category_id,
        is_refund: is_refund,
        refund_of_entry_id: refund_of_entry_id
      )

      expense_entry = Entry.create!(
        account_id: destination_account.id,
        date: date,
        name: name.presence || note.presence || "支出 #{amount}",
        amount: is_refund ? amount : -amount,
        currency: currency,
        notes: note,
        entryable: expense_entryable,
        sort_order: sort_order_expense,
        parent_entry_id: transfer_out_entry.id
      )
    end

    # 返回转入 entry 和支出 entry（用于前端显示，两条记录）
    [ transfer_in, expense_entry ]
  end
end
