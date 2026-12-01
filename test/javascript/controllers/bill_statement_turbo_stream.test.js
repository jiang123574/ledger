import { describe, it, expect, vi, afterEach } from 'vitest'
import BillStatementController from '../../../app/javascript/controllers/bill_statement_controller.js'

// 账单明细改为服务端渲染后：
// - loadBillEntries 请求 Turbo Stream，前端不再拼卡片
// - applyFilter 只按数据里的金额方向切换显示
describe('BillStatementController 账单明细渲染', () => {
  afterEach(() => {
    delete global.fetch
    delete window.Turbo
    document.body.innerHTML = ''
    vi.restoreAllMocks()
  })

  function buildController() {
    const controller = Object.create(BillStatementController.prototype)
    controller.accountIdValue = "7"
    controller.selectedStartDate = "2026-12-01"
    controller.selectedEndDate = "2026-12-31"
    rest(controller)
    return controller
  }

  function rest(controller) {
    controller.dispatchBillEntriesEvent = vi.fn()
  }

  it('请求 turbo_stream 片段并交给 Turbo 替换容器', async () => {
    const html = '<turbo-stream action="replace" target="bill-entries-container"><template>x</template></turbo-stream>'
    const fetchSpy = vi.fn().mockResolvedValue({ text: () => Promise.resolve(html) })
    global.fetch = fetchSpy
    window.Turbo = { renderStreamMessage: vi.fn() }

    const controller = buildController()
    controller.applyFilter = vi.fn()
    controller.loadBillEntries()

    await vi.waitFor(() => expect(window.Turbo.renderStreamMessage).toHaveBeenCalledWith(html))

    const [url, options] = fetchSpy.mock.calls[0]
    expect(url).toContain('/bills_entries?')
    expect(url).toContain('start_date=2026-12-01')
    expect(url).not.toContain('.json')
    expect(options.headers.Accept).toBe('text/vnd.turbo-stream.html')
    expect(controller.applyFilter).toHaveBeenCalled()
  })

  it('渲染完成后通知拖拽绑定', async () => {
    global.fetch = vi.fn().mockResolvedValue({ text: () => Promise.resolve('<turbo-stream></turbo-stream>') })
    window.Turbo = { renderStreamMessage: vi.fn() }

    const controller = buildController()
    controller.applyFilter = vi.fn()
    controller.loadBillEntries()

    await vi.waitFor(() =>
      expect(controller.dispatchBillEntriesEvent).toHaveBeenCalledWith('credit-bill-entries:rendered', {})
    )
  })

  it('applyFilter 按金额方向切换行的显示', () => {
    document.body.innerHTML = `
      <div id="bill-entries-container">
        <div data-entry-id="1" data-entry-amount-sign="in"></div>
        <div data-entry-id="2" data-entry-amount-sign="out"></div>
      </div>
    `
    const controller = buildController()
    const rows = document.querySelectorAll('[data-entry-amount-sign]')

    controller.currentBillFilter = 'repay'
    controller.applyFilter()
    expect(rows[0].style.display).toBe('')
    expect(rows[1].style.display).toBe('none')

    controller.currentBillFilter = 'spend'
    controller.applyFilter()
    expect(rows[0].style.display).toBe('none')
    expect(rows[1].style.display).toBe('')

    controller.currentBillFilter = 'all'
    controller.applyFilter()
    expect(rows[0].style.display).toBe('')
    expect(rows[1].style.display).toBe('')
  })
})
