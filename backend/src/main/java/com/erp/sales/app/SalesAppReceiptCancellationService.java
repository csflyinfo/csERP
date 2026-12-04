package com.erp.sales.app;

import com.erp.finance.ArSettlementLockService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.erp.system.KeyFields;
import com.erp.system.OperationAction;
import com.erp.system.OperationModule;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * SALES_APP 业务员端收款撤销（APP 本人撤销 + PC 财务作废共用同一受控状态机）。
 *
 * <p>硬规则（与 docs 管理通APP-业务员端一期产品方案-V2.1.md §5.5/5.6 一致）：
 * <ul>
 *   <li>仅未审核、未入账、未产生资金流水/核销且处于待处理状态的收款可撤销：现金未交账
 *       {@code PENDING_HANDOVER}、非现金待确认 {@code PENDING_CONFIRM}；</li>
 *   <li>现金已交账 {@code PENDING_HANDOVER_CONFIRM} 必须先由财务驳回交账回到
 *       {@code PENDING_HANDOVER} 才能撤销，不能绕过交账占用；</li>
 *   <li>撤销与解锁同事务：置 {@code status='CANCELLED'}/{@code sales_app_status='VOID'}，
 *       只释放本收款单持有的应收结算锁，绝不误解锁其他单据；</li>
 *   <li>重复撤销幂等：已撤销单据直接返回真实详情，不重复解锁、不重复记日志。</li>
 * </ul>
 * PC 侧作废也走本服务，FinanceController 后台手工入口（删除/审核等）继续被
 * {@code assertManualReceiptAllowed} 封堵，不提供旁路。
 */
@Service
public class SalesAppReceiptCancellationService {

    /** 业务员端可自行撤销的收款状态：现金未交账 / 非现金待确认。 */
    private static final List<String> CANCELLABLE = List.of(
            SalesAppReceiptService.PENDING_HANDOVER, SalesAppReceiptService.PENDING_CONFIRM);

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final ArSettlementLockService settlementLocks;
    private final OperationLogService opLog;

    public SalesAppReceiptCancellationService(JdbcTemplate jdbc, SalesAppContext context,
                                              ArSettlementLockService settlementLocks,
                                              OperationLogService opLog) {
        this.jdbc = jdbc;
        this.context = context;
        this.settlementLocks = settlementLocks;
        this.opLog = opLog;
    }

    /** APP 业务员撤销：仅本人当前仓、SALES_APP 且未完成资金/核销的待处理收款。 */
    @Transactional
    public Map<String, Object> cancelBySalesman(String receiptNo, String reason) {
        SalesIdentity identity = context.requireIdentity();
        return cancelInternal(receiptNo, reason,
                "SELECT r.* FROM fin_receipt_bill r WHERE r.receipt_no=? AND r.business_source='SALES_APP' "
                        + "AND r.salesman_code=? AND r.warehouse_id=? FOR UPDATE",
                List.of(text(receiptNo), identity.salesmanCode(), identity.warehouseId()),
                "收款单不存在或无权撤销");
    }

    /** PC 财务作废：同一受控状态机，逐条复核真实状态，不放开后台手工旁路。 */
    @Transactional
    public Map<String, Object> cancelByFinance(String receiptNo, String reason) {
        return cancelInternal(receiptNo, reason,
                "SELECT r.* FROM fin_receipt_bill r WHERE r.receipt_no=? FOR UPDATE",
                List.of(text(receiptNo)), "收款单不存在");
    }

