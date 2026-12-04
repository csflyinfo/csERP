package com.erp.finance;

import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.sales.app.SalesAppReceiptConfirmationService;
import com.erp.sales.app.SalesAppReceiptService;
import com.erp.system.KeyFields;
import com.erp.system.OperationAction;
import com.erp.system.OperationModule;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowCallbackHandler;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/**
 * 应收结算锁双向巡检（docs 管理通APP-业务员端一期产品方案-V2.1.md §5.6「一致性兜底」）。
 *
 * <p>两个方向：
 * <ul>
 *   <li><b>锁侧异常（a）</b>：{@code fin_ar.settle_status='SETTLING'} 但锁主收款单缺失、
 *       非 SALES_APP、已审核/已撤销、非有效待处理状态、应收已关闭，或锁主分配快照未包含本应收；</li>
 *   <li><b>收款侧异常（b）</b>：有效待处理的 SALES_APP 收款分配了应收，但该应收未由本收款单
 *       SETTLING 锁定（未锁定 / 被其他收款占用 / 应收不存在）。</li>
 * </ul>
 * 正常数据不误报：PENDING_HANDOVER_CONFIRM 属于有效待处理，绝不当作「无待审」；
 * 后台/TMS 收款单从不产生 SETTLING 锁，若出现即视为异常。
 *
 * <p>强制解锁：独立权限 + 原因必填 + 逐笔 {@code FOR UPDATE} 复核；锁主仍是有效待处理的
 * SALES_APP 收款单时拒绝（必须先撤销该收款或走正常确认），绝不提供一键绕开；
 * 每次解锁写审计表（前后快照/原因/操作人）并记操作日志，重复执行安全。
 */
@Service
public class ArSettlementInspectionService {

    public static final String MODULE = "fin.sales_lock";

    // ---- 锁侧异常类型（a）----
    /** 结算锁缺少来源收款单号。 */
    public static final String LOCK_RECEIPT_NO_EMPTY = "LOCK_RECEIPT_NO_EMPTY";
    /** 锁主收款单不存在。 */
    public static final String LOCK_RECEIPT_NOT_FOUND = "LOCK_RECEIPT_NOT_FOUND";
    /** 锁主收款单非业务员端来源。 */
    public static final String LOCK_RECEIPT_NOT_SALES_APP = "LOCK_RECEIPT_NOT_SALES_APP";
    /** 锁主收款单已审核/已撤销（财务状态非 PENDING）。 */
    public static final String LOCK_RECEIPT_AUDITED = "LOCK_RECEIPT_AUDITED";
    /** 锁主收款单财务状态 PENDING 但业务员状态不在有效待处理集合。 */
    public static final String LOCK_RECEIPT_NOT_PENDING = "LOCK_RECEIPT_NOT_PENDING";
    /** 应收自身已核销/已作废但仍带结算锁。 */
    public static final String LOCK_AR_CLOSED = "LOCK_AR_CLOSED";
    /** 锁主收款单的分配快照未包含本应收。 */
    public static final String LOCK_ALLOCATION_MISMATCH = "LOCK_ALLOCATION_MISMATCH";

    // ---- 收款侧异常类型（b）----
    /** 分配快照引用的应收不存在。 */
    public static final String ALLOC_AR_MISSING = "ALLOC_AR_MISSING";
    /** 分配应收未由本收款单 SETTLING 锁定。 */
    public static final String ALLOC_LOCK_MISSING = "ALLOC_LOCK_MISSING";
    /** 分配应收被其他收款单占用。 */
    public static final String ALLOC_LOCK_TAKEN = "ALLOC_LOCK_TAKEN";

    /** 有效待处理的业务员收款状态；PENDING_HANDOVER_CONFIRM 视为有待审，不是异常。 */
    private static final Set<String> VALID_PENDING = Set.of(
            SalesAppReceiptService.PENDING_HANDOVER,
            SalesAppReceiptConfirmationService.HANDOVER_PENDING,
            SalesAppReceiptService.PENDING_CONFIRM);

