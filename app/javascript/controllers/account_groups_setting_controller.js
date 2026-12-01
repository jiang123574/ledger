import { Controller } from "@hotwired/stimulus"

// 设置页：账户分组默认状态（默认折叠 / 默认不折叠）。
// 选择结果写入 cookie，服务端渲染左侧栏时直接读取，避免「先全部展开、再被 JS 收起」的闪动。
export default class extends Controller {
  static targets = ["hint"]

  change(event) {
    const mode = event.target.value === "collapsed" ? "collapsed" : "expanded"
    const maxAge = 60 * 60 * 24 * 365

    document.cookie = `account_groups_mode=${mode}; path=/; max-age=${maxAge}; SameSite=Lax`

    this.showHint(mode)
  }

  showHint(mode) {
    if (!this.hasHintTarget) return

    this.hintTarget.textContent = mode === "collapsed"
      ? "已保存：账户页将只展开当前选中的分组"
      : "已保存：账户页将默认展开全部分组"
    this.hintTarget.classList.remove("hidden")

    clearTimeout(this.hintTimer)
    this.hintTimer = setTimeout(() => {
      if (this.hasHintTarget) this.hintTarget.classList.add("hidden")
    }, 3000)
  }

  disconnect() {
    clearTimeout(this.hintTimer)
  }
}
