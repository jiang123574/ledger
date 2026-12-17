# Agent API 与 MCP 接入

Agent API 为个人助手提供受控的记账能力：Token 按权限隔离、敏感字段不暴露、写入有审计日志，创建交易支持幂等重试。MCP server 只是该 API 的薄封装，不直接访问数据库。

> 原有的 `/api/v1/external` API 与本文的 `/api/v1/agent` API 独立，认证方式和返回格式不同。

## 1. 初始化

### 1.1 创建数据库表

```bash
bin/rails db:migrate
```

### 1.2 签发 Token

Token 只会在创建时显示一次，请立即保存到密码管理器，不要提交到 git 或放进提示词。

```bash
# 只读 Token
bin/rails 'agent_api:create_token[Claude 查询,read]'

# 可读写的 Token（名称、权限、到期时间）
bin/rails 'agent_api:create_token[Claude 记账,read write,2026-12-31]'

# 授权 read 权限给名为 "Read Only" 的 Token
bin/rails 'agent_api:create_token[Read Only,read]'
```

- 权限仅有 `read` 与 `write`；`write` 不会自动包含 `read`。
- 不填到期时间则永不过期。
- 明文 Token 形如 `lag_...`，数据库只保存用应用 `secret_key_base` 计算的 HMAC-SHA256 摘要；旧版 SHA-256 摘要在下次成功认证时自动升级。更换 `secret_key_base` 会使已签发 Token 失效，需要重新签发。
- 用 `bin/rails agent_api:list` 查看 Token（不会显示明文）。
- 用 `bin/rails 'agent_api:revoke[ID]'` 撤销 Token；撤销与过期立即生效。
- 幂等记录保留 7 天；可定期运行 `bin/rails agent_api:cleanup_idempotency` 清理过期记录。

## 2. HTTP API

Base URL：`/api/v1/agent`。请求头：

```http
Authorization: Bearer lag_你的Token
```

所有响应带 `Cache-Control: no-store`。`GET /context`、`GET /accounts`、`GET /transactions` 需要 `read`；`POST /transactions` 需要 `write`；`PATCH /transactions/:id` 同时需要 `read` 和 `write`。权限不足返回 `403 insufficient_scope`。

### 2.1 获取上下文

`GET /api/v1/agent/context`

返回今天日期、所有可见账户（含余额）和全部分类（含停用分类；用 `active` 判断）。隐藏账户及其交易不会出现在任何 Agent API 结果中。

```json
{
  "success": true,
  "today": "2026-12-17",
  "accounts": [
    {
      "id": 1,
      "name": "现金",
      "type": "CASH",
      "type_label": "现金",
      "currency": "CNY",
      "balance": "1000.00",
      "include_in_total": true
    }
  ],
  "categories": [
    {
      "id": 2,
      "name": "餐饮",
      "type": "EXPENSE",
      "full_name": "日常 > 餐饮",
      "parent_id": 1,
      "active": true
    }
  ]
}
```

### 2.2 账户列表

`GET /api/v1/agent/accounts` → `{ "success": true, "accounts": [...] }`

只返回可见账户，字段与 `/context` 中的账户相同。

### 2.3 查询交易

`GET /api/v1/agent/transactions`

查询参数（全部可选，未知参数返回 422）：

| 参数 | 说明 |
|------|------|
| `account_id` | 可见账户 ID；不存在或隐藏账户返回 404 `account_not_found` |
| `category_id` | 分类 ID；会包含该分类的所有子分类。查询过滤中分类不存在返回 404 `category_not_found` |
| `type` | `income` 或 `expense` |
| `start_date` / `end_date` | `YYYY-MM-DD`，均为闭区间；不能 `start_date > end_date` |
| `q` | 在名称和备注中模糊搜索，最多 100 个字符 |
| `limit` | 每页条数，1–200，默认 50 |
| `offset` | 跳过条数，0–1000000，默认 0 |

结果按日期倒序。转账记录可以读取，`transfer` 为 `true`；写入接口不允许修改转账。
超过数据库整数范围或字段上限的 ID、过滤值返回 `422 invalid_request`；详情和更新路径中超出范围的 ID 按不存在处理，返回 `404 transaction_not_found`。
查询过滤中 `account_id` / `category_id` 不存在返回 404；创建或更新请求体引用不存在的分类返回 `422 category_not_found`。

