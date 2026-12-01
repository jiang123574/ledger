import { describe, it, expect, afterEach } from 'vitest'
import AccountGroupController from '../../../app/javascript/controllers/account_group_controller.js'
import { startController, stopController } from './stimulus_test_helper.js'

// 左侧账户分组的折叠：状态持久化 + 折叠时提示选中账户所在分组
describe('AccountGroupController 账户分组折叠', () => {
  let application

  afterEach(async () => {
    if (application) await stopController(application)
    document.body.innerHTML = ''
    window.localStorage.clear()
  })

  async function mount({ selected = false, key = 'ASSET' } = {}) {
    const result = await startController('account-group', AccountGroupController, `
      <div data-controller="account-group"
           data-account-group-key-value="${key}"
           data-account-group-selected-value="${selected}">
        <button data-action="click->account-group#toggle">
          <svg data-account-group-target="icon"></svg>
          <span data-account-group-target="collapsedDot" class="hidden"></span>
        </button>
        <div data-account-group-target="body"><p>account</p></div>
      </div>
    `)
    application = result.application
    return result.element
  }

  const body = el => el.querySelector('[data-account-group-target="body"]')
  const dot = el => el.querySelector('[data-account-group-target="collapsedDot"]')

  it('默认全部展开', async () => {
    const element = await mount()
    expect(body(element).classList.contains('hidden')).toBe(false)
  })

  it('点击标题折叠并写入 localStorage', async () => {
    const element = await mount()
    element.querySelector('button').click()

    expect(body(element).classList.contains('hidden')).toBe(true)
    expect(window.localStorage.getItem('account-group-collapsed:ASSET')).toBe('1')
  })

  it('再次点击展开并清除记录', async () => {
    const element = await mount()
    const button = element.querySelector('button')
    button.click()
    button.click()

    expect(body(element).classList.contains('hidden')).toBe(false)
    expect(window.localStorage.getItem('account-group-collapsed:ASSET')).toBe('0')
  })

  it('重新挂载后恢复上次的折叠状态', async () => {
    window.localStorage.setItem('account-group-collapsed:ASSET', '1')
    const element = await mount()

    expect(body(element).classList.contains('hidden')).toBe(true)
  })

  it('折叠且组内有选中账户时显示提示圆点', async () => {
    window.localStorage.setItem('account-group-collapsed:ASSET', '1')
    const element = await mount({ selected: true })

    expect(dot(element).classList.contains('hidden')).toBe(false)
  })

  it('展开时不显示提示圆点', async () => {
    window.localStorage.setItem('account-group-collapsed:ASSET', '0')
    const element = await mount({ selected: true })

    expect(dot(element).classList.contains('hidden')).toBe(true)
  })

  it('不同分组互不影响', async () => {
    window.localStorage.setItem('account-group-collapsed:LIABILITY', '1')
    const element = await mount({ key: 'ASSET' })

    expect(body(element).classList.contains('hidden')).toBe(false)
  })
})
