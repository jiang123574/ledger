import { describe, it, expect, vi, afterEach } from 'vitest'
import EntryListController from '../../../app/javascript/controllers/entry_list_controller.js'
import { startController, stopController } from './stimulus_test_helper.js'

// 「加载更多」改为请求服务端渲染的 Turbo Stream 片段，
// 前端不再调用 createEntryCard 拼卡片。
describe('EntryListController#fetchEntries', () => {
  let application

  afterEach(async () => {
    if (application) await stopController(application)
    delete global.fetch
    delete window.Turbo
    vi.restoreAllMocks()
  })

  async function mount(attrs = '') {
    window.Turbo = { renderStreamMessage: vi.fn() }
    const result = await startController('entry-list', EntryListController, `
      <div data-controller="entry-list"
           data-entry-list-page-value="1"
           data-entry-list-per-page-value="15"
           data-entry-list-total-count-value="40"${attrs}>
        <div data-entry-list-target="container"></div>
      </div>
    `)
    application = result.application
    const controller = application.getControllerForElementAndIdentifier(result.element, 'entry-list')
    return { element: result.element, controller }
  }

  it('请求 turbo_stream 并交给 Turbo 追加', async () => {
    const html = '<turbo-stream action="append" target="transactions-container"><template>x</template></turbo-stream>'
    const fetchSpy = vi.fn().mockResolvedValue({ text: () => Promise.resolve(html) })
    global.fetch = fetchSpy

    const { controller } = await mount()
    controller.fetchEntries(2)

    await vi.waitFor(() => expect(window.Turbo.renderStreamMessage).toHaveBeenCalledWith(html))

    const [url, options] = fetchSpy.mock.calls[0]
    expect(url).toContain('/accounts/entries?')
    expect(url).toContain('page=2')
    expect(url).not.toContain('format=json')
    expect(options.headers.Accept).toBe('text/vnd.turbo-stream.html')
  })

  it('带上当前筛选条件', async () => {
    const fetchSpy = vi.fn().mockResolvedValue({ text: () => Promise.resolve('<turbo-stream></turbo-stream>') })
    global.fetch = fetchSpy

    const { controller } = await mount(` data-entry-list-account-id-value="9"
                                          data-entry-list-period-type-value="month"
                                          data-entry-list-filter-type-value="EXPENSE"`)
    controller.fetchEntries(2)

    await vi.waitFor(() => expect(fetchSpy).toHaveBeenCalled())
    const [url] = fetchSpy.mock.calls[0]
    expect(url).toContain('account_id=9')
    expect(url).toContain('period_type=month')
    expect(url).toContain('type=EXPENSE')
  })

  it('请求成功后推进分页游标', async () => {
    global.fetch = vi.fn().mockResolvedValue({ text: () => Promise.resolve('<turbo-stream></turbo-stream>') })

    const { controller } = await mount()
    controller.fetchEntries(3)

    await vi.waitFor(() => expect(controller.currentPage).toBe(3))
  })
})
