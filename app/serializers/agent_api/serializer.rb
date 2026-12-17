module AgentApi
  module Serializer
    module_function

    def context
      account_rows = accounts(Account.visible)
      category_rows = categories

      {
        success: true,
        today: Date.current.iso8601,
        accounts: account_rows,
        categories: category_rows
      }
    end

    def accounts(scope = Account.visible)
      records = scope.order(:sort_order, :id).to_a
      return [] if records.empty?

      balances = Account.where(id: records.map(&:id))
        .joins("LEFT JOIN entries ON entries.account_id = accounts.id AND entries.entryable_type = 'Entryable::Transaction'")
        .group("accounts.id")
        .pluck(Arel.sql("accounts.id, accounts.initial_balance + COALESCE(SUM(entries.amount), 0)"))
        .to_h

      records.map do |account|
        balance = balances.fetch(account.id, account.initial_balance)
        {
          id: account.id,
          name: account.name,
          type: account.type,
          type_label: account.type_name,
          currency: account.currency,
          balance: amount_string(balance),
          include_in_total: ActiveModel::Type::Boolean.new.cast(account.include_in_total)
        }
      end
    end

    def categories
      records = Category.order(:type, :sort_order, :name).to_a
      by_id = records.index_by(&:id)

      records.map do |category|
        {
          id: category.id,
          name: category.name,
          type: category.category_type,
          full_name: category_full_name(category, by_id),
          parent_id: category.parent_id,
          active: category.active
        }
      end
    end

    def transaction(entry)
      transaction = entry.entryable
      account = entry.account
      category = transaction.category

      {
        id: entry.id,
        date: entry.date.iso8601,
        name: entry.name,
        notes: entry.notes,
        amount: amount_string(entry.amount.abs),
        signed_amount: amount_string(entry.amount),
        currency: entry.currency,
        type: transaction.kind,
        category: category && category_summary(category),
        account: {
          id: account.id,
          name: account.name,
          type: account.type,
          currency: account.currency
        },
        transfer: entry.transfer_id.present?,
        created_at: entry.created_at.iso8601,
        updated_at: entry.updated_at.iso8601
      }
    end

    def category_summary(category)
      { id: category.id, name: category.name, type: category.category_type }
    end

    def category_full_name(category, by_id)
      names = []
      seen = {}
      current = category
      while current && !seen[current.id]
        names.unshift(current.name)
        seen[current.id] = true
        current = by_id[current.parent_id]
      end
      names.join(" > ")
    end

    def amount_string(value)
      whole, fraction = value.to_d.to_s("F").split(".", 2)
      fraction = (fraction || "").sub(/0+\z/, "")
      fraction = fraction.ljust(2, "0") if fraction.length < 2
      "#{whole}.#{fraction}"
    end
  end
end