    /** 锁侧异常中锁主失效、允许强制解锁的类型；其余（锁主仍有效）必须走撤销/正常确认。 */
    private static final Set<String> UNLOCKABLE_TYPES = Set.of(
            LOCK_RECEIPT_NO_EMPTY, LOCK_RECEIPT_NOT_FOUND, LOCK_RECEIPT_NOT_SALES_APP,
            LOCK_RECEIPT_AUDITED, LOCK_RECEIPT_NOT_PENDING);

    private static final Map<String, String> MASK_KEYS = Map.of(
            "amount", "VIEW_FUND_FLOW", "unreceivedAmount", "VIEW_AR_BALANCE");

    private final JdbcTemplate jdbc;
    private final FieldMasker fieldMasker;
    private final OperationLogService opLog;

    public ArSettlementInspectionService(JdbcTemplate jdbc, FieldMasker fieldMasker,
                                         OperationLogService opLog) {
        this.jdbc = jdbc;
        this.fieldMasker = fieldMasker;
        this.opLog = opLog;
    }

    // ============================ 巡检 ============================

    /** 双向巡检；body 可带 {type, keyword} 过滤（空则返回全部异常）。 */
    public Map<String, Object> inspect(Map<String, Object> body) {
        List<Map<String, Object>> anomalies = new ArrayList<>();
        inspectLockSide(anomalies);
        inspectReceiptSide(anomalies);
        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("total", anomalies.size());
        Map<String, Long> byType = new LinkedHashMap<>();
        for (Map<String, Object> row : anomalies) {
            byType.merge(String.valueOf(row.get("type")), 1L, Long::sum);
        }
        summary.put("byType", byType);
        fieldMasker.mask(anomalies, MASK_KEYS);

        String type = text(body == null ? null : body.get("type")).toUpperCase(Locale.ROOT);
        String keyword = text(body == null ? null : body.get("keyword")).toLowerCase(Locale.ROOT);
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : anomalies) {
            if (!type.isEmpty() && !type.equals("ALL") && !type.equals(String.valueOf(row.get("type")))) continue;
            if (!keyword.isEmpty()) {
                String hay = (text(row.get("arNo")) + " " + text(row.get("receiptNo"))
                        + " " + text(row.get("customerName")) + " " + text(row.get("salesmanName"))).toLowerCase(Locale.ROOT);
                if (!hay.contains(keyword)) continue;
            }
            records.add(row);
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("records", records);
        result.put("summary", summary);
        result.put("scannedSettlingArs", scannedSettlingArs());
        result.put("scannedPendingReceipts", scannedPendingReceipts());
        return result;
    }

    /** 锁侧（a）：所有 SETTLING 应收逐笔复核锁主收款单与分配快照。 */
    private void inspectLockSide(List<Map<String, Object>> out) {
        jdbc.query("SELECT a.ar_no,a.settle_status,a.settling_receipt_no,a.source_bill,a.customer,"
                        + "a.salesman,a.salesman_code,a.status AS ar_status,a.unreceived_amount,"
                        + "r.receipt_no AS owner_receipt_no,r.status AS owner_status,"
                        + "r.sales_app_status AS owner_app_status,r.business_source AS owner_source,"
                        + "r.counterparty_code,r.counterparty_name,r.salesman AS owner_salesman,"
                        + "r.salesman_code AS owner_salesman_code,r.warehouse_id,r.warehouse_name,"
                        + "r.total_amount,r.payment_method "
                        + "FROM fin_ar a LEFT JOIN fin_receipt_bill r ON r.receipt_no=a.settling_receipt_no "
                        + "WHERE a.settle_status='SETTLING' ORDER BY a.ar_no",
                (RowCallbackHandler) rs -> collect(rs, out));
    }

