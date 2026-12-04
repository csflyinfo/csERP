package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import com.erp.finance.ArSettlementLockService;
import com.erp.finance.account.AdvanceWriteoffService;
import com.erp.finance.account.CustomerAccountService;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.system.KeyFields;
import com.erp.system.OperationAction;
import com.erp.system.OperationModule;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.sql.Date;
import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;

/**
 * SALES_APP 受控财务确认：严格按登记分配快照核销，绝不查询快照外应收或 FIFO 兜底。
 * 非现金走 PENDING_CONFIRM；现金只能由无差异的业务员交账单进入。
 */
@Service
public class SalesAppReceiptConfirmationService {

    public static final String RECONCILED = "RECONCILED";
    public static final String HANDOVER_PENDING = "PENDING_HANDOVER_CONFIRM";

    private final JdbcTemplate jdbc;
    private final CustomerAccountService customerAccounts;
    private final AdvanceWriteoffService advanceWriteoffs;
    private final ArSettlementLockService settlementLocks;
    private final BizDayCloseGuard dayCloseGuard;
    private final SalesAppFundPostingService funds;
    private final OperationLogService opLog;
    private final SalesAppNotificationService notifications;

    public SalesAppReceiptConfirmationService(JdbcTemplate jdbc,
                                               CustomerAccountService customerAccounts,
                                               AdvanceWriteoffService advanceWriteoffs,
                                               ArSettlementLockService settlementLocks,
                                               BizDayCloseGuard dayCloseGuard,
                                               SalesAppFundPostingService funds,
                                               OperationLogService opLog,
                                               SalesAppNotificationService notifications) {
        this.jdbc = jdbc;
        this.customerAccounts = customerAccounts;
        this.advanceWriteoffs = advanceWriteoffs;
        this.settlementLocks = settlementLocks;
        this.dayCloseGuard = dayCloseGuard;
        this.funds = funds;
        this.opLog = opLog;
        this.notifications = notifications;
    }

    /** PC 非现金到账确认；现金即使已登记也必须先走交账。 */
    @Transactional
    public Map<String, Object> confirmNonCash(String receiptNo) {
        ReceiptHead head = lockReceipt(receiptNo);
        if (isReconciled(head)) return result(head, true);
        requirePendingHead(head);
        if ("CASH".equals(head.paymentMethod())) {
            throw new IllegalArgumentException("现金收款必须先由业务员交账，不能直接确认到账");
        }
        if (!SalesAppReceiptService.PENDING_CONFIRM.equals(head.salesAppStatus())) {
            throw new IllegalArgumentException("当前收款单不处于待到账确认状态");
        }
        Map<String, Object> confirmed = doConfirm(head, operator());
        // 非现金到账确认 → 通知登记收款单的业务员（提交后才发；已确认单重复确认提前返回）
        // 现金收款不在此通知：现金终态由交账确认（HANDOVER 消息）覆盖，避免一单双通知
        notifications.notifyAfterCommit(employeeIdOf(head.salesmanCode()),
                "RECEIPT", "收款已确认到账",
                "收款单 " + head.receiptNo() + " 已确认到账 "
                        + head.totalAmount().stripTrailingZeros().toPlainString() + " 元",
                "RECEIPT", head.receiptNo());
        return confirmed;
    }

    /** 仅供 SalesHandoverService 在同一事务中调用；交账单与收款头双重校验。 */
    @Transactional
    public Map<String, Object> confirmCashFromHandover(String receiptNo, String handoverNo) {
        ReceiptHead head = lockReceipt(receiptNo);
        if (isReconciled(head)) return result(head, true);
        requirePendingHead(head);
        if (!"CASH".equals(head.paymentMethod()) || !HANDOVER_PENDING.equals(head.salesAppStatus())
                || !Objects.equals(handoverNo, head.handoverNo())) {
            throw new IllegalArgumentException("现金收款单不属于当前待确认交账单");
        }
        List<HandoverGuard> handovers = jdbc.query("SELECT status,difference_amount FROM sales_handover "
                        + "WHERE handover_no=?", (rs, rowNum) -> new HandoverGuard(
                rs.getString("status"), rs.getBigDecimal("difference_amount")), handoverNo);
        if (handovers.isEmpty() || !"PENDING_CONFIRM".equals(handovers.get(0).status())) {
            throw new IllegalArgumentException("交账单不存在或当前状态不可确认");
        }
        if (handovers.get(0).differenceAmount().compareTo(BigDecimal.ZERO) != 0) {
            throw new IllegalArgumentException("交账实缴与应交存在差异，不能自动核销");
        }
        return doConfirm(head, operator());
    }

