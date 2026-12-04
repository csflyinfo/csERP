/**
 * 应收结算锁巡检（PC 财务端）前端接口封装。
 *
 * 接口（ArSettlementInspectionController，权限 fin.sales_lock.view / fin.sales_lock.unlock）：
 *   POST /finance/sales-lock/inspect  双向巡检（body: { type?, keyword? }，可选过滤）
 *   POST /finance/sales-lock/unlock   强制解锁（body: { arNos: [...], reason }，原因必填）
 *
 * inspect 返回：records[]（每行 type/typeText/arNo/receiptNo/customerName/salesmanName/
 *   warehouseName/paymentMethod/amount|unreceivedAmount/description/suggestion/unlockable）、
 *   summary{total, byType}、scannedSettlingArs、scannedPendingReceipts。
 * 金额字段 amount/unreceivedAmount 已按 VIEW_FUND_FLOW / VIEW_AR_BALANCE 脱敏。
 * 所有路径由 client.js 自动加 /api 前缀与 Bearer token。
 */
import { post } from './client.js'

/** 双向巡检：type 空/ALL 表示全部类型；keyword 匹配应收单号/收款单号/客户/业务员。 */
export const salesLockInspect = (body = {}) => post('/finance/sales-lock/inspect', body)

/** 强制解锁：reason 必填（≤500 字）；锁主仍是有效待处理收款单时后端拒绝。 */
export const salesLockUnlock = (arNos, reason) => post('/finance/sales-lock/unlock', { arNos, reason })