```json
{
  "success": true,
  "transactions": [
    {
      "id": 10,
      "date": "2026-12-17",
      "name": "午饭拉面",
      "notes": "同事聚餐",
      "amount": "32.50",
      "signed_amount": "-32.50",
      "currency": "CNY",
      "type": "expense",
      "category": { "id": 2, "name": "餐饮", "type": "EXPENSE" },
      "account": { "id": 1, "name": "现金", "type": "CASH", "currency": "CNY" },
      "transfer": false,
      "created_at": "2026-12-17T04:00:00Z",
      "updated_at": "2026-12-17T04:00:00Z"
    }
  ],
  "pagination": { "total": 1, "limit": 50, "offset": 0, "has_more": false }
}
```

- `amount` 始终是正数绝对值（展示用）。
- `signed_amount` 是入账对余额的影响：正常支出为负、正常收入为正；退款单独按符号区分。
- 金额为两位小数字符串，避免浮点误差。

### 2.4 读取单笔交易

`GET /api/v1/agent/transactions/:id` → `{ "success": true, "transaction": { ... } }`

只返回可见账户下的交易；不存在、隐藏账户下或非交易类型均返回 404 `transaction_not_found`。

### 2.5 创建交易

`POST /api/v1/agent/transactions`

请求体必须是 `application/json` 对象，最大 16KB。创建还必须带 `Idempotency-Key` 请求头（1–200 个可见 ASCII 字符，无空格，建议 UUID）。成功返回 `201`，重复提交同一幂等键且请求内容一致时返回相同的状态码与响应体，并带 `Idempotency-Replayed: true`。

```bash
curl -X POST http://127.0.0.1:3000/api/v1/agent/transactions \
  -H "Authorization: Bearer $LEDGER_AGENT_TOKEN" \
  -H "Content-Type: application/json" \
  -H "Idempotency-Key: 550e8400-e29b-41d4-a716-446655440000" \
  -d '{"type":"expense","amount":"32.50","account_id":1,"category_id":2,"date":"2026-12-17","name":"午饭拉面","note":"同事聚餐"}'
```

请求体字段：

| 字段 | 必填 | 说明 |
|------|------|------|
| `type` | 是 | `income` 或 `expense` |
| `amount` | 是 | 正数，最多两位小数，最大 `1000000000000`；支持数字或十进制字符串 |
| `account_id` | 是 | 记账账户 ID（消费时是支付通道/消费账户，收入时是收款账户） |
| `funding_account_id` | 否 | 实际出款账户 ID；仅 `expense` 可用，必须与 `account_id` 不同且币种一致。提供时同一事务内先创建“资金账户 → 记账账户”的转账，再创建实际支出 |
| `date` | 是 | `YYYY-MM-DD` |
| `category_id` | 否 | 分类 ID，且分类类型必须与 `type` 一致；可传 `null` |
| `name` | 否 | 最多 200 字符；为空时回退到备注或默认名称 |
| `note` / `notes` | 否 | 备注别名，最多 2000 字符，不能同时提供 |
| `currency` | 否 | 必须是账户币种；省略时用账户币种 |

行为约束：

- 默认只创建普通收入/支出交易；提供 `funding_account_id` 时为支出自动补记资金来源转账，不支持收入/独立转账、投资、估值、退款关联或删除。
- 幂等键按 Token 隔离，成功记录保留 7 天；过期后同一键可重新使用。同键不同请求内容返回 `409 idempotency_conflict`；同键失败请求不会占用幂等键，修正后可用同一键重试。
- 幂等键覆盖整组操作，包含 `funding_account_id`；重放时不会重复创建转账或支出。
- 全部 Entry、幂等记录与审计日志在同一数据库事务中；任一步失败时整体回滚。
- 带 `funding_account_id` 的响应额外包含 `funding_transfer`：`transfer_id`、`transfer_out_entry_id`（资金账户转出）、`transfer_in_entry_id`（记账账户转入）以及 `from_account` / `to_account` 的 ID、名称和写入后的最新余额。未提供该字段时响应结构不变。
- 审计元数据额外记录 `funding_account_id`、`funding_transfer_id`、`funding_transfer_out_entry_id`、`funding_transfer_in_entry_id`。

### 2.6 修改交易

`PATCH /api/v1/agent/transactions/:id`（`PUT` 也映射到同一动作）

只允许修改 `category_id`、`name`、`note` / `notes`，且至少提供一个字段。`category_id: null` 清除分类，`note: null` 或 `notes: null` 清除备注；`name` 不能为空。
修改接口同时要求 Token 具备 `read` 与 `write` 权限；请求体必须是 `application/json` 对象，最大 16KB。

- 仅支持普通非转账交易；转账返回 `422 unsupported_transaction`。
- 分类必须存在且类型与交易类型一致。
- 值没有实际变化时返回成功，但不写审计。
- 分类变化后在同一事务中刷新变化前后的预算统计；统计刷新失败时，交易、审计和预算变更一起回滚。

