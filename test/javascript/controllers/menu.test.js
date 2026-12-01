import { describe, it, expect, vi, afterEach, beforeEach } from 'vitest'
import MenuController from '../../../app/javascript/controllers/menu_controller.js'
import { startController, stopController } from './stimulus_test_helper.js'

// Track autoUpdate lifecycle so we can assert listeners are not left running
// while the menu is closed.
const autoUpdateMock = vi.fn(() => {
  const cleanup = vi.fn()
  autoUpdateMock.cleanups.push(cleanup)
  return cleanup
})
autoUpdateMock.cleanups = []

vi.mock('@floating-ui/dom', () => ({
  autoUpdate: (...args) => autoUpdateMock(...args),
  computePosition: () => Promise.resolve({ x: 0, y: 0 }),
  offset: () => {},
  shift: () => {}
}))

describe('MenuController', () => {
  let application

  beforeEach(() => {
    autoUpdateMock.mockClear()
    autoUpdateMock.cleanups = []
  })

  afterEach(async () => {
    if (application) await stopController(application)
  })

  async function mountMenu() {
    const result = await startController('menu', MenuController, `
      <div data-controller="menu" data-menu-placement-value="bottom-end">
        <button data-menu-target="button">Open</button>
        <div data-menu-target="content" class="hidden">Menu content</div>
      </div>
    `)
    application = result.application
    return result.element
  }

  it('does not start autoUpdate while the menu is closed', async () => {
    await mountMenu()
    expect(autoUpdateMock).not.toHaveBeenCalled()
  })

  it('starts autoUpdate when the menu opens', async () => {
    const element = await mountMenu()
    const button = element.querySelector('[data-menu-target="button"]')

    button.dispatchEvent(new MouseEvent('click', { bubbles: true }))

    expect(autoUpdateMock).toHaveBeenCalledTimes(1)
  })

  it('stops autoUpdate when the menu closes', async () => {
    const element = await mountMenu()
    const button = element.querySelector('[data-menu-target="button"]')

    button.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    expect(autoUpdateMock).toHaveBeenCalledTimes(1)

    button.dispatchEvent(new MouseEvent('click', { bubbles: true }))

    expect(autoUpdateMock.cleanups).toHaveLength(1)
    expect(autoUpdateMock.cleanups[0]).toHaveBeenCalled()
  })
})
