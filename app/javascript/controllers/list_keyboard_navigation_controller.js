import { Controller } from "@hotwired/stimulus"

/**
 * List Keyboard Navigation - move focus between rows with arrow keys.
 *
 * Usage:
 *   <div data-controller="list-keyboard-navigation">
 *     <div data-entry-id="1">Row 1</div>
 *     <div data-entry-id="2">Row 2</div>
 *   </div>
 *
 * Rows are selected via the item-selector value (default: [data-entry-id]).
 * ArrowDown / ArrowUp move focus within the list without wrapping.
 * Enter activates the focused row by dispatching a click, so existing
 * data-action click handlers are reused.
 * Keyboard input inside form fields is left alone.
 */
export default class extends Controller {
  static values = {
    itemSelector: { type: String, default: "[data-entry-id]" }
  }

  connect() {
    this.boundKeydown = this.handleKeydown.bind(this)
    this.element.addEventListener("keydown", this.boundKeydown)
  }

  disconnect() {
    this.element.removeEventListener("keydown", this.boundKeydown)
  }

  get items() {
    return Array.from(this.element.querySelectorAll(this.itemSelectorValue))
  }

  handleKeydown(event) {
    if (event.ctrlKey || event.metaKey || event.altKey) return

    const target = event.target
    // Let form fields keep their own arrow-key behaviour.
    if (target && ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName)) return

    const items = this.items
    if (items.length === 0) return

    const currentIndex = items.indexOf(document.activeElement)
    if (currentIndex === -1) return

    switch (event.key) {
      case "ArrowDown": {
        event.preventDefault()
        const next = items[currentIndex + 1]
        if (next) next.focus()
        break
      }
      case "ArrowUp": {
        event.preventDefault()
        const previous = items[currentIndex - 1]
        if (previous) previous.focus()
        break
      }
      case "Enter": {
        event.preventDefault()
        items[currentIndex].click()
        break
      }
    }
  }
}