```json
{
  "success": true,
  "transaction": { "id": 10, "category": null, "notes": null, "...": "..." }
}
```

## 3. 错误格式

所有错误使用一致结构：

```json
{
  "success": false,
  "error": {
    "code": "invalid_request",
    "message": "请求参数无效",
    "details": ["amount: 必须是正数，最多两位小数"]
  }
}
```

常见状态码与 `code`：

| HTTP | code | 场景 |
|------|------|------|
| 400 | `invalid_json` | 请求体为空、非法 JSON 或顶层不是对象 |
| 401 | `unauthorized` | 缺少、格式错误、无效、已撤销或已过期的 Token |
| 403 | `insufficient_scope` | Token 缺少 `read` 或 `write` |
| 413 | `payload_too_large` | JSON 请求体超过 16KB |
| 404 | `account_not_found` / `category_not_found` / `transaction_not_found` | 路径或查询过滤引用的资源不存在或不可见 |
| 404 | `not_found` | 其他记录未找到 |
| 409 | `idempotency_conflict` / `idempotency_in_progress` | 同键不同内容 / 同键原请求尚未完成 |
| 415 | `unsupported_media_type` | 写请求不是 `application/json` |
| 422 | `invalid_request` | 字段、参数或查询参数不合法 |
| 422 | `category_not_found` | 创建或更新请求体引用了不存在的分类 |
| 422 | `validation_error` | 模型校验失败 |
| 422 | `unsupported_transaction` | 尝试修改转账等不支持的类型 |
| 400 | `missing_idempotency_key` / `invalid_idempotency_key` | 缺少或非法幂等键 |

### 3.1 限流

- 按 Token 限流，与来源 IP 无关：每个 Token 每分钟最多 100 次请求，其中写请求（`POST` / `PATCH` / `PUT` / `DELETE`）每分钟最多 20 次。
- 超过限制返回 `429`，带 `Retry-After` 响应头和 Agent API 错误结构：`{ "success": false, "error": { "code": "rate_limited", "message": "请求过于频繁，请稍后再试" } }`。
- 现有按 IP 的全局 API 限流仍然生效。

## 4. 审计

`agent_api_audit_logs` 记录每次成功的创建（`create_transaction`）和实际产生变化的更新（`update_transaction`），包含 Token、Token 名称快照、资源 ID、请求 ID、请求 IP、User-Agent、变更前后值或创建参数（金额、币种、名称、备注等）。

- 不记录明文 Token 或任何密钥。
- Token 撤销后历史审计仍保留，Token 名称快照不依赖关联记录。
- 失败的鉴权、校验和数据库回滚不会留下成功审计。

## 5. MCP server

### 5.1 远程 HTTP（NAS / Docker Compose）

`docker-compose.yml` 中的 `mcp` 服务使用与 Ledger 相同的镜像，只运行一个轻量、无状态的 Streamable HTTP MCP 进程，通过内网 `http://app:3000` 调用 Agent API，不直接访问数据库。

```bash
# 在 NAS 的 ledger 项目目录中；只改 .env 后重建 mcp 即可
docker compose up -d mcp
curl http://127.0.0.1:4001/health
```

默认宿主端口为 `4001`（容器内 `3001`），MCP 端点为 `http://<NAS-IP>:4001/mcp`。相关 `.env` 配置：

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `LEDGER_MCP_HOST_PORT` | `4001` | NAS 宿主机监听端口 |
| `LEDGER_MCP_ALLOWED_HOSTS` | 空 | 允许的 `Host`，逗号分隔、不带端口；通过 NAS IP / 域名访问时必须填写，如 `192.168.8.117,ledger.lan`，否则 MCP 请求会被 DNS rebinding 防护拒绝 |
| `LEDGER_MCP_ALLOW_WRITE` | `0` | 全局写开关；设为 `1` / `true` / `yes` 后，拥有 `write` 权限的 Token 才会注册写工具 |

`/health` 不需要 Token。`/mcp` 每个请求都要带 `Authorization: Bearer <Agent API Token>`；MCP 进程会向 Agent API 校验 Token，并按 Token 的 `read` / `write` scope 与 `LEDGER_MCP_ALLOW_WRITE` 的交集决定暴露哪些工具。撤销 Token 后，工具调用仍由 Agent API 实时拒绝。服务不记录明文 Token。

Streamable HTTP 客户端配置示例：

```json
{
  "mcpServers": {
    "ledger": {
      "type": "streamable-http",
      "url": "http://192.168.8.117:4001/mcp",
      "headers": {
        "Authorization": "Bearer lag_你的Token"
      }
    }
  }
}
```

