import { describe, it, expect, afterEach } from 'vitest'
import AccountGroupsSettingController from '../../../app/javascript/controllers/account_groups_setting_controller.js'
import { startController, stopController } from './stimulus_test_helper.js'

// 设置页：账户分组默认状态写入 cookie，供服务端渲染时读取
describe('AccountGroupsSettingController 默认状态设置', () => {
  let application

  afterEach(async () => {
    if (application) await stopController(application)
    document.body.innerHTML = ''
    document.cookie = 'account_groups_mode=; path=/; max-age=0'
  })

  async function mount() {
    const result = await startController('account-groups-setting', AccountGroupsSettingController, `
      <div data-controller="account-groups-setting">
        <p data-account-groups-setting-target="hint" class="hidden"></p>
        <select data-action="change->account-groups-setting#change">
          <option value="expanded">默认不折叠</option>
          <option value="collapsed">默认折叠</option>
        </select>
      </div>
    `)
    application = result.application
    return result.element
  }

  function choose(element, value) {
    const select = element.querySelector('select')
    select.value = value
    select.dispatchEvent(new Event('change', { bubbles: true }))
  }

  it('选择默认折叠时写入 cookie', async () => {
    const element = await mount()
    choose(element, 'collapsed')

    expect(document.cookie).toContain('account_groups_mode=collapsed')
  })

  it('选择默认不折叠时写入 cookie', async () => {
    const element = await mount()
    choose(element, 'expanded')

    expect(document.cookie).toContain('account_groups_mode=expanded')
  })

  it('保存后显示提示文案', async () => {
    const element = await mount()
    choose(element, 'collapsed')

    const hint = element.querySelector('[data-account-groups-setting-target="hint"]')
    expect(hint.classList.contains('hidden')).toBe(false)
    expect(hint.textContent).toContain('已保存')
  })
})
