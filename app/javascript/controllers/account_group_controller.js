import { Controller } from "@hotwired/stimulus"

// 左侧账户列表按类型分组的折叠控制。
// 折叠状态存入 localStorage，避免每次刷新都回到全部展开。
// 组内包含当前选中的账户时，折叠状态下在标题上显示一个圆点，提示用户选中项在哪。
export default class extends Controller {
  static targets = ["body", "icon", "collapsedDot"]
  static values = {
    key: String,
    selected: Boolean
  }

  connect() {
    this.apply(this.storedCollapsed)
  }

  toggle() {
    const next = !this.isCollapsed
    this.apply(next)
    this.store(next)
  }

  apply(collapsed) {
    if (!this.hasBodyTarget) return

    this.bodyTarget.classList.toggle("hidden", collapsed)
    if (this.hasIconTarget) this.iconTarget.classList.toggle("-rotate-90", collapsed)
    if (this.hasCollapsedDotTarget) {
      this.collapsedDotTarget.classList.toggle("hidden", !(collapsed && this.selectedValue))
    }
  }

  get isCollapsed() {
    return this.hasBodyTarget && this.bodyTarget.classList.contains("hidden")
  }

  get storageKey() {
    return `account-group-collapsed:${this.keyValue || "unknown"}`
  }

  get storedCollapsed() {
    try {
      return window.localStorage.getItem(this.storageKey) === "1"
    } catch (e) {
      return false
    }
  }

  store(collapsed) {
    try {
      window.localStorage.setItem(this.storageKey, collapsed ? "1" : "0")
    } catch (e) {
      // localStorage 不可用（隐私模式等）时忽略，仅本次会话生效
    }
  }
}
