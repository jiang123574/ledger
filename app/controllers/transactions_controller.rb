# frozen_string_literal: true

class TransactionsController < ApplicationController
  include EntryableActions

  # JSON API 请求跳过 CSRF 验证（使用 session auth 保护）
  skip_before_action :verify_authenticity_token, only: [ :create, :update, :destroy ], if: -> { request.format.json? }

  before_action :set_entry, only: [ :edit, :update, :destroy ]
  before_action :load_lookups, only: [ :edit, :create, :update ]

  # GET /transactions — 301 重定向到 accounts
  def index
    redirect_to accounts_path(request.query_parameters), status: :moved_permanently
  end

  def edit
    prepare_funding_group_edit if request.xhr?
    render :edit_modal, layout: false if request.xhr?
  end

  # 一键退款 - 根据原交易创建退款记录
  def refund
    @entry = Entry.find(params[:id])

    # 守卫：只能对普通收支交易退款
    unless @entry.transaction? && @entry.transfer_id.blank?
      return respond_to do |format|
        format.json { render json: { success: false, error: "只能对普通收支交易创建退款" }, status: :unprocessable_entity }
        format.html { redirect_back fallback_location: accounts_path, alert: "只能对普通收支交易创建退款" }
      end
    end

    # 守卫：不能对退款再退款
    if @entry.refund?
      return respond_to do |format|
        format.json { render json: { success: false, error: "不能对退款记录再创建退款" }, status: :unprocessable_entity }
        format.html { redirect_back fallback_location: accounts_path, alert: "不能对退款记录再创建退款" }
      end
    end

    amount = params[:amount]&.to_d || @entry.display_amount

    # 守卫：退款金额必须 > 0
    if amount <= 0
      return respond_to do |format|
        format.json { render json: { success: false, error: "退款金额必须大于 0" }, status: :unprocessable_entity }
        format.html { redirect_back fallback_location: accounts_path, alert: "退款金额必须大于 0" }
      end
    end

    # 守卫：退款金额不能超过原交易金额
    if amount > @entry.display_amount
      return respond_to do |format|
        format.json { render json: { success: false, error: "退款金额不能超过原交易金额" }, status: :unprocessable_entity }
        format.html { redirect_back fallback_location: accounts_path, alert: "退款金额不能超过原交易金额" }
      end
    end

    date = params[:date] || Date.current
    note = params[:note].presence || "退款: #{@entry.name}"
    category_id = @entry.display_category_id
    is_refund = true

    entry = EntryCreationService.create_regular(
      type: @entry.display_entry_type,
      account_id: @entry.account_id,
      amount: amount,
      date: date,
      currency: @entry.currency,
      note: note,
      category_id: category_id,
      is_refund: is_refund,
      refund_of_entry_id: @entry.id
    )

    expire_entries_cache
    respond_to do |format|
      format.json { render json: { success: true, message: "退款已创建", entry: entry.as_json(include: :entryable) } }
      format.html { redirect_to accounts_path(filter_params), notice: "退款已创建" }
    end
  rescue ActiveRecord::RecordInvalid => e
    respond_to do |format|
      format.json { render json: { success: false, error: e.message }, status: :unprocessable_entity }
      format.html { redirect_back fallback_location: accounts_path, alert: "创建退款失败: #{e.message}" }
    end
  end

  # 搜索交易（用于退款关联原交易）
  def search
    query = params[:q].to_s.strip
    account_id = params[:account_id]

    entries = Entry.transactions_only
      .non_transfers
      .with_entryable_transaction
      .includes(:account, entryable: :category)
      .where(entryable_transactions: { is_refund: false })
      .order(date: :desc)
      .limit(20)

    if query.present?
      # 转义 LIKE 通配符 % _ \
      escaped = query.gsub(/[\\%_]/) { |m| "\\#{m}" }
      entries = entries.where("entries.name LIKE ? OR entries.notes LIKE ?", "%#{escaped}%", "%#{escaped}%")
    end

    if account_id.present?
      entries = entries.where(account_id: account_id)
    end

    result = entries.map do |e|
      {
        id: e.id,
        name: e.name,
        amount: e.amount.to_f,
        display_amount: e.display_amount.to_f,
        date: e.date.to_s,
        category_name: e.display_category&.name,
        account_name: e.account_name,
        kind: e.entryable&.kind
      }
    end

    render json: { entries: result }
  end

  def create
    attrs = transaction_params
    type = attrs[:type]
    account_id = attrs[:account_id]
    target_account_id = attrs[:target_account_id]
    amount = attrs[:amount].to_d
    date = attrs[:date]
    currency = attrs[:currency] || "CNY"
    note = attrs[:note]
    category_id = attrs[:category_id]
    is_refund = attrs[:is_refund] == "1" || attrs[:is_refund] == true
    refund_of_entry_id = attrs[:refund_of_entry_id].presence

    # 如果有分类且非转账，从分类推断收支类型（防止前端 type 与分类不匹配）
    if type != "TRANSFER" && category_id.present?
      category = Category.find_by(id: category_id)
      type = category&.category_type || type
    end

    if type == "TRANSFER"
      create_transfer_entry(account_id, target_account_id, amount, date, currency, note)
    elsif create_expense_with_funding_transfer?
      create_with_funding_transfer
    else
      create_regular_entry(type, account_id, amount, date, currency, note, category_id, is_refund, refund_of_entry_id)
    end
  end

  def update
    update_entry
    expire_entries_cache
    message = @transfer_converted ? "已转换为转账记录" : "交易已更新"
    handle_successful_save(message)
  rescue ActiveRecord::RecordInvalid
    handle_save_error(@entry, @entry&.entryable)
  end

  def destroy
    @entry&.destroy
    expire_entries_cache
    respond_to do |format|
      format.html { redirect_to accounts_path(filter_params), notice: "交易已删除" }
      format.json { render json: { success: true, message: "交易已删除" } }
    end
  end

  def bulk_destroy
    ids = params[:ids].presence
    if ids
      count = Entry.where(id: ids).destroy_all.size
      redirect_to accounts_path(filter_params), notice: "已删除 #{count} 笔交易"
    else
      redirect_to accounts_path(filter_params), alert: "请选择要删除的交易"
    end
  end

  private

  def create_regular_entry(type, account_id, amount, date, currency, note, category_id, is_refund = false, refund_of_entry_id = nil)
    entry = EntryCreationService.create_regular(
      type: type, account_id: account_id, amount: amount,
      date: date, currency: currency, note: note, category_id: category_id,
      is_refund: is_refund, refund_of_entry_id: refund_of_entry_id
    )
    expire_entries_cache
    handle_successful_save("交易已创建", entry)
  rescue ActiveRecord::RecordInvalid => e
    handle_save_error(e.record)
  end

  def create_transfer_entry(from_account_id, to_account_id, amount, date, currency, note)
    transfer_id = EntryCreationService.create_transfer(
      from_account_id: from_account_id, to_account_id: to_account_id,
      amount: amount, date: date, currency: currency, note: note
    )
    expire_entries_cache
    entry = Entry.find_by(transfer_id: transfer_id, account_id: from_account_id)
    handle_successful_save("转账已创建", entry)
  rescue ActiveRecord::RecordInvalid => e
    handle_save_error(e.record)
  rescue ActiveRecord::RecordNotFound
    handle_save_error_with_message("账户不存在")
  end

  def create_with_funding_transfer
    attrs = transaction_params

    entries = EntryCreationService.create_with_funding_transfer(
      funding_account_id: params[:funding_account_id],
      destination_account_id: attrs[:account_id],
      amount: attrs[:amount].to_d,
      date: attrs[:date],
      currency: attrs[:currency] || "CNY",
      note: attrs[:note],
      category_id: attrs[:category_id],
      is_refund: attrs[:is_refund] == "1" || attrs[:is_refund] == true,
      refund_of_entry_id: attrs[:refund_of_entry_id].presence
    )

    expire_entries_cache
    # 带资金来源转账返回 [转入entry, 支出entry] 两条记录
    handle_successful_save_with_entries("交易已创建（已自动补记资金来源转账）", entries)
  rescue ActiveRecord::RecordInvalid => e
    handle_save_error(e.record)
  rescue ActiveRecord::RecordNotFound
    handle_save_error_with_message("资金来源账户不存在")
  end

  def set_entry
    @entry = Entry.includes(:entryable, :account, entryable: { category: :parent }).find_by(id: params[:id])
    raise ActiveRecord::RecordNotFound unless @entry
    # 预加载转账配对账户信息
    Entry.preload_transfer_accounts([ @entry ]) if @entry.transfer_id.present?
  end

  def set_new_transaction
    @entries = Entry.transactions_only.non_transfers.reverse_chronological.includes(:account, :entryable).limit(50)
    @accounts = Account.visible.order(:name)
    @categories = Category.active.by_sort_order.includes(:parent)
    @new_transaction = OpenStruct.new(
      type: "EXPENSE", persisted?: false,
      model_name: ActiveModel::Name.new(Entry, nil, "transaction")
    )
  end

  # 资金来源组（转出+转入+支出）中的任意一条，编辑时统一呈现「支出表单」：
  # 把 @entry 指向支出记录（表单也提交到它），并带出来源账户供修改。
  # 这样用户在账户/全局视图点任意一条，看到的都是「支出类别 + 支出账户 + 实际资金来源」。
  def prepare_funding_group_edit
    return if @entry.parent_entry_id.blank? && @entry.transfer_id.blank?

    group = funding_group_entries(@entry)
    return if group.empty?

    expense = group.find { |e| e.parent_entry_id.present? }
    out = group.find { |e| e.transfer_id.present? && e.amount.negative? }
    return unless expense && out

    @entry = expense
    @funding_source_account = out.account
    @funding_group_edit = true
  end

  # 找出「实际资金来源」自动生成的三条记录：转出、转入、支出。
  # 普通转账只有一对（transfer_id 相同），没有 parent_entry_id 关联，因此返回空数组。
  def funding_group_entries(entry)
    if entry.parent_entry_id.present?
      # 编辑的是支出记录：parent 就是资金来源的转出
      out = Entry.find_by(id: entry.parent_entry_id)
      return [] unless out&.transfer_id.present?

      paired = Entry.where(transfer_id: out.transfer_id).where.not(id: out.id).first
      [ out, paired, entry ].compact
    elsif entry.transfer_id.present?
      # 编辑的是转账记录：只有当存在挂在转出上的支出时，才算资金来源组
      paired = Entry.where(transfer_id: entry.transfer_id).where.not(id: entry.id).first
      return [] unless paired

      out = [ entry, paired ].min_by(&:amount)
      expenses = Entry.where(parent_entry_id: out.id).to_a
      return [] if expenses.empty?

      # 注意：out 是 paired（当编辑转入时）或 entry 本身，组里必须保留「被编辑的那条 + 配对 + 支出」
      [ entry, paired, *expenses ].uniq
    else
      []
    end
  end

  # 把编辑内容同步到资金来源组的所有记录
  def update_funding_group(group, attrs)
    amount = attrs[:amount].to_d
    return if amount.zero?

    date = attrs[:date].presence || @entry.date
    note = attrs[:note]
    category_id = attrs[:category_id]
    is_refund = attrs[:is_refund] == "1" || attrs[:is_refund] == true
    abs_amount = amount.abs

    # 改了「实际资金来源」时，把转出那条改挂到新账户；改了支出账户时，
    # 支出和转入那条一起改挂到新账户。最后同步两条转账的描述。
    new_funding = params[:funding_account_id].presence && Account.find_by(id: params[:funding_account_id])
    new_destination = attrs[:type].to_s.upcase != "TRANSFER" && attrs[:account_id].presence && Account.find_by(id: attrs[:account_id])
    out = group.find { |e| e.transfer_id.present? && e.amount.negative? }
    income = group.find { |e| e.transfer_id.present? && e.amount.positive? }

    if new_funding && out
      out.account_id = new_funding.id
    end
    if new_destination
      group.each do |entry|
        entry.account_id = new_destination.id if entry.transfer_id.blank?
      end
      income.account_id = new_destination.id if income
    end
    if out && income && (new_funding || new_destination)
      effective_note = note.presence || @entry.notes
      from_name = new_funding ? new_funding.name : out.account.name
      to_name = new_destination ? new_destination.name : income.account.name
      desc = "自动补记资金来源 #{from_name} -> #{to_name}"
      desc = "#{desc}（#{effective_note}）" if effective_note.present?
      out.name = desc
      income.name = desc
    end

    Entry.transaction do
      group.each do |entry|
        entry.date = date
        if note.present?
          entry.notes = note
          # 转账记录的 name 是「自动补记资金来源 A -> B」描述，保持不变
          entry.name = note if entry.transfer_id.blank?
        end

        if entry.transfer_id.present?
          # 转出/转入：保持正负方向，只同步绝对值
          entry.amount = entry.amount.negative? ? -abs_amount : abs_amount
        else
          # 支出记录：按是否退款决定符号
          entry.amount = is_refund ? abs_amount : -abs_amount
          if entry.entryable.is_a?(Entryable::Transaction)
            entry.entryable.category_id = category_id if category_id.present?
            entry.entryable.is_refund = is_refund if attrs.key?(:is_refund)
            entry.entryable.save!
          end
        end

        entry.save!
      end
    end
  end

  def update_entry
    attrs = transaction_params

    # 将普通收支记录转换为转账：删除旧记录 + 创建新的转账对
    if attrs[:type]&.upcase == "TRANSFER" && @entry.transfer_id.nil?
      convert_to_transfer_entry(attrs)
      return
    end

    # 实际资金来源会生成「转出 + 转入 + 支出」三条互相关联的记录，
    # 它们代表同一笔钱，改任意一条都必须同步另外两条，否则金额/日期会互相矛盾。
    if (group = funding_group_entries(@entry)).any?
      update_funding_group(group, attrs)
      return
    end

    old_category_id = nil
    if @entry.entryable.is_a?(Entryable::Transaction) && attrs[:category_id].present?
      old_category_id = @entry.entryable.category_id
    end

    @entry.date = attrs[:date] if attrs[:date].present?
    # 用 note 更新 name；若 note 为空则保留原 name（兜底：确保 name 不被清空）
    new_name = attrs[:note].presence
    @entry.name = new_name if new_name.present?
    @entry.notes = attrs[:note] if attrs[:note].present?

    if attrs[:type].present?
      kind = attrs[:type].downcase
      amount = attrs[:amount].to_d
      is_refund = attrs[:is_refund] == "1" || attrs[:is_refund] == true

      if kind == "transfer"
        @entry.amount = @entry.amount < 0 ? -amount.abs : amount.abs
      elsif kind == "income"
        @entry.amount = is_refund ? -amount : amount
      else
        @entry.amount = is_refund ? amount : -amount
      end
    end

    if @entry.entryable.is_a?(Entryable::Transaction)
      @entry.entryable.kind = attrs[:type].downcase if attrs[:type].present?
      @entry.entryable.category_id = attrs[:category_id] if attrs[:category_id].present?
      if attrs.key?(:is_refund)
        is_refund = attrs[:is_refund] == "1" || attrs[:is_refund] == true
        @entry.entryable.is_refund = is_refund
      end
      @entry.entryable.refund_of_entry_id = attrs[:refund_of_entry_id] if attrs.key?(:refund_of_entry_id)
      @entry.entryable.save!
    end

    Entry.transaction do
      if @entry.transfer_id.present?
        paired_entry = Entry.where(transfer_id: @entry.transfer_id).where.not(id: @entry.id).first
        if paired_entry
          transfer_amount = attrs[:amount].to_d.abs
          source_account_id = attrs[:account_id]
          target_account_id = attrs[:target_account_id]

          if source_account_id.present? && target_account_id.present?
            if @entry.amount < 0
              @entry.account_id = source_account_id
              paired_entry.account_id = target_account_id
              paired_entry.amount = transfer_amount
            else
              @entry.account_id = target_account_id
              paired_entry.account_id = source_account_id
              paired_entry.amount = -transfer_amount
            end
            paired_entry.date = @entry.date
            paired_entry.notes = @entry.notes
            if paired_entry.entryable.is_a?(Entryable::Transaction)
              paired_entry.entryable.update!(kind: paired_entry.amount > 0 ? "income" : "expense")
            end
            paired_entry.save!
          elsif source_account_id.present?
            if @entry.amount < 0
              @entry.account_id = source_account_id
            else
              paired_entry.account_id = source_account_id
              paired_entry.save!
            end
          elsif target_account_id.present?
            if @entry.amount < 0
              paired_entry.account_id = target_account_id
              paired_entry.save!
            else
              @entry.account_id = target_account_id
            end
          end
        else
          Rails.logger.warn "Orphan transfer: entry #{@entry.id} has transfer_id #{@entry.transfer_id} but no paired entry found"
        end
      else
        @entry.account_id = attrs[:account_id] if attrs[:account_id].present?
      end

      @entry.save!
    end

    if old_category_id.present? && old_category_id.to_i != attrs[:category_id].to_i
      BudgetItem.refresh_for_category(old_category_id)
      BudgetItem.refresh_for_category(attrs[:category_id])
    end
  end

  # 将普通收支记录转换为转账：删除旧记录，创建新的转账配对
  def convert_to_transfer_entry(attrs)
    from_account_id = attrs[:account_id]
    to_account_id = attrs[:target_account_id]
    amount = attrs[:amount].to_d
    date = attrs[:date].presence || @entry.date
    note = attrs[:note].presence || @entry.notes

    if from_account_id.blank? || to_account_id.blank?
      raise ActiveRecord::RecordInvalid.new(@entry).tap {
        @entry.errors.add(:base, "请选择转出账户和转入账户")
      }
    end

    Entry.transaction do
      @entry.destroy!  # 同时通过 dependent: :destroy 清理 entryable 和 attachments
      EntryCreationService.create_transfer(
        from_account_id: from_account_id,
        to_account_id: to_account_id,
        amount: amount,
        date: date,
        currency: "CNY",
        note: note
      )
    end

    @transfer_converted = true
  end

  def load_lookups
    @accounts = Account.visible.order(:name)
    @categories = Category.active.by_sort_order.includes(:parent)
    @tags = Tag.alphabetically
    @transaction_types = TransactionTypeDisplay::TYPE_LABELS.map { |t, label| [ label, t ] }
  end

  def t_display(type)
    TransactionTypeDisplay.label(type)
  end

  def create_expense_with_funding_transfer?
    params.dig(:transaction, :type) == "EXPENSE" &&
      params[:funding_account_id].present? &&
      params.dig(:transaction, :account_id).present? &&
      params[:funding_account_id].to_s != params.dig(:transaction, :account_id).to_s
  end

  def transaction_params
    params.require(:transaction).permit(
      :date, :type, :amount, :currency, :original_amount,
      :category_id, :account_id, :target_account_id,
      :note, :link_id, :is_refund, :refund_of_entry_id,
      tag_ids: [],
      files: []
    )
  end

  def filter_params
    params.permit(
      :account_id, :search, :type, :kind, :period_type, :period_value,
      :show_hidden, :view_mode, :page, :per_page,
      category_ids: []
    )
  end

  # 覆盖 concern 中的 continue_entry_redirect_url，使用 transactions 专有参数名
  def continue_entry_redirect_url
    super(continue_param: "open_new_transaction")
  end
end