    private Map<String, Object> doConfirm(ReceiptHead head, String operator) {
        LocalDate postDate = head.receiptDate();
        if (postDate == null) throw new IllegalArgumentException("收款单缺少记账日期，不能确认");
        dayCloseGuard.assertWritable(postDate, "业务员收款单", head.receiptNo());
        List<Allocation> allocations = jdbc.query("SELECT allocation_id,ar_id,ar_no,source_bill,"
                        + "allocated_amount FROM sales_receipt_ar_allocation "
                        + "WHERE receipt_id=? AND receipt_no=? ORDER BY sort_order",
                (rs, rowNum) -> new Allocation(rs.getString("allocation_id"), rs.getString("ar_id"),
                        rs.getString("ar_no"), rs.getString("source_bill"),
                        rs.getBigDecimal("allocated_amount")), head.receiptId(), head.receiptNo());
        if (allocations.isEmpty()) throw new IllegalArgumentException("收款单缺少应收分配快照，不能确认");
        Set<String> uniqueAr = new LinkedHashSet<>();
        BigDecimal allocationTotal = BigDecimal.ZERO;
        for (Allocation allocation : allocations) {
            if (!uniqueAr.add(allocation.arNo()) || allocation.amount() == null
                    || allocation.amount().signum() <= 0) {
                throw new IllegalArgumentException("收款分配快照存在重复应收或非法金额");
            }
            allocationTotal = allocationTotal.add(allocation.amount());
        }
        if (head.totalAmount() == null || head.totalAmount().signum() <= 0
                || allocationTotal.compareTo(head.totalAmount()) != 0) {
            throw new IllegalArgumentException("收款分配金额合计与收款单金额不一致");
        }

        // 同客户确认串行化，同时保护客户账户余额与旧往来台账。
        customerAccounts.ensureAccount(head.customerCode());
        customerAccounts.lockAccount(head.customerCode());
        List<CustomerAccountService.ArCashLine> cashLines = new ArrayList<>();
        Set<String> touchedSources = new LinkedHashSet<>();
        for (Allocation allocation : allocations) {
            ArRow ar = lockAr(allocation.arNo());
            if (!Objects.equals(ar.arId(), allocation.arId())
                    || !Objects.equals(ar.sourceBill(), allocation.sourceBill())
                    || !(Objects.equals(ar.customer(), head.customerCode())
                    || Objects.equals(ar.customer(), head.customerName()))) {
                throw new IllegalArgumentException("应收单 " + allocation.arNo() + " 与登记快照不一致，不能核销");
            }
            if (!ArSettlementLockService.SETTLING.equals(ar.settleStatus())
                    || !Objects.equals(head.receiptNo(), ar.settlingReceiptNo())) {
                throw new IllegalArgumentException("应收单 " + allocation.arNo()
                        + " 的结算锁不属于当前收款单，不能确认");
            }
            BigDecimal amount = allocation.amount();
            if (ar.unreceivedAmount() == null || ar.unreceivedAmount().compareTo(amount) < 0) {
                throw new IllegalArgumentException("应收单 " + allocation.arNo() + " 当前未收余额不足，不能按原分配合额核销");
            }
            BigDecimal received = nz(ar.receivedAmount()).add(amount);
            BigDecimal unreceived = ar.unreceivedAmount().subtract(amount);
            String status = unreceived.signum() == 0 ? "VERIFIED" : "UNVERIFIED";
            int updated = jdbc.update("UPDATE fin_ar SET received_amount=?,unreceived_amount=?,status=? "
                            + "WHERE ar_no=? AND settle_status='SETTLING' AND settling_receipt_no=? "
                            + "AND unreceived_amount>=?", received, unreceived, status,
                    allocation.arNo(), head.receiptNo(), amount);
            if (updated != 1) throw new IllegalArgumentException("应收单 " + allocation.arNo() + " 核销失败，请重试");
            String recordId = writeReconcileRecord(head, allocation, ar, postDate);
            cashLines.add(new CustomerAccountService.ArCashLine(recordId, allocation.arNo(),
                    allocation.sourceBill(), amount, head.receiptNo()));
            if (allocation.sourceBill() != null && !allocation.sourceBill().isBlank()) {
                touchedSources.add(allocation.sourceBill());
            }
        }

        customerAccounts.postArCashSettle(postDate, head.customerCode(), head.customerName(), cashLines);
        touchedSources.forEach(advanceWriteoffs::refreshReceiveStatus);
        funds.postIncome(head.fundAccountId(), head.totalAmount(), head.receiptNo(), postDate, operator);
        writeCounterpartyLedger(head, operator);
        int updated = jdbc.update("UPDATE fin_receipt_bill SET status='APPROVED',"
                        + "sales_app_status='RECONCILED',verified_amount=?,auditor_name=?,audit_time=? "
                        + "WHERE receipt_id=? AND status='PENDING'", head.totalAmount(), operator,
                Timestamp.valueOf(LocalDateTime.now()), head.receiptId());
        if (updated != 1) throw new IllegalArgumentException("收款单状态已变化，请刷新后重试");
        int unlocked = settlementLocks.unlockReceipt(head.receiptNo());
        if (unlocked != allocations.size()) {
            throw new IllegalArgumentException("应收结算锁释放数量异常，确认已回滚");
        }
        opLog.log(OperationModule.FIN_RECEIPT, OperationAction.AUDIT, KeyFields.BIZ_FIN_RECEIPT,
                head.receiptId(), head.receiptNo(), "业务员端收款财务确认，严格按分配快照核销 "
                        + head.totalAmount().toPlainString() + " 元");
        return result(head, false);
    }

