namespace :agent_api do
  desc "创建 Agent API Token：bin/rails 'agent_api:create_token[名称,read write,可选到期时间]'"
  task :create_token, [ :name, :scopes, :expires_at ] => :environment do |_task, args|
    name = args[:name].to_s.strip
    abort "用法: bin/rails 'agent_api:create_token[名称,read write,可选到期时间]'" if name.blank?

    scopes = args[:scopes].presence || "read"
    expires_at = nil
    if args[:expires_at].present?
      expires_at = Time.zone.parse(args[:expires_at])
      abort "无法解析到期时间: #{args[:expires_at]}" if expires_at.nil?
    end

    token, raw_token = AgentApiToken.issue!(name: name, scopes: scopes.split(/[,\s]+/), expires_at: expires_at)

    puts "已创建 Agent API Token ##{token.id} #{token.name}"
    puts "权限: #{token.scopes.join(', ')}"
    puts "到期: #{token.expires_at ? token.expires_at.iso8601 : '永不过期'}"
    puts "Token（仅显示一次，请立即保存）:"
    puts raw_token
  end

  desc "列出 Agent API Token"
  task list: :environment do
    AgentApiToken.order(:id).each do |token|
      status = if token.revoked_at
        "已撤销 #{token.revoked_at.iso8601}"
      elsif token.expires_at && !token.expires_at.future?
        "已过期 #{token.expires_at.iso8601}"
      else
        "有效"
      end
      puts "##{token.id} #{token.name} | 权限: #{token.scopes.join(',')} | #{status} | 最近使用: #{token.last_used_at&.iso8601 || '从未'}"
    end
  end

  desc "撤销 Agent API Token：bin/rails 'agent_api:revoke[ID]'"
  task :revoke, [ :id ] => :environment do |_task, args|
    token = AgentApiToken.find_by(id: args[:id].to_s.strip)
    abort "找不到 Token ##{args[:id]}" unless token

    token.revoke!
    puts "已撤销 Agent API Token ##{token.id} #{token.name}"
  end

  desc "清理已过期的 Agent API 幂等记录：bin/rails agent_api:cleanup_idempotency"
  task cleanup_idempotency: :environment do
    puts "已清理 #{AgentApiIdempotencyKey.cleanup!} 条过期幂等记录"
  end
end
