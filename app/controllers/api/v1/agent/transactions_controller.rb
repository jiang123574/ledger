module Api
  module V1
    module Agent
      class TransactionsController < BaseController
        before_action :require_read_scope!, only: %i[index show update]
        before_action :require_write_scope!, only: %i[create update]
        before_action :validate_no_query_params!, only: %i[show create update]

        def index
          validate_query_params!(%w[account_id category_id type start_date end_date q limit offset])

          entries = Entry.visible.transactions_only.with_entryable_transaction
          entries = filter_by_account(entries)
          entries = filter_by_category(entries)
          entries = filter_by_type(entries)
          entries = filter_by_dates(entries)
          entries = filter_by_search(entries)

          total = entries.count
          limit = query_integer("limit", default: 50, min: 1, max: 200)
          offset = query_integer("offset", default: 0, min: 0, max: 1_000_000)
          records = entries.reverse_chronological.limit(limit).offset(offset).to_a

          if records.any?
            ActiveRecord::Associations::Preloader.new(
              records: records,
              associations: [ :account, { entryable: :category } ]
            ).call
          end

          render json: {
            success: true,
            transactions: records.map { |entry| AgentApi::Serializer.transaction(entry) },
            pagination: {
              total: total,
              limit: limit,
              offset: offset,
              has_more: offset + records.size < total
            }
          }
        end

        def show
          render json: {
            success: true,
            transaction: AgentApi::Serializer.transaction(find_transaction!(params[:id]))
          }
        end

        def create
          result = AgentApi::TransactionCreator.new(
            token: current_agent_token,
            payload: json_payload,
            idempotency_key: request.headers["Idempotency-Key"],
            request_id: request.request_id,
            request_ip: request.remote_ip,
            user_agent: request.user_agent
          ).call

          bump_cache
          response.headers["Idempotency-Replayed"] = "true" if result[:replayed]
          render json: result[:body], status: result[:status]
        end

        def update
          payload = json_payload
          result = AgentApi::TransactionUpdater.new(
            token: current_agent_token,
            id: params[:id],
            payload: payload,
            request_id: request.request_id,
            request_ip: request.remote_ip,
            user_agent: request.user_agent
          ).call

          bump_cache if result[:changed]
          render json: {
            success: true,
            transaction: AgentApi::Serializer.transaction(result[:entry])
          }
        end

        private

        def validate_no_query_params!
          validate_query_params!([])
        end

        def filter_by_account(entries)
          account_id = query_value("account_id")
          return entries if account_id.nil?

          account_id = parse_query_integer!(account_id, "account_id", min: 1)
          unless Account.visible.exists?(id: account_id)
            raise AgentApi::Error.new(
              "account_not_found",
              "找不到指定账户",
              status: 404,
              details: [ "account_id: #{account_id}" ]
            )
          end
          entries.where(account_id: account_id)
        end

        def filter_by_category(entries)
          category_id = query_value("category_id")
          return entries if category_id.nil?

          category_id = parse_query_integer!(category_id, "category_id", min: 1)
          unless Category.exists?(id: category_id)
            raise AgentApi::Error.new(
              "category_not_found",
              "找不到指定分类",
              status: 404,
              details: [ "category_id: #{category_id}" ]
            )
          end
          category_ids = [ category_id ] | Category.descendant_ids_for([ category_id ])
          entries.where(entryable_transactions: { category_id: category_ids })
        end

        def filter_by_type(entries)
          type = query_value("type")
          return entries if type.nil?

          unless type.is_a?(String)
            invalid_query!("type", "必须是 income 或 expense")
          end
          kind = type.strip.downcase
          unless %w[income expense].include?(kind)
            invalid_query!("type", "必须是 income 或 expense")
          end
          entries.where(entryable_transactions: { kind: kind })
        end

        def filter_by_dates(entries)
          start_date = parse_query_date!("start_date")
          end_date = parse_query_date!("end_date")
          if start_date && end_date && start_date > end_date
            invalid_query!("start_date", "不能晚于 end_date")
          end

          entries = entries.where(date: start_date..) if start_date
          entries = entries.where(date: ..end_date) if end_date
          entries
        end

        def filter_by_search(entries)
          query = query_value("q")
          return entries if query.nil?
          invalid_query!("q", "必须是字符串") unless query.is_a?(String)

          query = query.strip
          return entries if query.empty?
          invalid_query!("q", "不能超过 100 个字符") if query.length > 100

          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"
          entries.where("entries.name ILIKE :pattern OR entries.notes ILIKE :pattern", pattern: pattern)
        end

        def parse_query_date!(key)
          raw = query_value(key)
          return if raw.nil?

          unless raw.is_a?(String) && raw.match?(/\A\d{4}-\d{2}-\d{2}\z/)
            invalid_query!(key, "必须是 YYYY-MM-DD 格式")
          end
          Date.iso8601(raw)
        rescue Date::Error
          invalid_query!(key, "不是有效日期")
        end

        def query_value(key)
          value = request.query_parameters[key]
          value.present? ? value : nil
        end

        def query_integer(key, default:, min:, max: nil)
          raw = query_value(key)
          return default if raw.nil?

          parse_query_integer!(raw, key, min: min, max: max)
        end

        def parse_query_integer!(value, key, min:, max: nil)
          unless value.is_a?(String) && value.match?(/\A\d+\z/)
            invalid_query!(key, "必须是整数")
          end
          number = value.to_i
          invalid_query!(key, "不能小于 #{min}") if number < min
          max ||= AgentApi::Limits::MAX_DATABASE_ID
          invalid_query!(key, "不能大于 #{max}") if number > max
          number
        end

        def find_transaction!(id)
          id = id.to_s
          unless id.match?(/\A[1-9]\d*\z/)
            raise AgentApi::Error.new("transaction_not_found", "找不到指定交易", status: 404)
          end

          numeric_id = id.to_i
          if numeric_id > AgentApi::Limits::MAX_DATABASE_ID
            raise AgentApi::Error.new("transaction_not_found", "找不到指定交易", status: 404)
          end

          entry = Entry.visible.transactions_only.find_by(id: numeric_id)
          return entry if entry

          raise AgentApi::Error.new("transaction_not_found", "找不到指定交易", status: 404)
        end

        def invalid_query!(field, message)
          raise AgentApi::Error.new(
            "invalid_request",
            "请求参数无效",
            status: 422,
            details: [ "#{field}: #{message}" ]
          )
        end

        def bump_cache
          CacheBuster.bump(:entries)
          CacheBuster.bump(:accounts)
        end
      end
    end
  end
end