    private ReceiptHead lockReceipt(String receiptNo) {
        if (receiptNo == null || receiptNo.isBlank()) throw new IllegalArgumentException("收款单号不能为空");
        List<ReceiptHead> rows = jdbc.query("SELECT receipt_id,receipt_no,status,sales_app_status,payment_method,"
                        + "receipt_type,business_source,counterparty_type,counterparty_code,counterparty_name,"
                        + "fund_account_id,fund_account,total_amount,receipt_date,summary,sales_handover_no,"
                        + "salesman_code "
                        + "FROM fin_receipt_bill WHERE receipt_no=? FOR UPDATE",
                (rs, rowNum) -> new ReceiptHead(rs.getString("receipt_id"), rs.getString("receipt_no"),
                        rs.getString("status"), rs.getString("sales_app_status"),
                        rs.getString("payment_method"), rs.getString("receipt_type"),
                        rs.getString("business_source"), rs.getString("counterparty_type"),
                        rs.getString("counterparty_code"), rs.getString("counterparty_name"),
                        rs.getString("fund_account_id"), rs.getString("fund_account"),
                        rs.getBigDecimal("total_amount"), toLocalDate(rs.getDate("receipt_date")),
                        rs.getString("summary"), rs.getString("sales_handover_no"),
                        rs.getString("salesman_code")), receiptNo.trim());
        if (rows.isEmpty()) throw new IllegalArgumentException("收款单不存在");
        return rows.get(0);
    }

    private static void requirePendingHead(ReceiptHead head) {
        if (!SalesAppReceiptService.SOURCE.equals(head.businessSource())
                || !"SETTLE".equals(head.receiptType()) || !"CUSTOMER".equals(head.counterpartyType())) {
            throw new IllegalArgumentException("该收款单不属于业务员应收结算确认范围");
        }
        if (!"PENDING".equals(head.status())) {
            throw new IllegalArgumentException("收款单当前财务状态不可确认");
        }
    }

    private ArRow lockAr(String arNo) {
        List<ArRow> rows = jdbc.query("SELECT ar_id,ar_no,source_bill,customer,received_amount,"
                        + "unreceived_amount,due_date,settle_status,settling_receipt_no "
                        + "FROM fin_ar WHERE ar_no=? FOR UPDATE",
                (rs, rowNum) -> new ArRow(rs.getString("ar_id"), rs.getString("ar_no"),
                        rs.getString("source_bill"), rs.getString("customer"),
                        rs.getBigDecimal("received_amount"), rs.getBigDecimal("unreceived_amount"),
                        toLocalDate(rs.getDate("due_date")), rs.getString("settle_status"),
                        rs.getString("settling_receipt_no")), arNo);
        if (rows.isEmpty()) throw new IllegalArgumentException("应收单 " + arNo + " 不存在，不能核销");
        return rows.get(0);
    }

