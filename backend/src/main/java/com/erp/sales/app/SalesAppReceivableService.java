package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.math.BigDecimal;
import java.sql.Date;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDate;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** 收款前选择应收：本人当前仓、当前客户、真实未收余额与逾期口径。 */
@Service
public class SalesAppReceivableService {

    private static final Map<String, String> MASK_FIELDS = Map.of(
            "arAmount", "VIEW_AR_BALANCE",
            "receivedAmount", "VIEW_AR_BALANCE",
            "unreceivedAmount", "VIEW_AR_BALANCE",
            "totalUnreceived", "VIEW_AR_BALANCE",
            "overdueAmount", "VIEW_AR_BALANCE");

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final DataScopeService dataScope;
    private final FieldMasker fieldMasker;

    public SalesAppReceivableService(JdbcTemplate jdbc, SalesAppContext context,
                                     SalesAppCustomerService customers, DataScopeService dataScope,
                                     FieldMasker fieldMasker) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
    }

    public PageResult<Map<String, Object>> page(PageRequest request) {
        return page(request, LocalDate.now());
    }

    PageResult<Map<String, Object>> page(PageRequest request, LocalDate today) {
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        Map<String, Object> customer = customers.requireOwnedCustomer(text(filters.get("customerCode")));
        SalesIdentity identity = context.requireIdentity();
        QueryPart base = baseQuery(identity, customer, filters, today, false);
        Map<String, Object> summary = summary(base, customer, identity, today);
        QueryPart filtered = baseQuery(identity, customer, filters, today, true);
        Long total = jdbc.queryForObject("SELECT COUNT(*) FROM (" + filtered.sql + ") q",
                Long.class, filtered.args.toArray());

        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        List<Object> args = new ArrayList<>(filtered.args);
        args.add(pageSize);
        args.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> records = jdbc.query("SELECT * FROM (" + filtered.sql + ") q "
                        + "ORDER BY q.due_date ASC NULLS LAST, q.ar_no ASC LIMIT ? OFFSET ?",
                (rs, rowNum) -> mapRow(rs, today, base.goodsRestricted), args.toArray());
        if (base.goodsRestricted) hideAmounts(summary);
        fieldMasker.mask(records, MASK_FIELDS);
        fieldMasker.mask(summary, MASK_FIELDS);
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total, summary);
    }

    /**
     * 收款登记前锁定并复核全部应收。查询条件与列表一致，且必须在事务内调用，
     * 防止客户、仓库、归属或数据范围不符的单据被直接构造请求混入。
     */
    List<RegistrationAr> requireOpenForRegistration(SalesIdentity identity,
                                                     Map<String, Object> customer,
                                                     List<String> arNos) {
        if (arNos == null || arNos.isEmpty()) throw new IllegalArgumentException("请选择要收款的应收单");
        String placeholders = String.join(",", java.util.Collections.nCopies(arNos.size(), "?"));
        StringBuilder sql = new StringBuilder("SELECT a.ar_id, a.ar_no, a.source_bill, "
                + "a.unreceived_amount FROM fin_ar a "
                + "JOIN sales_receipt r ON r.receipt_no = a.source_bill "
                + "WHERE r.customer_code = ? AND a.customer = ? AND r.warehouse = ? "
                + "AND a.ar_no IN (" + placeholders + ") "
                + "AND a.unreceived_amount > 0 AND a.status NOT IN ('VERIFIED', 'CANCELLED')");
        List<Object> args = new ArrayList<>();
        args.add(customer.get("customerCode"));
        args.add(customer.get("customerName"));
        args.add(identity.warehouseName());
        args.addAll(arNos);
        SalesAppDashboardService.appendOwnership(sql, args, "a.salesman", "a.salesman_code", identity);
        var scope = dataScope.target().warehouse("r.warehouse").customer("a.customer")
                .salesman("a.salesman", "a.salesman_code").build();
        if (scope.isDenyAll()) throw new IllegalArgumentException("无权操作所选应收单");
        if (scope.isGoodsRestricted()) {
            throw new IllegalArgumentException("商品数据范围受限，整单应收需由财务核对后处理");
        }
        scope.appendTo(sql, args);
        sql.append(" FOR UPDATE");
        List<RegistrationAr> rows = jdbc.query(sql.toString(), (rs, rowNum) -> new RegistrationAr(
                rs.getString("ar_id"), rs.getString("ar_no"), rs.getString("source_bill"),
                rs.getBigDecimal("unreceived_amount")), args.toArray());
        if (rows.size() != arNos.size()) {
            throw new IllegalArgumentException("部分应收单不存在、已核销，或不属于当前客户、仓库和业务员");
        }
        return rows;
    }

    private QueryPart baseQuery(SalesIdentity identity, Map<String, Object> customer,
                                Map<String, Object> filters, LocalDate today, boolean applyQuick) {
        StringBuilder sql = new StringBuilder("""
                SELECT a.ar_id, a.ar_no, a.source_bill, a.ar_amount, a.received_amount,
                       a.unreceived_amount, a.due_date, a.status,
                       a.settle_status, a.settling_receipt_no,
                       r.receipt_date, o.bill_date AS outbound_date
                FROM fin_ar a
                JOIN sales_receipt r ON r.receipt_no = a.source_bill
                LEFT JOIN sales_outbound o ON o.outbound_no = r.source_outbound_no
                WHERE r.customer_code = ? AND a.customer = ? AND r.warehouse = ?
                  AND a.unreceived_amount > 0 AND a.status NOT IN ('VERIFIED', 'CANCELLED')
                """);
        List<Object> args = new ArrayList<>();
        args.add(customer.get("customerCode"));
        args.add(customer.get("customerName"));
        args.add(identity.warehouseName());
        SalesAppDashboardService.appendOwnership(sql, args, "a.salesman", "a.salesman_code", identity);
        var scope = dataScope.target().warehouse("r.warehouse").customer("a.customer")
                .salesman("a.salesman", "a.salesman_code").build();
        if (scope.isDenyAll()) sql.append(" AND 1=0"); else scope.appendTo(sql, args);

        String keyword = text(filters.get("keyword"));
        if (!keyword.isEmpty()) {
            sql.append(" AND (LOWER(a.ar_no) LIKE ? OR LOWER(a.source_bill) LIKE ?)");
            String like = "%" + keyword.toLowerCase(Locale.ROOT) + "%";
            args.add(like);
            args.add(like);
        }
        if (applyQuick && booleanValue(filters.get("overdueOnly"))) {
            sql.append(" AND a.due_date < ?");
            args.add(Date.valueOf(today));
        }
        return new QueryPart(sql.toString(), args, scope.isGoodsRestricted());
    }

    private Map<String, Object> summary(QueryPart base, Map<String, Object> customer,
                                        SalesIdentity identity, LocalDate today) {
        Map<String, Object> totals = jdbc.queryForObject("SELECT COUNT(*) AS ar_count, "
                        + "COALESCE(SUM(q.unreceived_amount),0) AS total_unreceived, "
                        + "COALESCE(SUM(CASE WHEN q.due_date < ? THEN 1 ELSE 0 END),0) AS overdue_count, "
                        + "COALESCE(SUM(CASE WHEN q.due_date < ? THEN q.unreceived_amount ELSE 0 END),0) "
                        + "AS overdue_amount FROM (" + base.sql + ") q",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("receivableCount", rs.getLong("ar_count"));
                    row.put("totalUnreceived", rs.getBigDecimal("total_unreceived"));
                    row.put("overdueCount", rs.getLong("overdue_count"));
                    row.put("overdueAmount", rs.getBigDecimal("overdue_amount"));
                    return row;
                }, summaryArgs(base.args, today));
        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("customerCode", customer.get("customerCode"));
        summary.put("customerName", customer.get("customerName"));
        summary.put("contactName", customer.get("contactName"));
        summary.put("warehouseName", identity.warehouseName());
        summary.putAll(totals);
        summary.put("partialAmounts", base.goodsRestricted);
        return summary;
    }

    private static Object[] summaryArgs(List<Object> baseArgs, LocalDate today) {
        // 外层 CASE 的两个日期占位符在 SQL 文本上先于 FROM 子查询中的参数。
        List<Object> args = new ArrayList<>();
        args.add(Date.valueOf(today));
        args.add(Date.valueOf(today));
        args.addAll(baseArgs);
        return args.toArray();
    }

    private Map<String, Object> mapRow(ResultSet rs, LocalDate today, boolean goodsRestricted)
            throws SQLException {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("arId", rs.getString("ar_id"));
        row.put("arNo", rs.getString("ar_no"));
        row.put("sourceBill", rs.getString("source_bill"));
        row.put("arAmount", goodsRestricted ? null : rs.getBigDecimal("ar_amount"));
        row.put("receivedAmount", goodsRestricted ? null : rs.getBigDecimal("received_amount"));
        row.put("unreceivedAmount", goodsRestricted ? null : rs.getBigDecimal("unreceived_amount"));
        Date due = rs.getDate("due_date");
        LocalDate dueDate = due == null ? null : due.toLocalDate();
        long overdueDays = dueDate == null ? 0 : Math.max(0, ChronoUnit.DAYS.between(dueDate, today));
        row.put("dueDate", dueDate);
        row.put("overdue", overdueDays > 0);
        row.put("overdueDays", overdueDays);
        Date outbound = rs.getDate("outbound_date");
        Date receipt = rs.getDate("receipt_date");
        Date billDate = outbound != null ? outbound : receipt;
        row.put("billDate", billDate == null ? null : billDate.toLocalDate());
        String settleStatus = rs.getString("settle_status");
        if (settleStatus == null || settleStatus.isBlank()) settleStatus = "NORMAL";
        String settlingReceiptNo = rs.getString("settling_receipt_no");
        boolean settling = "SETTLING".equals(settleStatus);
        row.put("settleStatus", settleStatus);
        row.put("settlingReceiptNo", settlingReceiptNo);
        row.put("settling", settling);
        row.put("selectable", !goodsRestricted && !settling);
        if (goodsRestricted) {
            row.put("disabledReason", "商品数据范围受限，整单应收需由财务核对后处理");
        } else if (settling) {
            row.put("disabledReason", settlingReceiptNo == null || settlingReceiptNo.isBlank()
                    ? "该应收正在结算中，不能重复收款"
                    : "该应收正在由收款单 " + settlingReceiptNo + " 结算，不能重复收款");
        }
        return row;
    }

    private static void hideAmounts(Map<String, Object> summary) {
        summary.put("totalUnreceived", null);
        summary.put("overdueAmount", null);
    }

    private static boolean booleanValue(Object value) {
        return value instanceof Boolean b ? b : "true".equalsIgnoreCase(text(value)) || "1".equals(text(value));
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    record RegistrationAr(String arId, String arNo, String sourceBill, BigDecimal unreceivedAmount) {}

    private record QueryPart(String sql, List<Object> args, boolean goodsRestricted) {}
}
