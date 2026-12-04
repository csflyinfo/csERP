package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.CurrentUser;
import com.erp.common.util.BillNoGenerator;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.erp.system.OperationAction;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;

/** 业务员现金交账：独立单据、本人当前仓、原子占用、差异留痕及受控财务确认。 */
@Service
public class SalesHandoverService {

    public static final String PENDING_CONFIRM = "PENDING_CONFIRM";
    public static final String APPROVED = "APPROVED";
    public static final String REJECTED = "REJECTED";
    public static final String MODULE = "sales_app.handover";

    private static final Set<String> STATUSES = Set.of(PENDING_CONFIRM, APPROVED, REJECTED);

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final BillNoGenerator billNos;
    private final SalesAppReceiptConfirmationService confirmations;
    private final OperationLogService opLog;
    private final SalesAppNotificationService notifications;

    public SalesHandoverService(JdbcTemplate jdbc, SalesAppContext context, BillNoGenerator billNos,
                                SalesAppReceiptConfirmationService confirmations, OperationLogService opLog,
                                SalesAppNotificationService notifications) {
        this.jdbc = jdbc;
        this.context = context;
        this.billNos = billNos;
        this.confirmations = confirmations;
        this.opLog = opLog;
        this.notifications = notifications;
    }

    /** 屏 19 待交账现金收款；只含本人当前仓且未进入其他交账单的单据。 */
    public Map<String, Object> candidates() {
        SalesIdentity identity = context.requireIdentity();
        List<Map<String, Object>> records = jdbc.query("SELECT r.receipt_id,r.receipt_no,r.counterparty_code,"
                        + "r.counterparty_name,r.total_amount,r.fund_account,r.account_name_snapshot,"
                        + "r.account_no_snapshot,r.summary,r.create_time FROM fin_receipt_bill r "
                        + "WHERE r.business_source='SALES_APP' AND r.salesman_code=? AND r.warehouse_id=? "
                        + "AND r.payment_method='CASH' AND r.status='PENDING' "
                        + "AND r.sales_app_status='PENDING_HANDOVER' AND r.sales_handover_no IS NULL "
                        + "ORDER BY r.create_time ASC,r.receipt_no ASC",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("receiptId", rs.getString("receipt_id"));
                    row.put("receiptNo", rs.getString("receipt_no"));
                    row.put("customerCode", rs.getString("counterparty_code"));
                    row.put("customerName", rs.getString("counterparty_name"));
                    row.put("amount", rs.getBigDecimal("total_amount"));
                    row.put("fundAccountName", rs.getString("fund_account"));
                    row.put("accountName", rs.getString("account_name_snapshot"));
                    row.put("accountNo", rs.getString("account_no_snapshot"));
                    row.put("remark", rs.getString("summary"));
                    Timestamp createdAt = rs.getTimestamp("create_time");
                    row.put("createdAt", createdAt == null ? null : createdAt.toLocalDateTime().toString());
                    return row;
                }, identity.salesmanCode(), identity.warehouseId());
        attachAllocations(records);
        BigDecimal expected = records.stream().map(row -> (BigDecimal) row.get("amount"))
                .filter(Objects::nonNull).reduce(BigDecimal.ZERO, BigDecimal::add);
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("records", records);
        result.put("count", records.size());
        result.put("expectedAmount", expected);
        return result;
    }

    /** 创建即提交；HTTP 层必须在外围使用统一 clientRequestId 幂等执行器。 */
    @Transactional
    public Map<String, Object> create(Map<String, Object> request) {
        SalesIdentity identity = context.requireIdentity();
        List<String> receiptIds = normalizeReceiptIds(request.get("receiptIds"));
        BigDecimal actual = money(request.get("actualAmount"), "实缴金额");
        if (actual.signum() < 0) throw new IllegalArgumentException("实缴金额不能小于 0");
        String remark = text(request.get("remark"));
        if (remark.length() > 500) throw new IllegalArgumentException("交账备注不能超过 500 字");

        List<String> lockOrder = new ArrayList<>(receiptIds);
        Collections.sort(lockOrder);
        String placeholders = String.join(",", Collections.nCopies(lockOrder.size(), "?"));
        List<LockedReceipt> locked = jdbc.query("SELECT r.receipt_id,r.receipt_no,r.counterparty_code,"
                        + "r.counterparty_name,r.total_amount,r.status,r.sales_app_status,r.payment_method,"
                        + "r.business_source,r.salesman_code,r.warehouse_id,r.sales_handover_no FROM fin_receipt_bill r "
                        + "WHERE r.receipt_id IN (" + placeholders + ") ORDER BY r.receipt_id FOR UPDATE",
                (rs, rowNum) -> new LockedReceipt(rs.getString("receipt_id"), rs.getString("receipt_no"),
                        rs.getString("counterparty_code"), rs.getString("counterparty_name"),
                        rs.getBigDecimal("total_amount"), rs.getString("status"),
                        rs.getString("sales_app_status"), rs.getString("payment_method"),
                        rs.getString("business_source"), rs.getString("salesman_code"), rs.getString("warehouse_id"),
                        rs.getString("sales_handover_no")), lockOrder.toArray());
        if (locked.size() != receiptIds.size()) {
            throw new IllegalArgumentException("部分现金收款单不存在，请刷新待交账列表");
        }
        Map<String, LockedReceipt> byId = new HashMap<>();
        BigDecimal expected = BigDecimal.ZERO;
        for (LockedReceipt receipt : locked) {
            if (!Objects.equals(identity.salesmanCode(), receipt.salesmanCode())
                    || !Objects.equals(identity.warehouseId(), receipt.warehouseId())
                    || !SalesAppReceiptService.SOURCE.equals(receipt.businessSource())) {
                throw new IllegalArgumentException("不能交账其他业务员或其他仓库的收款");
            }
            if (!"CASH".equals(receipt.paymentMethod()) || !"PENDING".equals(receipt.status())
                    || !SalesAppReceiptService.PENDING_HANDOVER.equals(receipt.salesAppStatus())
                    || receipt.handoverNo() != null) {
                throw new IllegalArgumentException("收款单 " + receipt.receiptNo() + " 已进入其他交账流程，请刷新");
            }
            expected = expected.add(receipt.amount());
            byId.put(receipt.receiptId(), receipt);
        }

        String handoverId = id("SH");
        String handoverNo = billNos.nextNo("JZ", "sales_handover", "handover_no");
        BigDecimal difference = actual.subtract(expected);
        LocalDateTime now = LocalDateTime.now();
        jdbc.update("INSERT INTO sales_handover(handover_id,handover_no,employee_id,salesman_code,"
                        + "salesman_name,warehouse_id,warehouse_name,expected_amount,actual_amount,"
                        + "difference_amount,receipt_count,status,remark,submitted_at) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?,?,'PENDING_CONFIRM',?,?)", handoverId, handoverNo,
                identity.employeeId(), identity.salesmanCode(), identity.salesmanName(), identity.warehouseId(),
                identity.warehouseName(), expected, actual, difference, receiptIds.size(), remark,
                Timestamp.valueOf(now));
        int sort = 1;
        for (String receiptId : receiptIds) {
            LockedReceipt receipt = byId.get(receiptId);
            int updated = jdbc.update("UPDATE fin_receipt_bill SET sales_app_status=?,"
                            + "sales_handover_id=?,sales_handover_no=? WHERE receipt_id=? "
                            + "AND sales_app_status='PENDING_HANDOVER' AND sales_handover_no IS NULL",
                    SalesAppReceiptConfirmationService.HANDOVER_PENDING, handoverId, handoverNo, receiptId);
            if (updated != 1) throw new IllegalArgumentException("收款单 " + receipt.receiptNo() + " 占用失败，请重试");
            jdbc.update("INSERT INTO sales_handover_receipt(detail_id,handover_id,handover_no,receipt_id,"
                            + "receipt_no,customer_code,customer_name,expected_amount,sort_order) "
                            + "VALUES(?,?,?,?,?,?,?,?,?)", id("SHD"), handoverId, handoverNo, receiptId,
                    receipt.receiptNo(), receipt.customerCode(), receipt.customerName(), receipt.amount(), sort++);
        }
        history(handoverId, handoverNo, "SUBMIT", null, PENDING_CONFIRM, identity.salesmanName(), remark);
        opLog.log(MODULE, OperationAction.CREATE, handoverNo, "业务员提交现金交账，应交 "
                + expected.toPlainString() + " 元，实缴 " + actual.toPlainString() + " 元，差异 "
                + difference.toPlainString() + " 元");
        return detail(handoverNo);
    }

    public PageResult<Map<String, Object>> page(PageRequest request) {
        return pageInternal(request, context.requireIdentity());
    }

    public PageResult<Map<String, Object>> financePage(PageRequest request) {
        return pageInternal(request, null);
    }

    private PageResult<Map<String, Object>> pageInternal(PageRequest request, SalesIdentity identity) {
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        StringBuilder base = new StringBuilder(" FROM sales_handover h WHERE 1=1");
        List<Object> baseArgs = new ArrayList<>();
        if (identity != null) {
            base.append(" AND h.employee_id=? AND h.warehouse_id=?");
            baseArgs.add(identity.employeeId());
            baseArgs.add(identity.warehouseId());
        }
        StringBuilder where = new StringBuilder(base);
        List<Object> args = new ArrayList<>(baseArgs);
        String status = text(filters.get("status")).toUpperCase(Locale.ROOT);
        if (!status.isEmpty() && !"ALL".equals(status)) {
            if ("DIFFERENCE".equals(status)) {
                where.append(" AND h.difference_amount<>0");
            } else {
                if (!STATUSES.contains(status)) throw new IllegalArgumentException("交账单状态不正确");
                where.append(" AND h.status=?");
                args.add(status);
            }
        }
        String keyword = text(filters.get("keyword"));
        if (!keyword.isEmpty()) {
            where.append(" AND (LOWER(h.handover_no) LIKE ? OR LOWER(h.salesman_name) LIKE ? "
                    + "OR LOWER(h.salesman_code) LIKE ?)");
            String like = "%" + keyword.toLowerCase(Locale.ROOT) + "%";
            args.add(like);
            args.add(like);
            args.add(like);
        }
        String salesmanCode = identity == null ? text(filters.get("salesmanCode")) : "";
        if (!salesmanCode.isEmpty()) {
            where.append(" AND h.salesman_code=?");
            args.add(salesmanCode);
        }
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(request.safePageSize());
        pageArgs.add((request.safePageNo() - 1) * request.safePageSize());
        List<Map<String, Object>> records = jdbc.query("SELECT h.*" + where
                        + " ORDER BY h.submitted_at DESC,h.handover_no DESC LIMIT ? OFFSET ?",
                (rs, rowNum) -> mapHandover(rs), pageArgs.toArray());
        Map<String, Object> summary = summary(base.toString(), baseArgs);
        return new PageResult<>(records, request.safePageNo(), request.safePageSize(),
                total == null ? 0 : total, summary);
    }

    public Map<String, Object> detail(String handoverNo) {
        return detailInternal(handoverNo, context.requireIdentity());
    }

    public Map<String, Object> financeDetail(String handoverNo) {
        return detailInternal(handoverNo, null);
    }

    private Map<String, Object> detailInternal(String handoverNo, SalesIdentity identity) {
        String sql = "SELECT h.* FROM sales_handover h WHERE h.handover_no=?";
        List<Object> args = new ArrayList<>();
        args.add(text(handoverNo));
        if (identity != null) {
            sql += " AND h.employee_id=? AND h.warehouse_id=?";
            args.add(identity.employeeId());
            args.add(identity.warehouseId());
        }
        List<Map<String, Object>> rows = jdbc.query(sql, (rs, rowNum) -> mapHandover(rs), args.toArray());
        if (rows.isEmpty()) throw new IllegalArgumentException("交账单不存在或无权查看");
        Map<String, Object> handover = rows.get(0);
        List<Map<String, Object>> receipts = jdbc.query("SELECT d.receipt_id,d.receipt_no,d.customer_code,"
                        + "d.customer_name,d.expected_amount,r.sales_app_status,r.status AS audit_status,"
                        + "r.sales_handover_no,r.fund_account,r.account_name_snapshot,r.account_no_snapshot,r.summary,r.create_time "
                        + "FROM sales_handover_receipt d JOIN fin_receipt_bill r ON r.receipt_id=d.receipt_id "
                        + "WHERE d.handover_id=? ORDER BY d.sort_order", (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("receiptId", rs.getString("receipt_id"));
                    row.put("receiptNo", rs.getString("receipt_no"));
                    row.put("customerCode", rs.getString("customer_code"));
                    row.put("customerName", rs.getString("customer_name"));
                    row.put("amount", rs.getBigDecimal("expected_amount"));
                    row.put("status", rs.getString("sales_app_status"));
                    row.put("statusText", SalesAppReceiptService.statusText(rs.getString("sales_app_status")));
                    row.put("auditStatus", rs.getString("audit_status"));
                    row.put("currentHandoverNo", rs.getString("sales_handover_no"));
                    row.put("fundAccountName", rs.getString("fund_account"));
                    row.put("accountName", rs.getString("account_name_snapshot"));
                    row.put("accountNo", rs.getString("account_no_snapshot"));
                    row.put("remark", rs.getString("summary"));
                    Timestamp createdAt = rs.getTimestamp("create_time");
                    row.put("createdAt", createdAt == null ? null : createdAt.toLocalDateTime().toString());
                    return row;
                }, handover.get("handoverId"));
        attachAllocations(receipts);
        handover.put("receipts", receipts);
        handover.put("history", jdbc.query("SELECT action,from_status,to_status,operator_name,remark,created_at "
                + "FROM sales_handover_history WHERE handover_id=? ORDER BY created_at,history_id",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("action", rs.getString("action"));
                    row.put("fromStatus", rs.getString("from_status"));
                    row.put("toStatus", rs.getString("to_status"));
                    row.put("operatorName", rs.getString("operator_name"));
                    row.put("remark", rs.getString("remark"));
                    Timestamp createdAt = rs.getTimestamp("created_at");
                    row.put("createdAt", createdAt == null ? null : createdAt.toLocalDateTime().toString());
                    return row;
                }, handover.get("handoverId")));
        return handover;
    }

    /** 无差异交账确认；任一收款核销失败，前面已确认的收款和交账状态全部回滚。 */
    @Transactional
    public Map<String, Object> confirm(String handoverNo) {
        HandoverHead head = lockHandover(handoverNo);
        if (APPROVED.equals(head.status())) return financeDetail(handoverNo);
        if (!PENDING_CONFIRM.equals(head.status())) throw new IllegalArgumentException("交账单当前状态不可确认");
        if (head.differenceAmount().compareTo(BigDecimal.ZERO) != 0) {
            throw new IllegalArgumentException("实缴与应交存在差异，不能自动核销；请驳回后由业务员重新交账");
        }
        List<String> receiptNos = jdbc.queryForList("SELECT receipt_no FROM sales_handover_receipt "
                + "WHERE handover_id=? ORDER BY sort_order", String.class, head.handoverId());
        if (receiptNos.isEmpty() || receiptNos.size() != head.receiptCount()) {
            throw new IllegalArgumentException("交账收款明细不完整，不能确认");
        }
        for (String receiptNo : receiptNos) confirmations.confirmCashFromHandover(receiptNo, handoverNo);
        String operator = operator();
        int updated = jdbc.update("UPDATE sales_handover SET status='APPROVED',confirmed_by=?,confirmed_at=? "
                + "WHERE handover_id=? AND status='PENDING_CONFIRM'", operator,
                Timestamp.valueOf(LocalDateTime.now()), head.handoverId());
        if (updated != 1) throw new IllegalArgumentException("交账单状态已变化，请刷新后重试");
        history(head.handoverId(), handoverNo, "CONFIRM", PENDING_CONFIRM, APPROVED, operator,
                "财务确认交账并严格定向核销 " + receiptNos.size() + " 笔现金收款");
        opLog.log(MODULE, OperationAction.AUDIT, handoverNo, "财务确认业务员现金交账，实缴 "
                + head.actualAmount().toPlainString() + " 元");
        // 交账确认 → 通知交账人（提交后才发；已确认单重复确认提前返回不会走到这里）
        notifications.notifyAfterCommit(head.employeeId(), "HANDOVER", "交账已确认",
                "交账单 " + handoverNo + " 已由财务确认，实缴 "
                        + head.actualAmount().stripTrailingZeros().toPlainString() + " 元",
                "HANDOVER", handoverNo);
        return financeDetail(handoverNo);
    }

    /** 驳回只解除交账占用，不解除应收锁；现金仍未确认，不能转入后台手工核销。 */
    @Transactional
    public Map<String, Object> reject(String handoverNo, String reason) {
        String remark = text(reason);
        if (remark.isEmpty()) throw new IllegalArgumentException("请填写驳回原因");
        if (remark.length() > 500) throw new IllegalArgumentException("驳回原因不能超过 500 字");
        HandoverHead head = lockHandover(handoverNo);
        if (!PENDING_CONFIRM.equals(head.status())) throw new IllegalArgumentException("仅待确认交账单可以驳回");
        List<String> receiptIds = jdbc.queryForList("SELECT receipt_id FROM sales_handover_receipt "
                + "WHERE handover_id=? ORDER BY sort_order", String.class, head.handoverId());
        for (String receiptId : receiptIds) {
            int updated = jdbc.update("UPDATE fin_receipt_bill SET sales_app_status='PENDING_HANDOVER',"
                            + "sales_handover_id=NULL,sales_handover_no=NULL WHERE receipt_id=? "
                            + "AND sales_handover_no=? AND sales_app_status=?",
                    receiptId, handoverNo, SalesAppReceiptConfirmationService.HANDOVER_PENDING);
            if (updated != 1) throw new IllegalArgumentException("交账收款单状态已变化，驳回已回滚");
        }
        String operator = operator();
        jdbc.update("UPDATE sales_handover SET status='REJECTED',reject_reason=?,finance_remark=? "
                + "WHERE handover_id=? AND status='PENDING_CONFIRM'", remark, remark, head.handoverId());
        history(head.handoverId(), handoverNo, "REJECT", PENDING_CONFIRM, REJECTED, operator, remark);
        opLog.log(MODULE, OperationAction.REJECT, handoverNo, "驳回业务员现金交账：" + remark);
        // 交账驳回 → 通知交账人（提交后才发；仅待确认可驳回，事件只发生一次）
        notifications.notifyAfterCommit(head.employeeId(), "HANDOVER", "交账被驳回",
                "交账单 " + handoverNo + " 被财务驳回，原因：" + remark,
                "HANDOVER", handoverNo);
        return financeDetail(handoverNo);
    }

    private HandoverHead lockHandover(String handoverNo) {
        List<HandoverHead> rows = jdbc.query("SELECT handover_id,handover_no,employee_id,status,"
                        + "expected_amount,actual_amount,difference_amount,receipt_count "
                        + "FROM sales_handover WHERE handover_no=? FOR UPDATE",
                (rs, rowNum) -> new HandoverHead(
                        rs.getString("handover_id"), rs.getString("handover_no"), rs.getString("employee_id"),
                        rs.getString("status"), rs.getBigDecimal("expected_amount"),
                        rs.getBigDecimal("actual_amount"), rs.getBigDecimal("difference_amount"),
                        rs.getInt("receipt_count")), text(handoverNo));
        if (rows.isEmpty()) throw new IllegalArgumentException("交账单不存在");
        return rows.get(0);
    }

    private Map<String, Object> summary(String base, List<Object> baseArgs) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("all", 0L);
        result.put(PENDING_CONFIRM, 0L);
        result.put(APPROVED, 0L);
        result.put(REJECTED, 0L);
        result.put("DIFFERENCE", 0L);
        jdbc.query("SELECT h.status,COUNT(*) AS row_count,SUM(CASE WHEN h.difference_amount<>0 "
                + "THEN 1 ELSE 0 END) AS difference_count" + base + " GROUP BY h.status", rs -> {
            String status = rs.getString("status");
            long count = rs.getLong("row_count");
            result.put(status, count);
            result.put("all", ((Long) result.get("all")) + count);
            result.put("DIFFERENCE", ((Long) result.get("DIFFERENCE")) + rs.getLong("difference_count"));
        }, baseArgs.toArray());
        return result;
    }

    private void attachAllocations(List<Map<String, Object>> receipts) {
        if (receipts.isEmpty()) return;
        List<Object> ids = receipts.stream().map(row -> row.get("receiptId")).toList();
        String placeholders = String.join(",", Collections.nCopies(ids.size(), "?"));
        Map<String, List<Map<String, Object>>> byReceipt = new HashMap<>();
        jdbc.query("SELECT receipt_id,ar_no,source_bill,allocated_amount FROM sales_receipt_ar_allocation "
                + "WHERE receipt_id IN (" + placeholders + ") ORDER BY receipt_id,sort_order", rs -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("arNo", rs.getString("ar_no"));
            row.put("sourceBill", rs.getString("source_bill"));
            row.put("allocatedAmount", rs.getBigDecimal("allocated_amount"));
            byReceipt.computeIfAbsent(rs.getString("receipt_id"), key -> new ArrayList<>()).add(row);
        }, ids.toArray());
        for (Map<String, Object> receipt : receipts) {
            List<Map<String, Object>> allocations = byReceipt.getOrDefault(
                    String.valueOf(receipt.get("receiptId")), List.of());
            receipt.put("allocations", allocations);
            receipt.put("arNos", allocations.stream().map(row -> row.get("arNo")).toList());
        }
    }

    private void history(String handoverId, String handoverNo, String action, String fromStatus,
                         String toStatus, String operatorName, String remark) {
        CurrentUser.Principal principal = CurrentUser.get();
        jdbc.update("INSERT INTO sales_handover_history(history_id,handover_id,handover_no,action,"
                        + "from_status,to_status,operator_id,operator_name,remark) VALUES(?,?,?,?,?,?,?,?,?)",
                id("SHH"), handoverId, handoverNo, action, fromStatus, toStatus,
                principal == null ? null : principal.userId(), operatorName, remark);
    }

    private static Map<String, Object> mapHandover(ResultSet rs) throws SQLException {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("handoverId", rs.getString("handover_id"));
        row.put("handoverNo", rs.getString("handover_no"));
        row.put("employeeId", rs.getString("employee_id"));
        row.put("salesmanCode", rs.getString("salesman_code"));
        row.put("salesmanName", rs.getString("salesman_name"));
        row.put("warehouseId", rs.getString("warehouse_id"));
        row.put("warehouseName", rs.getString("warehouse_name"));
        row.put("expectedAmount", rs.getBigDecimal("expected_amount"));
        row.put("actualAmount", rs.getBigDecimal("actual_amount"));
        row.put("differenceAmount", rs.getBigDecimal("difference_amount"));
        row.put("hasDifference", rs.getBigDecimal("difference_amount").compareTo(BigDecimal.ZERO) != 0);
        row.put("receiptCount", rs.getInt("receipt_count"));
        row.put("status", rs.getString("status"));
        row.put("statusText", statusText(rs.getString("status")));
        row.put("remark", rs.getString("remark"));
        row.put("financeRemark", rs.getString("finance_remark"));
        row.put("rejectReason", rs.getString("reject_reason"));
        row.put("confirmedBy", rs.getString("confirmed_by"));
        row.put("confirmedAt", localDateTime(rs.getTimestamp("confirmed_at")));
        row.put("submittedAt", localDateTime(rs.getTimestamp("submitted_at")));
        return row;
    }

    private static List<String> normalizeReceiptIds(Object raw) {
        if (!(raw instanceof List<?> list) || list.isEmpty()) throw new IllegalArgumentException("请选择待交账现金收款单");
        if (list.size() > 200) throw new IllegalArgumentException("单次交账最多选择 200 笔收款");
        Set<String> unique = new LinkedHashSet<>();
        for (Object value : list) {
            String id = text(value);
            if (id.isEmpty()) throw new IllegalArgumentException("收款单 ID 不能为空");
            if (!unique.add(id)) throw new IllegalArgumentException("同一收款单不能重复交账");
        }
        return new ArrayList<>(unique);
    }

    private static BigDecimal money(Object raw, String name) {
        try {
            BigDecimal value = new BigDecimal(text(raw));
            if (value.stripTrailingZeros().scale() > 2) throw new IllegalArgumentException(name + "最多保留 2 位小数");
            return value;
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException(name + "格式不正确");
        }
    }

    private static String statusText(String status) {
        return switch (status == null ? "" : status) {
            case PENDING_CONFIRM -> "待财务确认";
            case APPROVED -> "已确认";
            case REJECTED -> "已驳回";
            default -> status == null || status.isBlank() ? "未知状态" : status;
        };
    }

    private static String operator() {
        CurrentUser.Principal principal = CurrentUser.get();
        if (principal == null) return "管理员";
        if (principal.displayName() != null && !principal.displayName().isBlank()) return principal.displayName();
        return principal.username() == null || principal.username().isBlank() ? "管理员" : principal.username();
    }

    private static String localDateTime(Timestamp value) {
        return value == null ? null : value.toLocalDateTime().toString();
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static String id(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 32 - prefix.length()).toUpperCase(Locale.ROOT);
    }

    private record LockedReceipt(String receiptId, String receiptNo, String customerCode, String customerName,
                                 BigDecimal amount, String status, String salesAppStatus, String paymentMethod,
                                 String businessSource, String salesmanCode, String warehouseId, String handoverNo) {}

    private record HandoverHead(String handoverId, String handoverNo, String employeeId, String status,
                                BigDecimal expectedAmount, BigDecimal actualAmount, BigDecimal differenceAmount,
                                int receiptCount) {}
}
