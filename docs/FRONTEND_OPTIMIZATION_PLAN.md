# Ledger 前端优化计划（P0–P3）

> 目标：以 we-promise/sure（AGPLv3，Rails + Hotwire + ViewComponent + Tailwind 4）为参考，按 ledger 现状改写后落地，提升前端体验与工程纪律。
> 许可边界：只借鉴规范与思路，不复制其源码。
> 制定日期：2026-12-01

## 背景与依据

- 本地客户端方案已搁置：项目已有 PWA 与 ADR-003 Turbo Native Android，客户端层的主要收益已覆盖。当前优先级是前端体验优化。
- 本计划每一项的「现状」均基于仓库代码核对，不照搬 sure 的结论。与上一轮口头结论的差异已在文中标注。
- 每项都拆成可独立 squash-merge 的原子 PR，遵循 feature branch → PR → CI/review → squash-merge 流程。

## 总览

| 优先级 | 项目 | 目标 | 工作量 | 状态 |
|---|---|---|---|---|
| P0-1 | DS 使用纪律写入 AGENTS.md | 团队与 AI 共享同一套 DS/token 约束 | S | ✅ 已完成（PR #414） |
| P0-2 | 设计 token 单一数据源 | 设计值唯一真源，暗色一致性可保证 | L | 🟡 文档已写，工程待做 |
| P1-1 | Turbo morph 状态恢复 | morph 后展开态/输入值/计算结果不丢 | M | ⬜ 未开始 |
| P1-2 | 浮层监听按需启停 | 消除账户页 scroll listener 堆积 | S | 🟡 部分已有，待审计补齐 |
| P1-3 | 状态优先放 URL | 筛选/排序状态可刷新、可分享 | M | 🟡 多数已有，待补齐 |
| P2-1 | 金额输入字段细节 | 记账主路径输入体验与正确性 | L | ⬜ 未开始（服务端格式化已有） |
| P2-2 | 列表与键盘导航 | 交易/账户列表可用键盘高效操作 | M | ⬜ 未开始 |
| P3-1 | Review 测试文化 | 每个 review finding 先有失败测试 | S | ⬜ 未开始 |

依赖顺序：P0-2 是后续样式类改造的地基，应优先完成；P1 三项互相独立，可与 P0-2 并行；P2-2 依赖 P0-2（DS::Table 需先确定 token 命名）；P3 随时可做。

---

## P0 — 工程纪律与 Token 基础

### P0-1 DS 使用纪律写入 AGENTS.md ✅

- **产出**：`AGENTS.md` 新增「设计 Token 规范」「设计系统（DS）使用纪律」两节。
- **状态**：PR #414 已 squash-merge 到 main（`ed049fa`）。

### P0-2 设计 token 单一数据源

**现状**：token 真源是 `app/assets/stylesheets/tailwind.css` 的 `@theme` 块，但同文件 `:root` 里又重复定义了大部分 `--color-*`（亮色）与暗色覆盖块，属于历史遗留的双份定义。没有 DTCG 源文件，也没有生成脚本。`package.json` 只有 vitest 脚本，无 `tokens:build`。

**目标**：单一 JSON 真源 → 生成脚本 → CSS，消除双份定义，暗色通过变量覆盖以支持伪元素变体。

拆成 4 个原子 PR：

#### P0-2a 合并 `@theme` 与 `:root` 的重复定义（前置清理）
- 删除 `:root` 中与 `@theme` 重复的 `--color-*` 定义，保留 `@theme` 为真源；核对亮度值不一致的项（如 `--color-income` 两处取值不同）。
- 暗色覆盖块统一到 `.dark, [data-theme="dark"]`。
- 验收：视觉零回归（亮/暗各截关键页面对比）；`tailwind.css` 中每个 token 只定义一次。
- 风险：动态颜色 `--color-income` 依赖运行时 `style="--color-income: ..."` 注入，清理时不能破坏该回退链。

#### P0-2b 引入 DTCG token 源文件与生成脚本
- 新建 `design/tokens/ledger.tokens.json`（W3C DTCG：`$value` / `$type` / `$description` / `$extensions`），迁移 `@theme` 中的 color / radius / shadow / font / animate。
- 新建 `bin/tokens.mjs`，输出 `app/assets/stylesheets/tailwind/_generated.css`；`package.json` 增加 `npm run tokens:build`。
- 根 `$version` 遵循 semver：删/改名/改类型/去暗色变体 = major，新增 = minor，纯数值微调 = patch。
- 验收：删掉手写的 `@theme` token 段，`_generated.css` 生成内容与原视觉一致；重复运行脚本结果幂等。

