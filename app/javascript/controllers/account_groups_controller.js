import { Controller } from "@hotwired/stimulus"

// 左侧账户分组的折叠管理（父级控制器，统一管理所有分组）。
//
// 两种模式（来自设置页的 cookie，渲染时传入 modeValue）：
// - expanded（默认不折叠）：各分组独立折叠，状态记进 localStorage
// - collapsed（默认折叠）：只展开当前选中账户所在分组，切换账户时自动收起其他分组（手风琴）
//
// 注意：切换账户走的是 pushState + 局部刷新，左侧栏不会重新渲染，
// 所以手风琴必须在点击时由 JS 自己处理，不能依赖服务端重新渲染。
const STORAGE_PREFIX = "account-group-collapsed:"

export default class extends Controller {
  static targets = ["group"]
  static values = { mode: String }

  connect() {
    this.onListClick = this.onListClick.bind(this)
    // 捕获阶段监听，确保在 account-page 的 filterByAccount 之前拿到点击
    this.element.addEventListener("click", this.onListClick, true)
    this.syncAll()
  }

  disconnect() {
    this.element.removeEventListener("click", this.onListClick, true)
  }

  get collapsedMode() {
    return this.modeValue === "collapsed"
  }

  // 点击某个账户：collapsed 模式下切换手风琴，只保留该账户所在分组展开
  onListClick(event) {
    if (!this.collapsedMode) return

    const accountItem = event.target.closest("[data-account-id]")
    if (!accountItem) return

    const group = accountItem.closest("[data-account-groups-target='group']")
    if (!group) return

    this.markSelected(group)
    this.openOnly(group)
  }

  toggle(event) {
    const button = event.currentTarget
    const group = button.closest("[data-account-groups-target='group']")
    if (!group) return

    if (this.collapsedMode) {
      // 手风琴：展开自己时收起其他；再次点击则收起自己
      if (this.isCollapsed(group)) {
        this.openOnly(group)
      } else {
        this.setCollapsed(group, true)
      }
    } else {
      const next = !this.isCollapsed(group)
      this.setCollapsed(group, next)
      this.persist(group, next)
    }
  }

  // 按模式初始化所有分组
  syncAll() {
    this.groupTargets.forEach(group => {
      if (this.collapsedMode) {
        this.setCollapsed(group, group.dataset.selected !== "true")
      } else {
        this.setCollapsed(group, this.storedCollapsed(group))
      }
    })
  }

  openOnly(targetGroup) {
    this.groupTargets.forEach(group => {
      this.setCollapsed(group, group !== targetGroup)
    })
  }

  markSelected(targetGroup) {
    this.groupTargets.forEach(group => {
      group.dataset.selected = group === targetGroup ? "true" : "false"
    })
  }

  isCollapsed(group) {
    const body = group.querySelector("[data-account-groups-target='body']")
    return body ? body.classList.contains("hidden") : false
  }

  setCollapsed(group, collapsed) {
    const body = group.querySelector("[data-account-groups-target='body']")
    const icon = group.querySelector("[data-account-groups-target='icon']")
    const dot = group.querySelector("[data-account-groups-target='dot']")

    if (body) body.classList.toggle("hidden", collapsed)
    if (icon) icon.classList.toggle("-rotate-90", collapsed)
    // 折叠时若组内含当前选中账户，标题上给出提示
    if (dot) dot.classList.toggle("hidden", !(collapsed && group.dataset.selected === "true"))
  }

  storageKey(group) {
    return `${STORAGE_PREFIX}${group.dataset.groupKey || "unknown"}`
  }

  storedCollapsed(group) {
    try {
      return window.localStorage.getItem(this.storageKey(group)) === "1"
    } catch (e) {
      return false
    }
  }

  persist(group, collapsed) {
    try {
      window.localStorage.setItem(this.storageKey(group), collapsed ? "1" : "0")
    } catch (e) {
      // localStorage 不可用时忽略
    }
  }
}