客户端字段名因产品而异；Token 请放在客户端的安全凭据配置中，不要提交进仓库。MCP 服务为无状态模式，不启用浏览器 Origin 访问。默认只适合家庭内网直连；如需跨公网使用，应在前方配置 HTTPS 反向代理、访问控制和防火墙，不要把明文 HTTP 端口直接映射到公网。

### 5.2 stdio 启动前提

1. 完成 `bundle install` 与数据库迁移。
2. 启动 Ledger：`bin/rails server -b 127.0.0.1 -p 3000`（远程接入时自行配置 TLS 与网络边界）。
3. 创建 Token，并确保其至少需要 `read`；需要写工具时同时授予 `write`。

`bin/ledger-mcp` 使用 stdio MCP，通过 HTTP 调用 Ledger API。环境变量：

| 变量 | 必填 | 说明 |
|------|------|------|
| `LEDGER_AGENT_TOKEN` | 是 | Agent API Token |
| `LEDGER_BASE_URL` | 否 | 默认 `http://127.0.0.1:3000`；支持 http/https |
| `LEDGER_MCP_ALLOW_WRITE` | 否 | 默认关闭；设为 `1` / `true` / `yes` 才额外注册写工具 |

安全默认：即使 Token 有 `write` 权限，未设置 `LEDGER_MCP_ALLOW_WRITE` 时 MCP 也不会暴露 `create_transaction` 和 `update_transaction`。

### 5.3 stdio 客户端配置示例

```json
{
  "mcpServers": {
    "ledger": {
      "command": "/absolute/path/to/ledger/bin/ledger-mcp",
      "env": {
        "LEDGER_BASE_URL": "http://127.0.0.1:3000",
        "LEDGER_AGENT_TOKEN": "lag_你的Token",
        "LEDGER_MCP_ALLOW_WRITE": "1"
      }
    }
  }
}
```

也可用 `bundle exec ruby bin/ledger-mcp.rb` 启动；直接使用脚本时请填项目的绝对路径，并将 Token 放入客户端的安全环境变量配置，不要硬编码进仓库。启动脚本会优先使用项目约定的 `$HOME/.rbenv/versions/3.3.10/bin/ruby`，避免 MCP 客户端的精简 PATH 选错 Ruby；可用 `LEDGER_RUBY` 覆盖解释器路径。

### 5.4 暴露的工具

| MCP 工具 | 权限 | 对应 API |
|---------|------|----------|
| `get_context` | `read` | `GET /context` |
| `get_accounts` | `read` | `GET /accounts` |
| `list_transactions` | `read` | `GET /transactions` |
| `get_transaction` | `read` | `GET /transactions/:id` |
| `create_transaction` | `write` + 写开关 | `POST /transactions`，`idempotency_key` 作为请求头 |
| `update_transaction` | `read` + `write` + 写开关 | `PATCH /transactions/:id` |

- 工具结果同时返回文本 JSON 和 `structuredContent`；API 错误映射为 MCP `isError: true`，保留 `success: false`、`error.code`、`message`、`details`。
- `create_transaction` 支持可选 `funding_account_id`：当用户说明实际出款账户与记账账户不同时传入，工具描述明确区分 `account_id`（记账/消费账户）与 `funding_account_id`（实际出款账户），并返回新增的两条转账记录与账户最新余额。
- `update_transaction` 支持 `category_id: null` 清除分类，`note: null` 或 `notes: null` 清除备注。
- MCP server 连接不上 API 时返回 `api_unavailable` 和固定排查提示，不回显底层网络错误，也不会假装写入成功。
- 工具描述要求 AI 在任何写入前说明账户、金额、分类和日期并获得用户确认；创建重试必须复用同一个 `idempotency_key`。MCP 协议本身不能代替用户确认，客户端仍应启用写入审批。
- 当前不提供删除、批量修改、独立转账、投资/估值、账户/预算/分类管理工具；仅支出可在 `create_transaction` 中自动补记资金来源转账。

## 6. 手工验证

```bash
# 1. 启动服务后检查上下文
curl -H "Authorization: Bearer $LEDGER_AGENT_TOKEN" \
  http://127.0.0.1:3000/api/v1/agent/context

# 2. 执行写入时务必带 Content-Type 与 Idempotency-Key
# 3. 自动化测试
bundle exec rspec \
  spec/models/agent_api_token_spec.rb \
  spec/models/agent_api_idempotency_key_spec.rb \
  spec/requests/api/v1/agent_spec.rb \
  spec/requests/rack_attack_spec.rb \
  spec/lib/ledger_mcp_server_spec.rb \
  spec/lib/ledger_mcp_http_app_spec.rb
```