#### P0-2c DS 组件收敛到语义 token
- 逐个核对 `app/components/ds/` 的 21 个组件，把 raw palette 类（如 `bg-gray-50`、`text-red-600`）替换为语义 token。
- 验收：组件内无 hex 字面量与 raw palette 类；视觉零回归。

#### P0-2d 暗色 utility 变量化
- 暗色值通过 `$extensions.ledger.dark` 声明，生成到 `--utility-*` 变量并在 dark 块覆盖，使 `placeholder:text-*`、`backdrop:bg-*` 等伪元素变体也能拿到暗色值。
- 验收：伪元素在暗色下取到正确值；`/N` alpha 修饰陷阱在文档中已有规范，此处做一次实际核对。

---

## P1 — 性能与状态正确性

### P1-1 Turbo morph 状态恢复

**现状**：仓库中**没有** morph 相关处理代码。ADR-003 处理的是 IIFE 包裹 inline script 与 `turbo:load` 后的事件重绑定（`reinitializePageScripts`），针对的是 Turbo 页面替换，不是 morph。sure 的做法是 morph 后重新应用 calculator 展开态、placeholder 与结果。

**要做的**：
- 新增 `turbo:morph-element` 监听，在 morph 后恢复 Stimulus 控制器状态（展开态、输入值、计算结果、placeholder）。
- 覆盖有状态且会被 morph 影响的控制器（先审计 57 个控制器，列出需要恢复的）。
- 验收：morph 前后关键交互状态一致，无重复事件绑定。

### P1-2 浮层监听按需启停

**现状（与上轮结论不同）**：`menu_controller.js` 与 `tooltip_controller.js` **已经实现**按需启停——各自有 `startAutoUpdate` / `stopAutoUpdate`，`disconnect()` 中清理，`autoUpdate` 只在打开时启动。`filter_popover_controller.js` 未使用 Floating UI。所以这不是从零新增，而是**审计与补齐**。

**要做的**：
- 审计所有浮层类控制器，确认没有常驻的 `autoUpdate` / scroll listener。
- 用 `getEventListeners(window).scroll.length` 在账户页实测（sure 的 `/accounts` 从 179 降到 1），记录 ledger 基线并确认无堆积。
- 补齐遗漏的浮层控制器。
- 验收：账户页 scroll listener 数量处于个位数且切换浮层后不增长。

### P1-3 状态优先放 URL

**现状（与上轮结论不同）**：至少 12 个控制器已使用 `URLSearchParams` / `history.replaceState`（account_page、account_sort、bill_statement、calendar_heatmap、category_detail、category_filter、entry_list、report_tabs、stats_loader、transaction_modal、view_mode、year_nav）。这也是**补齐**而非新增。

**要做的**：
- 审计筛选/排序状态仍存在内存或 localStorage 的页面，按 URL query params → localStorage → 数据库 的顺序逐级升级。
- 统一 query param 命名与序列化方式（避免各控制器各写一套）。
- 验收：筛选/排序状态刷新后保留、复制 URL 可还原视图。

---

## P2 — 交互细节

### P2-1 金额输入字段细节

**现状**：服务端格式化 helper 已有（`format_currency`、`format_currency_with_sign`、`format_balance`），符合「服务端格式化金额日期」的原则。但**没有**专门的 money 输入控制器，视图里也未发现 `inputmode` 等移动端优化。sure 的 `money_field_controller.js` 细节包括表达式计算、按书写精度四舍五入（不用 `toFixed`）、预留空位防布局跳动、`inert`、44px 触控、偏好存 localStorage 带内存 fallback。

**要做的**（按收益排序，可分多个 PR）：
1. 输入精度：按书写精度四舍五入，避免 `toFixed` 的浮点误差。
2. 移动端：`inputmode="decimal"`、44px 触控目标、防 iOS 自动缩放。
3. 布局：预留空位，输入时数字宽度变化不导致跳动。
4. 表达式计算（如 `1+2*3`）：收益高但复杂度也高，建议单独 PR，先做前三项。
5. 无障碍：`inert` 状态与偏好持久化（localStorage 带内存 fallback）。

- 验收：精度正确的单元测试；移动端实机输入体验；无布局跳动。
- 注意：sure 为 AGPLv3，只借鉴行为，控制器代码需自行实现。

### P2-2 列表与键盘导航

**现状**：没有 `DS::Table` 组件（表格手写），没有 hotkey 控制器，没有 `list_keyboard_navigation` 控制器。

