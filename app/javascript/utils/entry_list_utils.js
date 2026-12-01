// Entry list utilities
// 列表渲染已全部由服务端 partial 负责（见 accounts/_entry_row.html.erb），
// 这里只保留与 DOM 清理/控制器查找相关的辅助函数。

/**
 * Remove an entry from the list with animation
 * @param {string} id - The entry ID to remove
 */
export function removeEntryFromList(id) {
  const containers = [
    document.querySelector('#transactions-container'),
    document.querySelector('#bill-entries-container'),
    document.querySelector('[data-detail-container]')
  ].filter(c => c)

  containers.forEach(container => {
    const elementsToRemove = []

    // Desktop row
    const desktopRow = container.querySelector(`[data-entry-id="${id}"]`)
    if (desktopRow) elementsToRemove.push(desktopRow)

    // Mobile card
    const mobileRow = container.querySelector(`[data-mobile-entry-id="${id}"]`)
    if (mobileRow) elementsToRemove.push(mobileRow)

    // Add animation
    elementsToRemove.forEach(el => {
      el.style.transition = 'opacity 0.2s, height 0.3s, padding 0.3s, margin 0.3s'
      el.style.opacity = '0'
      el.style.height = '0'
      el.style.padding = '0'
      el.style.margin = '0'
      el.style.overflow = 'hidden'
    })

    // Remove after animation
    setTimeout(() => {
      elementsToRemove.forEach(el => el.remove())
    }, 300)
  })
}

/**
 * Get bill-statement controller instance
 * @returns {Object|null} The controller instance or null
 */
export function getBillStatementController() {
  const element = document.querySelector('[data-controller="bill-statement"]')
  if (element && window.Stimulus) {
    return window.Stimulus.getControllerForElementAndIdentifier(element, 'bill-statement')
  }
  return null
}
