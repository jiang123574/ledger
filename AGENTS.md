# AGENTS Configuration

## Ruby Environment

This project uses Ruby 3.3.10 via rbenv (see `.ruby-version`; Homebrew's `ruby@3.3` has moved to 3.3.12 and is no longer compatible with the vendored bundle).

### Ruby Path
```
$HOME/.rbenv/versions/3.3.10/bin/ruby
```

### Bundle Path
```
$HOME/.rbenv/versions/3.3.10/bin/bundle
```

### Rails Path
```
$HOME/.rbenv/versions/3.3.10/bin/rails
```

## Development Setup

To run Rails commands with the correct Ruby version:

```bash
# Run migrations
$HOME/.rbenv/versions/3.3.10/bin/rails db:migrate

# Run Rails runner
$HOME/.rbenv/versions/3.3.10/bin/rails runner "Account.bulk_update_cache"

# Start Rails server
$HOME/.rbenv/versions/3.3.10/bin/rails server
```

Or add to your shell PATH:

```bash
export PATH="$HOME/.rbenv/versions/3.3.10/bin:$PATH"
```

## Project-specific Commands

### Database Migrations
After creating new migrations, run:
```bash
$HOME/.rbenv/versions/3.3.10/bin/rails db:migrate
```

### Update Account Cache
To update counter cache for all accounts:
```bash
$HOME/.rbenv/versions/3.3.10/bin/rails runner "Account.bulk_update_cache"
```

### Testing
```bash
$HOME/.rbenv/versions/3.3.10/bin/bundle exec rspec
```

### Linting
```bash
$HOME/.rbenv/versions/3.3.10/bin/bundle exec rubocop
```

### Start Rails Server
Rails 服务需绑定 `0.0.0.0` 以允许局域网设备（手机、Android）访问：
```bash
$HOME/.rbenv/versions/3.3.10/bin/rails server -b 0.0.0.0 -p 3000
```

### 一键重启开发服务器
后台启动/重启 Rails server，自动杀掉旧进程：
```bash
bin/dev-server          # 默认端口 3000
bin/dev-server 3001     # 指定端口
bin/dev-server stop     # 仅停止
```

## JavaScript 规范

### 变量声明
- 使用 `const` 或 `let`，禁止使用 `var`（已完成 PR #78 统一）
- `const`：不会被重新赋值的变量
- `let`：循环中或需要重新赋值的变量

### Inline Script 与 Turbo 兼容
Turbo 页面替换会重新执行 inline `<script>` 标签，导致顶层 `const`/`let` 重复声明报错。
解决方案：用 IIFE 包裹整个 script 块，通过作用域隔离避免冲突：
```erb
<script>
(function() {
  const myVar = 'value';
  function myFunc() { /* ... */ }

  // inline handler 需要的函数暴露到 window
  window.myFunc = myFunc;
})();
</script>
```
`<script type="module">` 天然有独立作用域，无需 IIFE。

## UI Components

### Pinyin Selector Component

带拼音筛选功能的选择器组件，支持中文和拼音首字母搜索。

**使用场景**：
- 账户选择
- 分类选择
- 任何需要拼音搜索的下拉选择

**详细文档**：参见 `docs/PINYIN_SELECTOR_GUIDE.md`

**快速参考**：
```erb
<!-- 1. 数据源 script 标签 -->
<script id="my-selector-data" type="application/json">
  <%= raw @items.map { |i| { id: i.id, name: i.name, pinyin: PinYin.abbr(i.name).downcase } }.to_json %>
</script>

<!-- 2. HTML 结构 -->
<input type="text" id="my-search" class="... cursor-pointer" placeholder="选择项目" autocomplete="off" readonly>
<input type="hidden" name="item[id]" id="my-id">
<div id="my-dropdown" class="hidden absolute z-50 ...">
  <input type="text" id="my-filter" placeholder="筛选...">
  <div id="my-options"></div>
</div>

<!-- 3. JavaScript 初始化 -->
<script type="module">
import { initSelectorWithData } from 'selectors';
initSelectorWithData({
  searchInputId: 'my-search',
  dropdownId: 'my-dropdown',
  filterInputId: 'my-filter',
  optionsId: 'my-options',
  hiddenInputId: 'my-id',
  dataSource: JSON.parse(document.getElementById('my-selector-data').textContent),
  noMatchText: '无匹配项'
});
</script>
```


## 设计 Token 规范（单一数据源）

> 参考 we-promise/sure 的 token 工作流，按 ledger 现状改写。sure 为 AGPLv3、ledger 为 MIT：只借鉴规范，不复制其源码。

**当前真源**：`app/assets/stylesheets/tailwind.css` 的 `@theme` 块（`--color-*` / `--radius-*` / `--shadow-*` / `--animate-*`）。

- 颜色、圆角、阴影、间距一律用语义 token（`bg-surface`、`text-primary`、`border-border`）。禁止在视图和组件里写 raw palette 类（`bg-gray-50`、`text-red-600`）或 hex 字面量（`style="color:#ec2222"`）。
- 新增颜色必须成对定义亮/暗：在 `@theme` 加 `--color-xxx`，并在同文件 `.dark, [data-theme="dark"]` 覆盖块加对应值。只加亮色会导致暗色模式失效。
- 伪元素变体（`placeholder:text-*`、`backdrop:bg-*`）的暗色必须走 CSS 变量（`var(--color-*)`）；嵌套 `@custom-variant` 覆盖不到伪元素。
- Tailwind v4 的 `/N` alpha 修饰只对 `@theme` 声明的颜色生效，对自定义 utility（如 `bg-income-soft`）无效且会被静默丢弃。半透明用 `opacity-N` 组合：`text-inverse opacity-70`，不要写 `text-inverse/70`。
- `tailwind.css` 存在 `@theme` 与 `:root` 两处重复定义颜色的历史遗留。不要新增第三处；新 token 只改 `@theme` + 暗色覆盖块，存量在改动到时顺手收敛。
- 存量代码中的 raw palette 类属历史遗留，不单独开大重构 PR；新增代码必须遵守以上规范。

**目标态（改造方向，非当前实现）**：

- token 抽到单一 JSON 源文件（W3C DTCG 格式：`$value` / `$type` / `$description` / `$extensions`），由脚本生成 CSS token 段；生成物标注"禁止手改"，源文件与生成物同 commit。
- 根 `$version` 遵循 semver：删/改名/改类型/去掉暗色变体 = major；新增 token = minor；纯数值微调 = patch。
- 实施前先合并 `:root` 的重复定义，否则生成器会与之冲突。

## 设计系统（DS）使用纪律

- **先复用再新建**：写 alert / badge / button / card / dialog / disclosure / empty state / input / menu / select / tabs / toggle / tooltip / icon 等形状前，先查 `app/components/ds/`（当前 21 个组件），有就绝不手写。
- **同形状不写第二遍**：一个 diff 里同一种手写形状出现两次且无现成组件，先提出抽象新组件，再写第二份。
- **图标统一走 `DS::IconComponent`**：禁止在视图里直接调用 `lucide_icon` 或内联裸 SVG；裸 SVG 只允许出现在 DS 组件内部。
- **用 scale token**：能用 `--radius-*`、`--shadow-*`、`text-sm`、`p-4` 就不写 `rounded-[7px]`、`shadow-[0_2px_...]` 等任意值。
- **表格**：当前无 `DS::Table`；优先复用 `CardComponent` / `TransactionRowComponent`。若引入，列声明一次、`numeric: true` 右对齐等宽数字、长表 `sticky_header: true`。
- **表单动作**：单一提交用 `f.submit`；取消 + 主操作用 `DS::Button` 并排（取消 `variant: :secondary`，主操作 `type: :submit`），层级靠 variant 表达而非宽度。
- **不擅自加全局样式**：未经明确要求，不往 `tailwind.css` / `application.css` 追加样式；先用现有 utility 或 DS 组件解决。
- **Reviewer 按严重程度分级**：
  - 阻断（close / rewrite）：未复用 DS、重复手搓同一形状。
  - 请求修改（request changes）：硬编码颜色/hex、绕过图标组件、破坏 scale token、缺暗色变体。
  - 建议（nit）：可合并的重复类名、书写顺序。

Behavioral guidelines to reduce common LLM coding mistakes. Merge with project-specific instructions as needed.

**Tradeoff:** These guidelines bias toward caution over speed. For trivial tasks, use judgment.

## 1. Think Before Coding

**Don't assume. Don't hide confusion. Surface tradeoffs.**

Before implementing:
- State your assumptions explicitly. If uncertain, ask.
- If multiple interpretations exist, present them - don't pick silently.
- If a simpler approach exists, say so. Push back when warranted.
- If something is unclear, stop. Name what's confusing. Ask.

## 2. Simplicity First

**Minimum code that solves the problem. Nothing speculative.**

- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If you write 200 lines and it could be 50, rewrite it.

Ask yourself: "Would a senior engineer say this is overcomplicated?" If yes, simplify.

## 3. Surgical Changes

**Touch only what you must. Clean up only your own mess.**

When editing existing code:
- Don't "improve" adjacent code, comments, or formatting.
- Don't refactor things that aren't broken.
- Match existing style, even if you'd do it differently.
- If you notice unrelated dead code, mention it - don't delete it.

When your changes create orphans:
- Remove imports/variables/functions that YOUR changes made unused.
- Don't remove pre-existing dead code unless asked.

The test: Every changed line should trace directly to the user's request.

## 4. Goal-Driven Execution

**Define success criteria. Loop until verified.**

Transform tasks into verifiable goals:
- "Add validation" → "Write tests for invalid inputs, then make them pass"
- "Fix the bug" → "Write a test that reproduces it, then make it pass"
- "Refactor X" → "Ensure tests pass before and after"

For multi-step tasks, state a brief plan:
```
1. [Step] → verify: [check]
2. [Step] → verify: [check]
3. [Step] → verify: [check]
```

Strong success criteria let you loop independently. Weak criteria ("make it work") require constant clarification.

### Review findings: test first

每个 review finding 的修复都遵循「先失败测试，后修复」：

1. 把 finding 转成一个会失败的测试（复现问题）。
2. 确认测试确实失败（红）。
3. 写代码让测试通过（绿）。
4. 修复与该 finding 对应的测试一起提交，PR 描述中点明是先由 review 发现的。

这样每个修复都可追溯到失败测试，避免回归，与原子化 PR 流程契合。严重程度分级见「设计系统（DS）使用纪律」一节。

---

**These guidelines are working if:** fewer unnecessary changes in diffs, fewer rewrites due to overcomplication, and clarifying questions come before implementation rather than after mistakes.