**要做的**：
- 引入 `DS::Table`：列声明一次，`numeric: true` 右对齐等宽数字，`sticky_header`，`inset` 用于卡片内表格。依赖 P0-2 的 token 命名确定。
- 新增 `hotkey` 控制器（全局快捷键，如 `n` 新建、`/` 聚焦搜索）。
- 新增 `list_keyboard_navigation` 控制器（方向键上下移动、Enter 打开）。
- 复用已有的 `list_filter_controller.js`、`category_filter_controller.js`。
- 验收：键盘可完成搜索、筛选、打开记录全流程；数字列对齐。

---

## P3 — 工程文化

### P3-1 Review 测试文化

**现状**：AGENTS.md 已有「Goal-Driven Execution」（定义成功标准、验证后再算完成），但尚无「review finding 先加失败测试」的明确规则。

**要做的**：
- 把「每个 review finding 先加一个会失败的测试，再写修复」写入 `AGENTS.md` 的 review 纪律，与已有的严重程度分级（P0-1 中已写入）衔接。
- 与原子化 PR 流程结合：PR 描述中列出 finding 对应的测试。
- 验收：后续 PR 中每个修复都能追溯到先提交的失败测试。

---

## 建议执行顺序

1. **P0-2a → P0-2b → P0-2c → P0-2d**：串行，地基优先。
2. **P1-2 → P1-3 → P1-1**：P1-2 工作量最小且能立刻拿到数据（scroll listener 基线）；P1-1 最复杂，放后面。可与 P0-2 并行。
3. **P2-1**（分 2 个 PR：基础输入体验 → 表达式计算）：记账主路径，收益最直接。
4. **P2-2**：依赖 P0-2 完成。
5. **P3-1**：可与任何阶段并行，一次文档改动即可。

## 风险与边界

- **视觉回归**：P0-2 与 P2 的样式改造都要求逐页对比亮/暗两套主题，建议每次 PR 附截图。
- **动态颜色**：`--color-income` / `--color-expense` 支持运行时注入，清理 `:root` 时不能破坏回退链。
- **许可**：sure 为 AGPLv3，ledger 为 MIT。规范与思路可借鉴，JS/CSS 源码必须自行实现。
- **过度改造**：P1-2、P1-3 在 ledger 已有部分实现，务必以审计结果为准，避免重复造轮子。

---

## P0-2c 审计结论（2026-12-01）

对 `app/components/ds/` 的 21 个组件完成审计后，**决定不执行 palette → 语义 token 的批量替换**，原因如下：

- 语义 token 与色阶在**亮色**下部分精确匹配（`red-600` = `destructive` = `#ec2222`，`green-600` = `success`，`yellow-600` = `warning`）。
- 但在**暗色**下不一致：语义 token 有暗色覆盖（如 `destructive` → `#ef4444`），而色阶 token 没有（`red-600` 始终 `#ec2222`）。替换会导致暗色主题下颜色漂移，违反"视觉零回归"验收标准。
- 其余 palette 类（gray 中性阶、blue 强调阶、各类 `*-50/100/200/700/800/900`、`dark:` 变体）在 ledger 中承担具体层次角色，没有一一对应的语义 token（`accent` = `#2f6fed` ≠ `blue-600` = `#1570ef`），强行映射同样引入视觉回归。

实际替换尝试过 9 处 600 阶主色，编译验证发现暗色差异后已全部撤销。当前状态：DS 组件的 palette 类**保持不变**。

后续若要做真正的语义化收敛，正确顺序是：先为这些语义 token 补齐与现有色阶一致的暗色变体（或在 DS 组件中显式使用 `dark:` 变体锁定颜色），确认视觉等价后再替换。届时本项可重新打开。

---

## P0-2d 审计结论（2026-12-01）

**决定不执行暗色 utility 变量化改造**，原因：sure 需要该改造的前提在 ledger 不存在。

- sure 的问题：用 `@utility` 生成静态 `@apply` 块，暗色靠嵌套 `@variant theme-dark`，而嵌套 variant 无法覆盖伪元素（`placeholder:`、`backdrop:`），因此引入 `--utility-*` 变量在 `.dark` 块重定义。
- ledger 的现状：
  1. 没有任何 `@utility` 定义；
  2. 没有 `placeholder:text-*`、`backdrop:*`、`dark:placeholder:*` 等伪元素暗色变体用法；
  3. 暗色机制是 `.dark, [data-theme="dark"]` 块直接覆盖 `--color-*` CSS 变量，伪元素引用变量时天然继承暗色值，无需额外处理。