    private void collect(ResultSet rs, List<Map<String, Object>> out) throws SQLException {
        String arNo = rs.getString("ar_no");
        String ownerNo = rs.getString("settling_receipt_no");
        String ownerReceipt = rs.getString("owner_receipt_no");
        String ownerSource = rs.getString("owner_source");
        String ownerStatus = rs.getString("owner_status");
        String ownerAppStatus = rs.getString("owner_app_status");
        String arStatus = rs.getString("ar_status");
        BigDecimal unreceived = rs.getBigDecimal("unreceived_amount");

        String type;
        String description;
        String suggestion;
        String ownerForDisplay = ownerNo == null || ownerNo.isBlank() ? "无" : ownerNo;
        if (ownerNo == null || ownerNo.isBlank()) {
            type = LOCK_RECEIPT_NO_EMPTY;
            description = "应收单 " + arNo + " 标记结算中但缺少来源收款单号";
            suggestion = "核实后使用「强制解锁」释放（原因必填）";
        } else if (ownerReceipt == null) {
            type = LOCK_RECEIPT_NOT_FOUND;
            description = "应收单 " + arNo + " 被收款单 " + ownerNo + " 锁定，但该收款单不存在";
            suggestion = "核实后使用「强制解锁」释放（原因必填）";
        } else if (!SalesAppReceiptService.SOURCE.equals(ownerSource)) {
            type = LOCK_RECEIPT_NOT_SALES_APP;
            description = "应收单 " + arNo + " 的结算锁主收款单 " + ownerNo + " 非业务员端来源（"
                    + ownerSource + "）";
            suggestion = "核实后使用「强制解锁」释放（原因必填）";
        } else if (!"PENDING".equals(ownerStatus)) {
            type = LOCK_RECEIPT_AUDITED;
            description = "锁主收款单 " + ownerNo + " 已审核/已撤销（财务状态 " + ownerStatus + "），"
                    + "应收单 " + arNo + " 的结算锁未随流程释放";
            suggestion = "核实后使用「强制解锁」释放（原因必填）";
        } else if (!VALID_PENDING.contains(ownerAppStatus)) {
            type = LOCK_RECEIPT_NOT_PENDING;
            description = "锁主收款单 " + ownerNo + " 财务状态 PENDING 但业务员状态「"
                    + (ownerAppStatus == null ? "空" : ownerAppStatus) + "」不在有效待处理集合";
            suggestion = "核实后使用「强制解锁」释放（原因必填）";
        } else if ("VERIFIED".equals(arStatus) || "CANCELLED".equals(arStatus)
                || (unreceived != null && unreceived.signum() <= 0)) {
            type = LOCK_AR_CLOSED;
            description = "应收单 " + arNo + " 已核销/已作废（状态 " + arStatus
                    + "，未收 " + (unreceived == null ? "0" : unreceived.toPlainString())
                    + "）但仍带结算锁";
            suggestion = "锁主收款单 " + ownerNo + " 仍是有效待处理，请先由业务员撤销该收款或走正常确认";
        } else if (!hasAllocation(ownerNo, arNo)) {
            type = LOCK_ALLOCATION_MISMATCH;
            description = "锁主收款单 " + ownerNo + " 的分配快照未包含应收单 " + arNo
                    + "，锁主与分配快照不一致";
            suggestion = "锁主收款单 " + ownerNo + " 仍是有效待处理，请先由业务员撤销该收款或走正常确认";
        } else {
            return; // 正常：有效待处理锁主 + 快照一致 + 应收开放
        }
        out.add(lockRow(type, description, suggestion, arNo, ownerForDisplay, rs));
    }

