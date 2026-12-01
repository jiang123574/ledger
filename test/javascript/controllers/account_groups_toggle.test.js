import { describe, it, expect, afterEach } from 'vitest'
import AccountGroupsController from '../../../app/javascript/controllers/account_groups_controller.js'
import { startController, stopController } from './stimulus_test_helper.js'

// 左侧账户分组折叠：
// - expanded 模式：各分组独立折叠，状态记在 localStorage
// - collapsed 模式：只展开选中账户所在分组，切换账户自动收起其他（手风琴）
describe('AccountGroupsController 分组折叠', () => {
  let application

  afterEach(async () => {
    if (application) await stopController(application)
    document.body.innerHTML = ''
    window.localStorage.clear()
  })

  function html({ mode = 'expanded', assetSelected = false, liabilitySelected = false }) {
    return `
      <div data-controller="account-groups" data-account-groups-mode-value="${mode}">
        <div data-account-groups-target="group" data-group-key="ASSET" data-selected="${assetSelected}">
          <button data-action="click->account-groups#toggle">
            <svg data-account-groups-target="icon"></svg>
            <span data-account-groups-target="dot" class="hidden"></span>
          </button>
          <div data-account-groups-target="body">
            <div data-account-id="1" class="account-drag-item">现金</div>
          </div>
        </div>
        <div data-account-groups-target="group" data-group-key="LIABILITY" data-selected="${liabilitySelected}">
          <button data-action="click->account-groups#toggle">
            <svg data-account-groups-target="icon"></svg>
            <span data-account-groups-target="dot" class="hidden"></span>
          </button>
          <div data-account-groups-target="body">
            <div data-account-id="2" class="account-drag-item">房贷</div>
          </div>
        </div>
      </div>
    `
  }

  async function mount(opts = {}) {
    const result = await startController('account-groups', AccountGroupsController, html(opts))
    application = result.application
    const element = result.element
    const groups = element.querySelectorAll('[data-account-groups-target="group"]')
    return {
      element,
      assetGroup: groups[0],
      liabilityGroup: groups[1]
    }
  }

  const body = group => group.querySelector('[data-account-groups-target="body"]')
  const dot = group => group.querySelector('[data-account-groups-target="dot"]')
  const isHidden = group => body(group).classList.contains('hidden')

  describe('expanded 模式（默认不折叠）', () => {
    it('初始全部分组展开', async () => {
      const { assetGroup, liabilityGroup } = await mount()

      expect(isHidden(assetGroup)).toBe(false)
      expect(isHidden(liabilityGroup)).toBe(false)
    })

    it('点击标题只折叠自己并写入 localStorage', async () => {
      const { assetGroup, liabilityGroup } = await mount()
      assetGroup.querySelector('button').click()

      expect(isHidden(assetGroup)).toBe(true)
      expect(isHidden(liabilityGroup)).toBe(false)
      expect(window.localStorage.getItem('account-group-collapsed:ASSET')).toBe('1')
    })

    it('重新挂载恢复上次的折叠状态', async () => {
      window.localStorage.setItem('account-group-collapsed:ASSET', '1')
      const { assetGroup, liabilityGroup } = await mount()

      expect(isHidden(assetGroup)).toBe(true)
      expect(isHidden(liabilityGroup)).toBe(false)
    })

    it('折叠且组内有选中账户时显示提示圆点', async () => {
      const { assetGroup } = await mount({ assetSelected: true })
      assetGroup.querySelector('button').click()

      expect(dot(assetGroup).classList.contains('hidden')).toBe(false)
    })
  })

  describe('collapsed 模式（默认折叠）', () => {
    it('只展开选中账户所在分组', async () => {
      const { assetGroup, liabilityGroup } = await mount({ mode: 'collapsed', liabilitySelected: true })

      expect(isHidden(assetGroup)).toBe(true)
      expect(isHidden(liabilityGroup)).toBe(false)
    })

    it('没有选中账户时全部分组收起', async () => {
      const { assetGroup, liabilityGroup } = await mount({ mode: 'collapsed' })

      expect(isHidden(assetGroup)).toBe(true)
      expect(isHidden(liabilityGroup)).toBe(true)
    })

    it('点击另一个分组的账户时自动收起原分组（手风琴）', async () => {
      const { assetGroup, liabilityGroup } = await mount({ mode: 'collapsed', assetSelected: true })

      expect(isHidden(assetGroup)).toBe(false)

      liabilityGroup.querySelector('[data-account-id="2"]').click()

      expect(isHidden(liabilityGroup)).toBe(false)
      expect(isHidden(assetGroup)).toBe(true)
    })

    it('切换后选中标记跟着转移', async () => {
      const { assetGroup, liabilityGroup } = await mount({ mode: 'collapsed', assetSelected: true })

      liabilityGroup.querySelector('[data-account-id="2"]').click()

      expect(liabilityGroup.dataset.selected).toBe('true')
      expect(assetGroup.dataset.selected).toBe('false')
    })

    it('点击标题展开自己时收起其他分组', async () => {
      const { assetGroup, liabilityGroup } = await mount({ mode: 'collapsed', assetSelected: true })

      liabilityGroup.querySelector('button').click()

      expect(isHidden(liabilityGroup)).toBe(false)
      expect(isHidden(assetGroup)).toBe(true)
    })

    it('手动折叠选中的分组时显示提示圆点', async () => {
      const { assetGroup } = await mount({ mode: 'collapsed', assetSelected: true })
      assetGroup.querySelector('button').click()

      expect(isHidden(assetGroup)).toBe(true)
      expect(dot(assetGroup).classList.contains('hidden')).toBe(false)
    })
  })
})
