module AgentApi
  class TransactionUpdater
    ALLOWED_FIELDS = %w[category_id name note notes].freeze

    def initialize(token:, id:, payload:, request_id:, request_ip:, user_agent:)
      @token = token
      @id = id
      @payload = payload
      @request_id = request_id
      @request_ip = request_ip
      @user_agent = user_agent
    end

    def call
      validate_payload_shape!
      entry = find_transaction!
      ensure_updatable!(entry)
      changes = validated_changes(entry)

      if changes.empty?
        return { entry: entry, changed: false }
      end

      before = snapshot(entry)
      result = apply_changes(entry, changes, before)
      return { entry: entry, changed: false } unless result[:changed]

      CacheBuster.bump(:budgets) if result[:changed_fields].include?("category_id")

      { entry: entry.reload, changed: true }
    end

    private

    def validate_payload_shape!
      unless @payload.is_a?(Hash)
        raise Error.new("invalid_request", "请求体必须是 JSON 对象", status: 400)
      end

      unknown_fields = @payload.keys.map(&:to_s) - ALLOWED_FIELDS
      if unknown_fields.any?
        raise Error.new(
          "invalid_request",
          "请求参数无效",
          status: 422,
          details: unknown_fields.map { |field| "#{field}: 不支持的字段" }
        )
      end

      return if @payload.any?

      invalid!("request", "至少提供一个可修改字段")
    end

    def find_transaction!
      id = @id.to_s
      unless id.match?(/\A[1-9]\d*\z/)
        raise Error.new("transaction_not_found", "找不到指定交易", status: 404)
      end
      if id.to_i > Limits::MAX_DATABASE_ID
        raise Error.new("transaction_not_found", "找不到指定交易", status: 404)
      end

      entry = Entry.visible.transactions_only.find_by(id: id.to_i)
      return entry if entry

      raise Error.new("transaction_not_found", "找不到指定交易", status: 404)
    end

    def ensure_updatable!(entry)
      return if entry.transfer_id.blank?

      raise Error.new(
        "unsupported_transaction",
        "转账记录不支持通过 Agent API 修改",
        status: 422
      )
    end

    def validated_changes(entry)
      changes = {}

      if @payload.key?("category_id")
        changes[:category_id] = validate_category_id!(@payload["category_id"], entry.entryable.kind)
      end

      if @payload.key?("name")
        invalid!("name", "不能为空") if @payload["name"].nil?
        changes[:name] = validate_name!(@payload["name"])
      end

      notes, provided = validate_notes!
      changes[:notes] = notes if provided

      changes
    end

    def validate_category_id!(value, kind)
      return if value.nil?

      category_id = parse_positive_integer!(value, "category_id")
      category = Category.find_by(id: category_id)
      unless category
        raise Error.new(
          "category_not_found",
          "找不到指定分类",
          status: 422,
          details: [ "category_id: #{category_id}" ]
        )
      end

      if category.category_type != kind.upcase
        invalid!("category_id", "分类类型必须与交易类型一致")
      end
      category.id
    end

    def validate_name!(value)
      invalid!("name", "必须是字符串") unless value.is_a?(String)
      name = value.strip
      invalid!("name", "不能为空") if name.empty?
      invalid!("name", "不能超过 200 个字符") if name.length > 200
      name
    end

    def validate_notes!
      if @payload.key?("note") && @payload.key?("notes")
        invalid!("note", "不能同时提供 note 和 notes")
      end

      key = @payload.key?("notes") ? "notes" : "note"
      return [ nil, false ] unless @payload.key?(key)
      return [ nil, true ] if @payload[key].nil?

      notes = @payload[key]
      invalid!(key, "必须是字符串") unless notes.is_a?(String)
      notes = notes.strip
      invalid!(key, "不能超过 2000 个字符") if notes.length > 2000
      [ notes.presence, true ]
    end

    def snapshot(entry)
      {
        "category_id" => entry.entryable.category_id,
        "name" => entry.name,
        "notes" => entry.notes
      }
    end

    def apply_changes(entry, changes, before)
      result = { changed: false, changed_fields: [] }
      Entry.transaction(requires_new: true) do
        entry.name = changes[:name] if changes.key?(:name)
        entry.notes = changes[:notes] if changes.key?(:notes)
        entry.save!

        if changes.key?(:category_id)
          entry.entryable.update!(category_id: changes[:category_id])
        end

        after = snapshot(entry)
        changed_fields = before.keys.select { |key| before[key] != after[key] }
        next if changed_fields.empty?

        metadata = {
          "before" => before,
          "after" => after,
          "changed_fields" => changed_fields,
          "request_ip" => @request_ip,
          "user_agent" => @user_agent
        }
        AgentApiAuditLog.create!(
          agent_api_token: @token,
          token_name: @token.name,
          action: "update_transaction",
          resource_type: "Entry",
          resource_id: entry.id,
          request_id: @request_id,
          metadata: metadata
        )

        if changed_fields.include?("category_id")
          BudgetItem.refresh_for_category(before["category_id"], bump_cache: false) if before["category_id"]
          BudgetItem.refresh_for_category(after["category_id"], bump_cache: false) if after["category_id"]
        end

        result = { changed: true, changed_fields: changed_fields }
      end
      result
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