    /** 收款侧（b）：有效待处理收款逐笔核对分配应收是否由本收款单锁定。 */
    private void inspectReceiptSide(List<Map<String, Object>> out) {
        jdbc.query("SELECT r.receipt_no,r.status AS receipt_status,r.sales_app_status AS app_status,"
                        + "r.counterparty_code,r.counterparty_name,r.salesman,r.salesman_code,"
                        + "r.warehouse_id,r.warehouse_name,r.payment_method,"
                        + "a.ar_no,a.allocated_amount,a.source_bill "
                        + "FROM sales_receipt_ar_allocation a "
                        + "JOIN fin_receipt_bill r ON r.receipt_id=a.receipt_id "
                        + "WHERE r.business_source='SALES_APP' AND r.status='PENDING' "
                        + "AND r.sales_app_status IN ('PENDING_HANDOVER','PENDING_HANDOVER_CONFIRM',"
                        + "'PENDING_CONFIRM') ORDER BY r.receipt_no,a.sort_order",
                (RowCallbackHandler) rs -> {
                    String receiptNo = rs.getString("receipt_no");
                    String arNo = rs.getString("ar_no");
                    List<LockState> arRows = jdbc.query(
                            "SELECT settle_status,settling_receipt_no FROM fin_ar WHERE ar_no=?",
                            (rs2, rowNum) -> new LockState(rs2.getString("settle_status"),
                                    rs2.getString("settling_receipt_no")), arNo);
                    String type;
                    String description;
                    String suggestion;
                    if (arRows.isEmpty()) {
                        type = ALLOC_AR_MISSING;
                        description = "收款单 " + receiptNo + " 分配快照引用的应收单 " + arNo + " 不存在";
                        suggestion = "登记数据异常：核实后请业务员撤销该收款并重新登记";
                    } else {
                        LockState state = arRows.get(0);
                        if (!ArSettlementLockService.SETTLING.equals(state.status())) {
                            type = ALLOC_LOCK_MISSING;
                            description = "收款单 " + receiptNo + " 分配的应收单 " + arNo
                                    + " 当前未处于结算中（" + (state.status() == null ? "空" : state.status())
                                    + "），未由本收款单锁定";
                            suggestion = "请先核实应收实际状态；若确认应收未锁，请业务员撤销该收款后重新登记";
                        } else if (!java.util.Objects.equals(receiptNo, state.receiptNo())) {
                            type = ALLOC_LOCK_TAKEN;
                            description = "收款单 " + receiptNo + " 分配的应收单 " + arNo + " 被收款单 "
                                    + (state.receiptNo() == null ? "未知" : state.receiptNo()) + " 占用";
                            suggestion = "请先核实占用收款单的真实状态；争议锁主不得静默修改，核实后按锁侧异常处理";
                        } else {
                            return; // 正常：应收由本收款单持有
                        }
                    }
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("type", type);
                    row.put("typeText", typeText(type));
                    row.put("arNo", arNo);
                    row.put("receiptNo", receiptNo);
                    row.put("sourceBill", rs.getString("source_bill"));
                    row.put("customerCode", rs.getString("counterparty_code"));
                    row.put("customerName", rs.getString("counterparty_name"));
                    row.put("salesmanCode", rs.getString("salesman_code"));
                    row.put("salesmanName", rs.getString("salesman"));
                    row.put("warehouseId", rs.getString("warehouse_id"));
                    row.put("warehouseName", rs.getString("warehouse_name"));
                    row.put("paymentMethod", rs.getString("payment_method"));
                    row.put("amount", rs.getBigDecimal("allocated_amount"));
                    row.put("description", description);
                    row.put("suggestion", suggestion);
                    row.put("unlockable", false);
                    out.add(row);
                });
    }

    private Map<String, Object> lockRow(String type, String description, String suggestion,
                                        String arNo, String receiptNo, ResultSet rs) throws SQLException {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("type", type);
        row.put("typeText", typeText(type));
        row.put("arNo", arNo);
        row.put("receiptNo", receiptNo);
        row.put("sourceBill", rs.getString("source_bill"));
        row.put("customerCode", rs.getString("counterparty_code"));
        row.put("customerName", rs.getString("counterparty_name"));
        row.put("salesmanCode", rs.getString("salesman_code"));
        row.put("salesmanName", rs.getString("salesman"));
        row.put("warehouseId", rs.getString("warehouse_id"));
        row.put("warehouseName", rs.getString("warehouse_name"));
        row.put("paymentMethod", rs.getString("payment_method"));
        row.put("unreceivedAmount", rs.getBigDecimal("unreceived_amount"));
        row.put("description", description);
        row.put("suggestion", suggestion);
        row.put("unlockable", UNLOCKABLE_TYPES.contains(type));
        return row;
    }