- 因此该项无实际问题可解，改造会引入无意义的复杂度。

若将来引入 `@utility` 或伪元素暗色变体，再重新评估本项。判定标准：出现 `@utility` 定义且需要伪元素暗色覆盖时。

---

## P1-3 审计结论（2026-12-01）

**决定不做批量改造**，理由：ledger 的 URL 状态覆盖已达标，计划中假设的缺口在仓库里不存在。

- 14 个控制器已使用 `URLSearchParams` / `replaceState` / hash 同步状态：account_page、account_sort、bill_statement、calendar_heatmap、category_detail、category_filter、entry_list、mobile_layout、report_tabs、settle_receivable、stats_loader、transaction_modal、view_mode、year_nav。
- 抽查 `view_mode`、`report_tabs` 的 `connect()`：均在初始化时从 URL / hash 还原状态，刷新可保持视图。
- 服务端没有用 session/cookie 存筛选或排序状态（唯一 session 用途是 import 的临时文件路径）。
- 剩余 12 个"有状态但未用 URL"的控制器均为组件内部瞬时状态（select 下拉、bulk_select 勾选、chart 可见性、拖拽排序、popover 开关），这些不放 URL 是正确设计——放 URL 会污染链接语义且无分享价值。
- query param 命名抽查一致（`view_mode`、`show_hidden`、`period_type` 等），无冲突。

重新评估的触发条件：出现新的筛选/排序状态存于内存或 localStorage 而非 URL 时，按 query params → localStorage → 数据库 的顺序逐级升级。

---

## P1-1 审计结论（2026-12-01）

**决定不实现 morph 状态恢复**，理由：ledger 没有使用 Turbo morph，该问题不存在。

- 全仓库搜索 `morph` / `turbo:morph` / `refresh="morph"`：无匹配（仅 `polymorphic` 模型关联，无关）。
- ledger 的页面局部刷新走 Turbo Frame 整页替换 + `turbo:load`，ADR-003 已处理 inline script IIFE 包裹、事件重绑定（`reinitializePageScripts`）、script 重新执行。
- sure 需要 morph 状态恢复是因为它用 Turbo 8 的 morph 渲染，morph 会复用 DOM 节点但重置 Stimulus 控制器内部状态；ledger 的替换模式会完整重建控制器，状态由 `connect()` 从 URL/DOM 还原（见 P1-3 审计）。

重新评估的触发条件：项目引入 `<turbo-frame refresh="morph">`、`turbo:morph-element` 事件或 Turbo 8 morph 渲染时。

---

## P2-1b 审计结论（2026-12-01）

**表达式计算已实现，无需重复开发。** `app/javascript/amount_expression.js` 已覆盖：

- 加减算式（`12.5+3`、`100-20.5+0.5`）
- 全角数字/符号归一化（`１２＋３`）、千分位逗号、空格
- 非法算式拦截（提交时阻止并聚焦输入框）
- 失焦时自动计算、提交前捕获阶段计算（表单自身监听读到结果）
- `inputmode="decimal"` 已在金额输入框视图配置

计划中假设的缺口不成立。唯一的真实缺陷是半分舍入的浮点误差（`1.005` → `1.00`），已在 P2-1a 修复（PR #423）。

---

## P2-2 进展与审计（2026-12-01）

**hotkey 与 DS::Table 部分无需新建：**

- 快捷键系统已完整实现：`shortcuts_controller.rb` 定义默认快捷键，`app/views/layouts/application.html.erb` 的全局 keydown 处理 n/s//、g 序列导航、? 帮助、Escape，另有可配置快捷键设置页面。sure 的 hotkey 控制器是已有能力的重复。
- `DS::Table` 尚未引入（12 个视图手写 `<table>`），但改造 12 个视图风险较高，且与本计划的其他项无依赖，作为独立后续项评估。

**本次交付：list_keyboard_navigation 控制器（基础设施）**

- 新增通用列表键盘导航控制器（ArrowDown/Up 移动焦点、Enter 触发行 click、输入框内不拦截），已注册 importmap + index.js，附 5 个测试。
- 该控制器是可复用能力，尚未接入交易列表：交易行本身没有 click handler（编辑/退款/删除是行内独立按钮），接入需同时定义行的激活行为（如点行打开编辑弹窗），属于交互变更，需配合 UI 验证单独进行。
- 接入指引：给列表容器加 `data-controller="list-keyboard-navigation"`，行元素带 `data-entry-id` 且可聚焦（tabindex），并定义行的 click 行为。
