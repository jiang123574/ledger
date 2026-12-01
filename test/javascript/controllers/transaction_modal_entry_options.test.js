import { describe, it, expect, vi } from 'vitest'
import TransactionModalController from '../../../app/javascript/controllers/transaction_modal_controller.js'

// 新建交易后前端用 createEntryCard 插入临时卡片，其编辑按钮走
// getEntryOptions().onEdit。这里验证该回调指向真实的编辑方法，
// 而不是未定义的 window.openEditTransactionModal（可选链会静默失败）。
function buildController() {
  const controller = Object.create(TransactionModalController.prototype)
  controller.openEditTransactionModal = vi.fn()
  controller.quickRefund = vi.fn()
  controller.executeDeleteRequest = vi.fn()
  return controller
}

describe('TransactionModalController#getEntryOptions', () => {
  it('onEdit 调用控制器的 openEditTransactionModal', () => {
    const controller = buildController()
    const options = controller.getEntryOptions()

    options.onEdit(42)

    expect(controller.openEditTransactionModal).toHaveBeenCalledWith({ params: { id: 42 } })
  })

  it('onEdit 不依赖未定义的全局 window.openEditTransactionModal', () => {
    expect(window.openEditTransactionModal).toBeUndefined()

    const controller = buildController()
    controller.getEntryOptions().onEdit(7)

    expect(controller.openEditTransactionModal).toHaveBeenCalledWith({ params: { id: 7 } })
  })

  it('onQuickRefund 委托给控制器 quickRefund', () => {
    const controller = buildController()
    controller.getEntryOptions().onQuickRefund(9)

    expect(controller.quickRefund).toHaveBeenCalled()
  })
})