    private Map<String, Object> cancelInternal(String receiptNo, String reason,
                                               String lockSql, List<Object> lockArgs, String missingMessage) {
        String remark = text(reason);
        if (remark.isEmpty()) throw new IllegalArgumentException("请填写撤销原因");
        if (remark.length() > 500) throw new IllegalArgumentException("撤销原因不能超过 500 字");
        List<ReceiptHead> heads = jdbc.query(lockSql, (rs, rowNum) -> new ReceiptHead(
                        rs.getString("receipt_id"), rs.getString("receipt_no"), rs.getString("status"),
                        rs.getString("sales_app_status"), rs.getString("payment_method"),
                        rs.getString("receipt_type"), rs.getString("business_source"),
                        rs.getString("counterparty_type"), rs.getString("counterparty_code"),
                        rs.getString("counterparty_name"), rs.getString("fund_account"),
                        rs.getBigDecimal("total_amount"), rs.getBigDecimal("verified_amount")),
                lockArgs.toArray());
        if (heads.isEmpty()) throw new IllegalArgumentException(missingMessage);
        ReceiptHead head = heads.get(0);

        // 幂等：已撤销直接返回真实详情，不重复解锁、不重复记日志
        if ("CANCELLED".equals(head.status()) && "VOID".equals(head.salesAppStatus())) {
            return result(head, remark, true, 0);
        }
        requireControlledReceipt(head);
        if (!"PENDING".equals(head.status())) {
            throw new IllegalArgumentException("收款单已审核或已入账，不能撤销");
        }
        if (!CANCELLABLE.contains(head.salesAppStatus())) {
            if (SalesAppReceiptConfirmationService.HANDOVER_PENDING.equals(head.salesAppStatus())) {
                throw new IllegalArgumentException("现金收款已交账待财务确认，须先由财务驳回交账后才能撤销");
            }
            throw new IllegalArgumentException("收款单当前状态不可撤销");
        }
        // 未完成资金/核销：无资金流水、无核销记录、核销金额为 0
        if (head.verifiedAmount() != null && head.verifiedAmount().signum() > 0) {
            throw new IllegalArgumentException("收款单已核销金额不为 0，不能撤销");
        }
        if (countFundLedger(head.receiptNo()) > 0) {
            throw new IllegalArgumentException("收款单已产生资金流水，不能撤销");
        }
        if (countReconcile(head.receiptNo()) > 0) {
            throw new IllegalArgumentException("收款单已有核销记录，不能撤销");
        }

        // 同事务：置已撤销并只释放本收款单持有的应收结算锁
        int updated = jdbc.update("UPDATE fin_receipt_bill SET status='CANCELLED',sales_app_status='VOID',"
                        + "cancel_reason=? WHERE receipt_id=? AND status='PENDING'",
                remark, head.receiptId());
        if (updated != 1) throw new IllegalArgumentException("收款单状态已变化，请刷新后重试");
        int unlocked = settlementLocks.unlockReceipt(head.receiptNo());
        opLog.log(OperationModule.FIN_RECEIPT, OperationAction.CANCEL, KeyFields.BIZ_FIN_RECEIPT,
                head.receiptId(), head.receiptNo(), "业务员端收款撤销（原因：" + remark
                        + "），释放应收结算锁 " + unlocked + " 笔");
        return result(head, remark, false, unlocked);
    }

    private static void requireControlledReceipt(ReceiptHead head) {
        if (!SalesAppReceiptService.SOURCE.equals(head.businessSource())
                || !"SETTLE".equals(head.receiptType()) || !"CUSTOMER".equals(head.counterpartyType())) {
            throw new IllegalArgumentException("该收款单不属于业务员应收结算收款，不能撤销");
        }
    }

    private int countFundLedger(String receiptNo) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM fin_fund_ledger WHERE source_bill=?",
                Integer.class, receiptNo);
        return count == null ? 0 : count;
    }

    private int countReconcile(String receiptNo) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM fin_reconcile_record WHERE receipt_no=?",
                Integer.class, receiptNo);
        return count == null ? 0 : count;
    }

    private static Map<String, Object> result(ReceiptHead head, String reason,
                                              boolean alreadyCancelled, int unlocked) {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("receiptId", head.receiptId());
        row.put("receiptNo", head.receiptNo());
        row.put("customerCode", head.customerCode());
        row.put("customerName", head.customerName());
        row.put("fundAccountName", head.fundAccountName());
        row.put("paymentMethod", head.paymentMethod());
        row.put("paymentMethodText", SalesAppReceiptService.paymentMethodText(head.paymentMethod()));
        row.put("amount", head.totalAmount());
        row.put("status", "CANCELLED");
        row.put("statusText", "已作废");
        row.put("salesAppStatus", "VOID");
        row.put("cancelReason", reason);
        row.put("unlockedCount", unlocked);
        row.put("alreadyCancelled", alreadyCancelled);
        return row;
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private record ReceiptHead(String receiptId, String receiptNo, String status, String salesAppStatus,
                               String paymentMethod, String receiptType, String businessSource,
                               String counterpartyType, String customerCode, String customerName,
                               String fundAccountName, BigDecimal totalAmount, BigDecimal verifiedAmount) {}
}
