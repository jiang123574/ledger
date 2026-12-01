import { describe, it, expect, afterEach } from 'vitest'
import ListKeyboardNavigationController from '../../../app/javascript/controllers/list_keyboard_navigation_controller.js'
import { startController, stopController } from './stimulus_test_helper.js'

describe('ListKeyboardNavigationController', () => {
  let application

  afterEach(async () => {
    if (application) await stopController(application)
  })

  async function mountList() {
    const result = await startController('list-keyboard-navigation', ListKeyboardNavigationController, `
      <div data-controller="list-keyboard-navigation">
        <div data-entry-id="1" class="row" tabindex="0">Row 1</div>
        <div data-entry-id="2" class="row" tabindex="0">Row 2</div>
        <div data-entry-id="3" class="row" tabindex="0">Row 3</div>
      </div>
    `)
    application = result.application
    return result.element
  }

  it('moves focus to the next row on ArrowDown', async () => {
    const list = await mountList()
    const rows = list.querySelectorAll('[data-entry-id]')

    rows[0].focus()
    rows[0].dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true }))

    expect(document.activeElement).toBe(rows[1])
  })

  it('moves focus to the previous row on ArrowUp', async () => {
    const list = await mountList()
    const rows = list.querySelectorAll('[data-entry-id]')

    rows[2].focus()
    rows[2].dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))

    expect(document.activeElement).toBe(rows[1])
  })

  it('does not move focus past the first or last row', async () => {
    const list = await mountList()
    const rows = list.querySelectorAll('[data-entry-id]')

    rows[0].focus()
    rows[0].dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
    expect(document.activeElement).toBe(rows[0])

    rows[2].focus()
    rows[2].dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true }))
    expect(document.activeElement).toBe(rows[2])
  })

  it('activates the focused row on Enter', async () => {
    const list = await mountList()
    const rows = list.querySelectorAll('[data-entry-id]')
    let clicked = null
    rows[1].addEventListener('click', () => { clicked = rows[1].dataset.entryId })

    rows[1].focus()
    rows[1].dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))

    expect(clicked).toBe('2')
  })

  it('ignores arrow keys when focus is in an input', async () => {
    const list = await mountList()
    const rows = list.querySelectorAll('[data-entry-id]')
    const input = document.createElement('input')
    list.prepend(input)

    input.focus()
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true }))

    expect(document.activeElement).toBe(input)
  })
})
