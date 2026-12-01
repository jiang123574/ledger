import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import TransactionModalController from '../../../app/javascript/controllers/transaction_modal_controller.js'

vi.mock('utils/toast_utils', () => ({
  showSuccessToast: vi.fn(),
  showErrorToast: vi.fn(),
  showInfoToast: vi.fn()
}))

// submitAndContinue 在「保存并继续」时按视图选择响应格式：
// - 普通列表：turbo_stream，由服务端渲染整页列表后替换容器
// - 信用卡账单：仍用 JSON + 前端插入
describe('TransactionModalController#submitAndContinue 响应格式', () => {
  function buildController() {
    return Object.create(TransactionModalController.prototype)
  }

  function mountForm() {
    document.body.innerHTML = `
      <div id="add-transaction-modal">
        <form action="/transactions">
          <input name="transaction[amount]" value="100" />
          <button data-action="click->transaction-modal#submitAndContinue">保存并继续</button>
        </form>
      </div>
    `
  }

  beforeEach(() => {
    mountForm()
    window.history.replaceState({}, '', '/accounts')
    window.Turbo = { renderStreamMessage: vi.fn() }
  })

  afterEach(() => {
    delete window.Turbo
    delete global.fetch
    vi.restoreAllMocks()
  })

  it('普通视图请求 turbo_stream 并交给 Turbo 渲染', async () => {
    const streamHtml = '<turbo-stream action="replace" target="transactions-container"><template>x</template></turbo-stream>'
    const fetchSpy = vi.fn().mockResolvedValue({
      ok: true,
      text: () => Promise.resolve(streamHtml)
    })
    global.fetch = fetchSpy

    buildController().submitAndContinue()

    await vi.waitFor(() => expect(window.Turbo.renderStreamMessage).toHaveBeenCalledWith(streamHtml))

    const [url, options] = fetchSpy.mock.calls[0]
    expect(url).toContain('/transactions')
    expect(url).not.toContain('.json')
    expect(options.headers.Accept).toBe('text/vnd.turbo-stream.html')
  })

  it('账单视图继续请求 JSON', async () => {
    window.history.replaceState({}, '', '/accounts?view_mode=bill')
    const fetchSpy = vi.fn().mockResolvedValue({
      ok: true,
      json: () => Promise.resolve({ success: true, entry: null })
    })
    global.fetch = fetchSpy

    buildController().submitAndContinue()

    await vi.waitFor(() => expect(fetchSpy).toHaveBeenCalled())
    const [url, options] = fetchSpy.mock.calls[0]
    expect(url).toContain('/transactions.json')
    expect(options.headers.Accept).toBe('application/json')
    expect(window.Turbo.renderStreamMessage).not.toHaveBeenCalled()
  })

  it('turbo_stream 成功后清空金额输入框并把焦点移回', async () => {
    global.fetch = vi.fn().mockResolvedValue({
      ok: true,
      text: () => Promise.resolve('<turbo-stream action="replace" target="transactions-container"><template>x</template></turbo-stream>')
    })

    buildController().submitAndContinue()

    const amount = document.querySelector('input[name="transaction[amount]"]')
    await vi.waitFor(() => expect(amount.value).toBe(''))
  })
})