    private boolean hasAllocation(String receiptNo, String arNo) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM sales_receipt_ar_allocation "
                + "WHERE receipt_no=? AND ar_no=?", Integer.class, receiptNo, arNo);
        return count != null && count > 0;
    }

    private long scannedSettlingArs() {
        Integer count = jdbc.queryForObject(
                "SELECT COUNT(*) FROM fin_ar WHERE settle_status='SETTLING'", Integer.class);
        return count == null ? 0 : count;
    }

    private long scannedPendingReceipts() {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM fin_receipt_bill "
                + "WHERE business_source='SALES_APP' AND status='PENDING' AND sales_app_status IN "
                + "('PENDING_HANDOVER','PENDING_HANDOVER_CONFIRM','PENDING_CONFIRM')", Integer.class);
        return count == null ? 0 : count;
    }

    // ============================ 强制解锁 ============================

    /**
     * 强制解锁：原因必填；逐笔 FOR UPDATE 复核后仅释放确属异常、锁主已失效的结算锁。
     * 锁主仍是有效待处理的 SALES_APP 收款单时整批拒绝，必须先撤销该收款或走正常确认。
     */
    @Transactional
    public Map<String, Object> forceUnlock(List<String> arNos, String reason) {
        String remark = text(reason);
        if (remark.isEmpty()) throw new IllegalArgumentException("请填写解锁原因");
        if (remark.length() > 500) throw new IllegalArgumentException("解锁原因不能超过 500 字");
        List<String> targets = normalizeArNos(arNos);
        CurrentUser.Principal principal = CurrentUser.get();
        String operatorName = operatorName(principal);
        // 阶段一：全批预检（只读）。任一项锁主仍是有效待处理立即整批拒绝，
        // 不产生任何变更与操作日志——避免回滚后留下「已解锁」的误导日志（opLog 独立事务不随回滚）。
        Map<String, LockState> settling = new LinkedHashMap<>();
        List<Map<String, Object>> alreadyNormal = new ArrayList<>();
        for (String arNo : targets) {
            List<LockState> rows = jdbc.query("SELECT settle_status,settling_receipt_no "
                            + "FROM fin_ar WHERE ar_no=? FOR UPDATE",
                    (rs, rowNum) -> new LockState(rs.getString("settle_status"),
                            rs.getString("settling_receipt_no")), arNo);
            if (rows.isEmpty()) throw new IllegalArgumentException("应收单 " + arNo + " 不存在，无法解锁");
            LockState state = rows.get(0);
            if (!ArSettlementLockService.SETTLING.equals(state.status())) {
                alreadyNormal.add(lockSnapshot(arNo, state, state.status() == null ? "空" : state.status()));
                continue;
            }
            String ownerNo = state.receiptNo();
            String ownerState = ownerNo == null || ownerNo.isBlank() ? null : ownerStatus(ownerNo);
            if (ownerState != null && isValidPendingSalesApp(ownerState)) {
                throw new IllegalArgumentException("应收单 " + arNo + " 的结算锁由有效待处理收款单 "
                        + ownerNo + " 持有，请先由业务员撤销该收款或走正常确认流程，不能强制解锁");
            }
            settling.put(arNo, state);
        }
        // 阶段二：逐笔执行解锁 + 审计 + 日志（预检已全批通过；行锁未释放前状态再变由条件更新兜底拒绝）
        List<Map<String, Object>> unlocked = new ArrayList<>();
        for (Map.Entry<String, LockState> entry : settling.entrySet()) {
            String arNo = entry.getKey();
            LockState state = entry.getValue();
            String ownerNo = state.receiptNo();
            int updated = jdbc.update("UPDATE fin_ar SET settle_status='NORMAL',settling_receipt_no=NULL "
                    + "WHERE ar_no=? AND settle_status='SETTLING'", arNo);
            if (updated != 1) throw new IllegalArgumentException("应收单 " + arNo + " 结算锁状态已变化，请刷新后重试");
            jdbc.update("INSERT INTO sales_ar_lock_unlock_audit(audit_id,ar_no,receipt_no,"
                            + "before_settle_status,before_settling_receipt_no,after_settle_status,"
                            + "after_settling_receipt_no,reason,operator_id,operator_name) "
                            + "VALUES(?,?,?,?,?,?,?,?,?,?)", id("ULA"), arNo, ownerNo, "SETTLING", ownerNo,
                    "NORMAL", null, remark, principal == null ? null : principal.userId(), operatorName);
            opLog.log(OperationModule.FIN_RECEIPT, OperationAction.UNLOCK, arNo,
                    "强制解锁应收结算锁（原锁主收款单 " + (ownerNo == null || ownerNo.isBlank() ? "无" : ownerNo)
                            + "），原因：" + remark);
            unlocked.add(lockSnapshot(arNo, state, "NORMAL"));
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("unlocked", unlocked);
        result.put("alreadyNormal", alreadyNormal);
        result.put("unlockedCount", unlocked.size());
        result.put("alreadyNormalCount", alreadyNormal.size());
        return result;
    }

    private String ownerStatus(String receiptNo) {
        List<Map<String, Object>> rows = jdbc.query("SELECT status,sales_app_status,business_source "
                        + "FROM fin_receipt_bill WHERE receipt_no=?", (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("status", rs.getString("status"));
                    row.put("salesAppStatus", rs.getString("sales_app_status"));
                    row.put("businessSource", rs.getString("business_source"));
                    return row;
                }, receiptNo);
        if (rows.isEmpty()) return null;
        Map<String, Object> row = rows.get(0);
        return String.valueOf(row.get("businessSource")) + "|" + String.valueOf(row.get("status"))
                + "|" + String.valueOf(row.get("salesAppStatus"));
    }

    private static boolean isValidPendingSalesApp(String ownerState) {
        String[] parts = ownerState.split("\\|");
        if (parts.length != 3) return false;
        return SalesAppReceiptService.SOURCE.equals(parts[0]) && "PENDING".equals(parts[1])
                && VALID_PENDING.contains(parts[2]);
    }

    private static Map<String, Object> lockSnapshot(String arNo, LockState state, String afterStatus) {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("arNo", arNo);
        row.put("beforeSettleStatus", state.status() == null ? "空" : state.status());
        row.put("beforeReceiptNo", state.receiptNo() == null || state.receiptNo().isBlank() ? "无" : state.receiptNo());
        row.put("afterSettleStatus", afterStatus);
        row.put("afterReceiptNo", "无");
        return row;
    }

    private static List<String> normalizeArNos(List<String> raw) {
        if (raw == null || raw.isEmpty()) throw new IllegalArgumentException("请选择要解锁的应收单");
        if (raw.size() > 200) throw new IllegalArgumentException("单次最多解锁 200 笔应收");
        Set<String> unique = new LinkedHashSet<>();
        for (String value : raw) {
            String arNo = text(value);
            if (arNo.isEmpty()) throw new IllegalArgumentException("应收单号不能为空");
            if (arNo.length() > 50) throw new IllegalArgumentException("应收单号格式不正确");
            if (!unique.add(arNo)) throw new IllegalArgumentException("应收单 " + arNo + " 不能重复解锁");
        }
        return new ArrayList<>(unique);
    }

    static String typeText(String type) {
        return switch (type == null ? "" : type) {
            case LOCK_RECEIPT_NO_EMPTY -> "结算锁缺来源单号";
            case LOCK_RECEIPT_NOT_FOUND -> "锁主收款单不存在";
            case LOCK_RECEIPT_NOT_SALES_APP -> "锁主非业务员端";
            case LOCK_RECEIPT_AUDITED -> "锁主已审核/已撤销";
            case LOCK_RECEIPT_NOT_PENDING -> "锁主非有效待处理";
            case LOCK_AR_CLOSED -> "应收已关闭仍带锁";
            case LOCK_ALLOCATION_MISMATCH -> "锁主与分配快照不一致";
            case ALLOC_AR_MISSING -> "分配应收不存在";
            case ALLOC_LOCK_MISSING -> "应收未被本单锁定";
            case ALLOC_LOCK_TAKEN -> "应收被其他单占用";
            default -> type;
        };
    }

    private static String operatorName(CurrentUser.Principal principal) {
        if (principal == null) return "管理员";
        if (principal.displayName() != null && !principal.displayName().isBlank()) {
            return principal.displayName();
        }
        return principal.username() == null || principal.username().isBlank() ? "管理员" : principal.username();
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static String id(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 32 - prefix.length()).toUpperCase(Locale.ROOT);
    }

    private record LockState(String status, String receiptNo) {}
}