    private String writeReconcileRecord(ReceiptHead head, Allocation allocation, ArRow ar, LocalDate postDate) {
        String recordId = id("RR");
        jdbc.update("INSERT INTO fin_reconcile_record(record_id,receipt_no,receipt_date,business_no,"
                        + "business_type,business_date,counterparty_type,counterparty_code,counterparty_name,"
                        + "reconcile_amount,receipt_remark,business_remark,ar_no,source_bill) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?,?,'',?,?)", recordId, head.receiptNo(),
                Date.valueOf(postDate), allocation.arNo(), "SALES_RECEIPT",
                ar.dueDate() == null ? null : Date.valueOf(ar.dueDate()), head.counterpartyType(),
                head.customerCode(), head.customerName(), allocation.amount(), head.summary(),
                allocation.arNo(), allocation.sourceBill());
        return recordId;
    }

    private void writeCounterpartyLedger(ReceiptHead head, String operator) {
        BigDecimal previous = jdbc.query("SELECT balance_after FROM fin_counterparty_ledger "
                        + "WHERE counterparty_type=? AND counterparty_code=? "
                        + "ORDER BY occurred_at DESC,ledger_id DESC LIMIT 1",
                rs -> rs.next() ? rs.getBigDecimal(1) : null, head.counterpartyType(), head.customerCode());
        BigDecimal after = nz(previous).add(head.totalAmount());
        jdbc.update("INSERT INTO fin_counterparty_ledger(ledger_id,counterparty_type,counterparty_code,"
                        + "counterparty_name,direction,amount,source_bill_no,business_type,balance_after,"
                        + "occurred_at,remark) VALUES(?,?,?,?,'IN',?,?,'RECEIPT',?,CURRENT_TIMESTAMP,?)",
                id("CL"), head.counterpartyType(), head.customerCode(), head.customerName(), head.totalAmount(),
                head.receiptNo(), after, "业务员端财务确认·" + operator);
    }

    private static Map<String, Object> result(ReceiptHead head, boolean alreadyConfirmed) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("receiptId", head.receiptId());
        result.put("receiptNo", head.receiptNo());
        result.put("status", "APPROVED");
        result.put("salesAppStatus", RECONCILED);
        result.put("verifiedAmount", head.totalAmount());
        result.put("alreadyConfirmed", alreadyConfirmed);
        return result;
    }

    private static boolean isReconciled(ReceiptHead head) {
        if ("APPROVED".equals(head.status()) && RECONCILED.equals(head.salesAppStatus())) return true;
        if ("APPROVED".equals(head.status()) || RECONCILED.equals(head.salesAppStatus())) {
            throw new IllegalArgumentException("收款单财务状态与业务员状态不一致，请先核查");
        }
        return false;
    }

    private static String operator() {
        CurrentUser.Principal principal = CurrentUser.get();
        if (principal == null) return "管理员";
        if (principal.displayName() != null && !principal.displayName().isBlank()) return principal.displayName();
        return principal.username() == null || principal.username().isBlank() ? "管理员" : principal.username();
    }

    private static BigDecimal nz(BigDecimal value) {
        return value == null ? BigDecimal.ZERO : value;
    }

    private static LocalDate toLocalDate(Date value) {
        return value == null ? null : value.toLocalDate();
    }

    private static String id(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 32 - prefix.length()).toUpperCase(Locale.ROOT);
    }

    private record ReceiptHead(String receiptId, String receiptNo, String status, String salesAppStatus,
                               String paymentMethod, String receiptType, String businessSource,
                               String counterpartyType, String customerCode, String customerName,
                               String fundAccountId, String fundAccountName, BigDecimal totalAmount,
                               LocalDate receiptDate, String summary, String handoverNo, String salesmanCode) {}

    /** 业务员编号 → 员工 ID（收款单归属业务员的通知收件人）；无档案/无编号返回 null 静默跳过。 */
    private String employeeIdOf(String salesmanCode) {
        if (salesmanCode == null || salesmanCode.isBlank()) return null;
        List<String> rows = jdbc.queryForList(
                "SELECT employee_id FROM base_employee WHERE employee_code = ? AND status = 'NORMAL'",
                String.class, salesmanCode);
        return rows.isEmpty() ? null : rows.get(0);
    }

    private record Allocation(String allocationId, String arId, String arNo, String sourceBill,
                              BigDecimal amount) {}

    private record ArRow(String arId, String arNo, String sourceBill, String customer,
                         BigDecimal receivedAmount, BigDecimal unreceivedAmount, LocalDate dueDate,
                         String settleStatus, String settlingReceiptNo) {}

    private record HandoverGuard(String status, BigDecimal differenceAmount) {}
}
