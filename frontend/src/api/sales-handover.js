/**
 * 业务员现金交账（PC 财务端）前端接口封装。
 *
 * 接口（SalesHandoverFinanceController，权限 fin.sales_handover.view/audit/reject）：
 *   POST /finance/sales-handover/page     列表（body: PageRequest）
 *   POST /finance/sales-handover/detail   详情（body: { handoverNo }，含 receipts[] 与 history[]）
 *   POST /finance/sales-handover/confirm  确认交账（仅无差异 PENDING_CONFIRM）
 *   POST /finance/sales-handover/reject   驳回交账（body: { handoverNo, reason }）
 *   POST /finance/sales-handover/receipt/cancel  撤销/作废业务员收款（body: { receiptNo, reason }）
 * 所有路径由 client.js 自动加 /api 前缀与 Bearer token；分页统一 POST + PageRequest。
 */
import { post } from './client.js'

/**
 * 交账分页查询。
 * @param {{pageNo?:number, pageSize?:number, filters?:{status?:string, keyword?:string, salesmanCode?:string}}} body
 *   status: ALL | PENDING_CONFIRM | APPROVED | REJECTED | DIFFERENCE
 */
export const salesHandoverPage = (body) => post('/finance/sales-handover/page', body)

/** 交账详情（receipts[] 含逐笔 AR 分配 allocations[]；history[] 为状态历史）。 */
export const salesHandoverDetail = (handoverNo) => post('/finance/sales-handover/detail', { handoverNo })

/** 确认交账：同事务审核并核销全部收款、写资金/客户流水、解锁应收；操作不可撤销。 */
export const salesHandoverConfirm = (handoverNo) => post('/finance/sales-handover/confirm', { handoverNo })

/** 驳回交账：reason 必填；只释放交账占用，不解除应收锁。 */
export const salesHandoverReject = (handoverNo, reason) => post('/finance/sales-handover/reject', { handoverNo, reason })

/**
 * PC 非现金到账确认（SALES_APP 业务员非现金收款，权限 fin.sales_receipt.confirm）。
 * 仅 business_source=SALES_APP、receipt_type=SETTLE、counterparty_type=CUSTOMER、
 * 财务 PENDING、sales_app_status=PENDING_CONFIRM 的非现金收款可确认；
 * 现金收款必须先走交账，后端直接拒绝。
 */
export const salesReceiptConfirmNonCash = (receiptNo) => post('/finance/sales-handover/receipt/confirm', { receiptNo })

/**
 * PC 撤销/作废业务员端收款（权限 fin.sales_receipt.cancel）。
 * 仅未审核、未入账、无资金/核销且处于待处理状态（现金未交账 / 非现金待确认）可撤销；
 * 交账中（PENDING_HANDOVER_CONFIRM）必须先驳回交账；重复撤销幂等返回真实详情。
 */
export const salesReceiptCancel = (receiptNo, reason) => post('/finance/sales-handover/receipt/cancel', { receiptNo, reason })
