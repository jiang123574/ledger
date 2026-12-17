module AgentApi
  class TransactionCreator
    ALLOWED_FIELDS = %w[type amount account_id funding_account_id category_id date name note notes currency].freeze
    MAX_AMOUNT = BigDecimal("1000000000000")

    def initialize(token:, payload:, idempotency_key:, request_id:, request_ip:, user_agent:)
      @token = token
      @payload = payload
      @idempotency_key = idempotency_key
      @request_id = request_id
      @request_ip = request_ip
      @user_agent = user_agent
    end

    def call
      Idempotency.validate_key!(@idempotency_key)
      validate_payload_shape!

      fingerprint = Idempotency.fingerprint(@payload)
      existing = find_idempotency_record
      return replay(existing, fingerprint) if existing

      attributes = validated_attributes
      persist(attributes, fingerprint)
    rescue ActiveRecord::RecordNotUnique
      existing = find_idempotency_record
      raise unless existing

      replay(existing, fingerprint)
    end

    private

    def find_idempotency_record
      AgentApiIdempotencyKey.active.find_by(agent_api_token_id: @token.id, key: @idempotency_key)
    end

    def validate_payload_shape!
      unless @payload.is_a?(Hash)
        raise Error.new("invalid_request", "请求体必须是 JSON 对象", status: 400)
      end

      unknown_fields = @payload.keys.map(&:to_s) - ALLOWED_FIELDS
      return if unknown_fields.empty?

      raise Error.new(
        "invalid_request",
        "请求参数无效",
        status: 422,
        details: unknown_fields.map { |field| "#{field}: 不支持的字段" }
      )
    end

    def validated_attributes
      type = validate_type!
      account = find_account!
      funding_account = find_funding_account!(type, account)
      category = find_category!(type)

      {
        type: type,
        amount: validate_amount!,
        account_id: account.id,
        funding_account_id: funding_account&.id,
        category_id: category&.id,
        date: validate_date!,
        name: validate_name!,
        notes: validate_notes!,
        currency: validate_currency!(account)
      }
    end

    def validate_type!
      raw_type = required_value("type")
      invalid!("type", "必须是 income 或 expense") unless raw_type.is_a?(String)

      type = raw_type.strip.downcase
      invalid!("type", "必须是 income 或 expense") unless %w[income expense].include?(type)
      type
    end

    def find_account!
      account_id = parse_positive_integer!(required_value("account_id"), "account_id")
      account = Account.visible.find_by(id: account_id)
      return account if account

      raise Error.new(
        "account_not_found",
        "找不到指定账户",
        status: 404,
        details: [ "account_id: #{account_id}" ]
      )
    end

    def find_funding_account!(type, account)
      raw_funding_id = @payload["funding_account_id"]
      return if raw_funding_id.nil?

      invalid!("funding_account_id", "仅 expense 交易支持") unless type == "expense"

      funding_account_id = parse_positive_integer!(raw_funding_id, "funding_account_id")
      funding_account = Account.visible.find_by(id: funding_account_id)
      unless funding_account
        raise Error.new(
          "account_not_found",
          "找不到指定账户",
          status: 404,
          details: [ "funding_account_id: #{funding_account_id}" ]
        )
      end

      invalid!("funding_account_id", "不能与 account_id 相同") if funding_account.id == account.id
      if funding_account.currency != account.currency
        invalid!("funding_account_id", "对应账户币种必须与 account_id 对应账户一致")
      end
      funding_account
    end

    def find_category!(type)
      raw_category_id = @payload["category_id"]
      return if raw_category_id.nil?

      category_id = parse_positive_integer!(raw_category_id, "category_id")
      category = Category.find_by(id: category_id)
      unless category
        raise Error.new(
          "category_not_found",
          "找不到指定分类",
          status: 422,
          details: [ "category_id: #{category_id}" ]
        )
      end

      if category.category_type != type.upcase
        invalid!("category_id", "分类类型必须与交易类型一致")
      end
      category
    end

    def validate_amount!
      raw_amount = required_value("amount")
      unless raw_amount.is_a?(Numeric) || raw_amount.is_a?(String)
        invalid!("amount", "必须是正数，最多两位小数")
      end

      amount_string = raw_amount.to_s.strip
      unless amount_string.match?(/\A\d+(\.\d{1,2})?\z/)
        invalid!("amount", "必须是正数，最多两位小数")
      end

      amount = BigDecimal(amount_string)
      unless amount.positive? && amount <= MAX_AMOUNT
        invalid!("amount", "必须大于 0 且不超过 #{MAX_AMOUNT.to_i}")
      end
      amount
    end

    def validate_date!
      raw_date = required_value("date")
      unless raw_date.is_a?(String) && raw_date.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        invalid!("date", "必须是 YYYY-MM-DD 格式")
      end

      Date.iso8601(raw_date)
    rescue Date::Error
      invalid!("date", "不是有效日期")
    end

    def validate_name!
      return if !@payload.key?("name") || @payload["name"].nil?

      name = @payload["name"]
      invalid!("name", "必须是字符串") unless name.is_a?(String)
      name = name.strip
      invalid!("name", "不能超过 200 个字符") if name.length > 200
      name.presence
    end

    def validate_notes!
      if @payload.key?("note") && @payload.key?("notes")
        invalid!("note", "不能同时提供 note 和 notes")
      end

      key = @payload.key?("notes") ? "notes" : "note"
      return unless @payload.key?(key) && !@payload[key].nil?

      notes = @payload[key]
      invalid!(key, "必须是字符串") unless notes.is_a?(String)
      notes = notes.strip
      invalid!(key, "不能超过 2000 个字符") if notes.length > 2000
      notes.presence
    end

    def validate_currency!(account)
      raw_currency = @payload["currency"]
      return account.currency if raw_currency.nil?

      unless raw_currency.is_a?(String) && raw_currency.match?(/\A[A-Za-z]{3}\z/)
        invalid!("currency", "必须是 3 位字母币种代码")
      end

      currency = raw_currency.upcase
      if currency != account.currency
        invalid!("currency", "必须与账户币种 #{account.currency} 一致")
      end
      currency
    end

    def persist(attributes, fingerprint)
      response_body = nil

      AgentApiIdempotencyKey.transaction(requires_new: true) do
        AgentApiIdempotencyKey.expired
          .where(agent_api_token_id: @token.id, key: @idempotency_key)
          .delete_all

        idempotency = AgentApiIdempotencyKey.create!(
          agent_api_token: @token,
          key: @idempotency_key,
          request_hash: fingerprint,
          response_body: {}
        )

        entry, funding_transfer = create_entry(attributes)
        response_body = { success: true, transaction: Serializer.transaction(entry) }
        response_body[:funding_transfer] = funding_transfer if funding_transfer
        idempotency.update!(
          response_status: 201,
          response_body: response_body,
          resource_id: entry.id
        )

        AgentApiAuditLog.create!(
          agent_api_token: @token,
          token_name: @token.name,
          action: "create_transaction",
          resource_type: "Entry",
          resource_id: entry.id,
          request_id: @request_id,
          metadata: audit_metadata(attributes, entry, funding_transfer)
        )
      end

      { status: 201, body: response_body, replayed: false }
    end

    def create_entry(attributes)
      unless attributes[:funding_account_id]
        return [
          EntryCreationService.create_regular(
            type: attributes[:type].upcase,
            account_id: attributes[:account_id],
            amount: attributes[:amount],
            date: attributes[:date],
            currency: attributes[:currency],
            note: attributes[:notes],
            name: attributes[:name],
            category_id: attributes[:category_id]
          ),
          nil
        ]
      end

      transfer_in, entry = EntryCreationService.create_with_funding_transfer(
        funding_account_id: attributes[:funding_account_id],
        destination_account_id: attributes[:account_id],
        amount: attributes[:amount],
        date: attributes[:date],
        currency: attributes[:currency],
        note: attributes[:notes],
        category_id: attributes[:category_id],
        name: attributes[:name]
      )
      transfer_out = Entry.find(entry.parent_entry_id)
      balances = Serializer.accounts(
        Account.where(id: [ attributes[:funding_account_id], attributes[:account_id] ])
      ).index_by { |row| row[:id] }

      [
        entry,
        {
          transfer_id: transfer_out.transfer_id,
          transfer_out_entry_id: transfer_out.id,
          transfer_in_entry_id: transfer_in.id,
          from_account: balances.fetch(attributes[:funding_account_id]),
          to_account: balances.fetch(attributes[:account_id])
        }
      ]
    end

    def replay(record, fingerprint)
      if record.request_hash != fingerprint
        raise Error.new(
          "idempotency_conflict",
          "相同 Idempotency-Key 已用于不同的请求内容",
          status: 409
        )
      end
      if record.response_status.blank?
        raise Error.new(
          "idempotency_in_progress",
          "相同 Idempotency-Key 的请求正在处理，请稍后重试",
          status: 409
        )
      end

      { status: record.response_status, body: record.response_body, replayed: true }
    end

    def audit_metadata(attributes, entry, funding_transfer = nil)
      metadata = {
        "account_id" => entry.account_id,
        "type" => attributes[:type],
        "category_id" => attributes[:category_id],
        "date" => attributes[:date].iso8601,
        "idempotency_key" => @idempotency_key,
        "amount" => format("%.2f", attributes[:amount]),
        "currency" => attributes[:currency],
        "name" => attributes[:name],
        "notes" => attributes[:notes],
        "request_ip" => @request_ip,
        "user_agent" => @user_agent
      }
      return metadata unless funding_transfer

      metadata.merge(
        "funding_account_id" => attributes[:funding_account_id],
        "funding_transfer_id" => funding_transfer[:transfer_id],
        "funding_transfer_out_entry_id" => funding_transfer[:transfer_out_entry_id],
        "funding_transfer_in_entry_id" => funding_transfer[:transfer_in_entry_id]
      )
    end

    def required_value(key)
      return @payload[key] if @payload.key?(key) && !@payload[key].nil?

      invalid!(key, "为必填项")
    end

    def parse_positive_integer!(value, field)
      number = if value.is_a?(Integer)
        value
      elsif value.is_a?(String) && value.match?(/\A[1-9]\d*\z/)
        value.to_i
      end

      invalid!(field, "必须是正整数") unless number&.positive?
      invalid!(field, "超过允许范围") if number > Limits::MAX_DATABASE_ID
      number
    end

    def invalid!(field, message)
      raise Error.new(
        "invalid_request",
        "请求参数无效",
        status: 422,
        details: [ "#{field}: #{message}" ]
      )
    end
  end
end
