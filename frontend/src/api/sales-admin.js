/**
 * 管理通业务员端 · PC 后台批三管理接口（原型屏 35 拜访计划管理 / 屏 36 客户审核）。
 *
 * 后端：com.erp.sales.admin 包
 *   CustomerApplyAdminController     /sales/admin/customer-apply  拓店申请审核
 *   CustomerChangeAdminController    /sales/admin/customer-change 档案变更审核
 *   SalesVisitPlanAdminController    /sales/admin/visit-plan      拜访计划管理
 *
 * 权限点（@RequirePerm 实际值）：
 *   sales.customer_apply.view   查看（拓店 + 档案变更列表/详情）
 *   sales.customer_apply.audit  审核通过
 *   sales.customer_apply.reject 审核驳回
 *   sales.visit.view           拜访计划查看
 *   sales.visit.edit           后台代建拜访计划
 *
 * 注意：
 *   - 分页上限 200（PageRequest.safePageSize），pageSize 超 200 会被后端钳制；
 *   - 催办：后端明示真实 SALES 通知服务不存在、未开放 remind 端点（不伪成功），
 *     前端不提供伪成功催办入口；
 *   - 审核/驳回均以 applyId（或 planId）为准，ID 一律来自后端列表/详情，不自行构造。
 */
import { post } from './client.js'

// ==================== 拓店申请审核 ====================

/** 拓店申请分页：{ pageNo, pageSize, filters: { status?, salesmanCode? } } */
export function customerApplyPage(params = {}) {
  return post('/sales/admin/customer-apply/page', params)
}

/** 拓店申请详情（含经纬度 / 门店照片 / 审核信息），body { applyId } */
export function customerApplyDetail(applyId) {
  return post('/sales/admin/customer-apply/detail', { applyId })
}

/** 拓店审核通过（原子抢占 + 同事务建档）：{ applyId, priceGroupCode?, creditLimit? } */
export function customerApplyAudit(applyId, body = {}) {
  return post('/sales/admin/customer-apply/audit', { applyId, ...body })
}

/** 拓店驳回（原因必填）：{ applyId, reason } */
export function customerApplyReject(applyId, reason) {
  return post('/sales/admin/customer-apply/reject', { applyId, reason })
}

// ==================== 客户档案变更审核 ====================

/** 档案变更申请分页：{ pageNo, pageSize, filters: { status?, salesmanCode? } }；行含 summary/beforeJson/afterJson */
export function customerChangePage(params = {}) {
  return post('/sales/admin/customer-change/page', params)
}

/** 档案变更详情（真实 before/after 快照 + 服务端 diff），body { applyId } */
export function customerChangeDetail(applyId) {
  return post('/sales/admin/customer-change/detail', { applyId })
}

/** 档案变更审核通过（hash 防陈旧覆盖），body { applyId } */
export function customerChangeApprove(applyId) {
  return post('/sales/admin/customer-change/approve', { applyId })
}

/** 档案变更驳回（原因必填）：{ applyId, reason } */
export function customerChangeReject(applyId, reason) {
  return post('/sales/admin/customer-change/reject', { applyId, reason })
}

// ==================== 拜访计划管理 ====================

/** 拜访计划分页：{ pageNo, pageSize, filters: { planDate?, salesmanCode? } } */
export function visitPlanPage(params = {}) {
  return post('/sales/admin/visit-plan/page', params)
}

/** 拜访计划详情（明细 + 有效执行统计 + 逾期标志），body { planId } */
export function visitPlanDetail(planId) {
  return post('/sales/admin/visit-plan/detail', { planId })
}

/** 后台代建拜访计划：{ planDate, salesmanCode, remark?, items: [{ customerCode, plannedAt?, remark? }] }（顺序即拜访顺序） */
export function visitPlanCreate(body = {}) {
  return post('/sales/admin/visit-plan/create', body)
}

/** 催办拜访计划：给计划归属业务员发 VISIT 站内消息，返回真实发送结果 { planId, salesmanCode, employeeId, notified, messageId } */
export function visitPlanRemind(planId) {
  return post('/sales/admin/visit-plan/remind', { planId })
}
