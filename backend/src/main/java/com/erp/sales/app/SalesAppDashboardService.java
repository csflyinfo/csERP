package com.erp.sales.app;

import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.math.BigDecimal;
import java.sql.Date;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 工作台本月实时指标。订单、签收、退货分别使用自己的业务日期，不能用出库金额代替签收。
 * 应收经来源发货单或退货申请单确定仓库，回款经来源发货单确定仓库；
 * 无法确定人员或仓库的历史记录不猜测、不并入当前仓。
 */
@Service
public class SalesAppDashboardService {

    private static final Map<String, String> MASK_FIELDS = Map.ofEntries(
            Map.entry("netSales", "VIEW_SALE_AMOUNT"),
            Map.entry("signedSales", "VIEW_SALE_AMOUNT"),
            Map.entry("returnAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("orderAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("receiptAmount", "VIEW_AR_BALANCE"),
            Map.entry("arBalance", "VIEW_AR_BALANCE"),
            Map.entry("pendingHandoverAmount", "VIEW_SETTLE_DETAIL"));

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final DataScopeService dataScope;
    private final FieldMasker fieldMasker;
    private final SalesVisitPlanService visitPlans;

    public SalesAppDashboardService(JdbcTemplate jdbc, SalesAppContext context,
                                    DataScopeService dataScope, FieldMasker fieldMasker,
                                    SalesVisitPlanService visitPlans) {
        this.jdbc = jdbc;
        this.context = context;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
        this.visitPlans = visitPlans;
    }

    public Map<String, Object> today() {
        return today(LocalDate.now());
    }

    Map<String, Object> today(LocalDate today) {
        SalesIdentity identity = context.requireIdentity();
        LocalDate monthStart = today.withDayOfMonth(1);
        Date from = Date.valueOf(monthStart);
        Date to = Date.valueOf(today);

        BigDecimal orderAmount = orderAmount(identity, from, to);
        BigDecimal signedSales = signedSales(identity, from, to);
        BigDecimal returnAmount = returnAmount(identity, from, to);
        BigDecimal receiptAmount = receiptAmount(identity, from, to);
        ArTotals arTotals = arTotals(identity);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("periodStart", monthStart.toString());
        out.put("periodEnd", today.toString());
        out.put("warehouseId", identity.warehouseId());
        out.put("warehouseName", identity.warehouseName());
        out.put("orderAmount", orderAmount);
        out.put("signedSales", signedSales);
        out.put("returnAmount", returnAmount);
        out.put("netSales", signedSales.subtract(returnAmount));
        out.put("receiptAmount", receiptAmount);
        out.put("arBalance", arTotals.balance());
        out.put("pendingOrderCount", pendingOrderCount(identity));
        out.put("pendingArCustomer", arTotals.pendingCustomers());
        // 今日拜访计划：pendingVisit=待拜访明细数，visitTotal=全部明细数（与拜访记录页同口径）
        Map<String, Object> visitCounts = visitPlans.todayCounts();
        out.put("pendingVisit", visitCounts.get("pendingVisit"));
        out.put("visitTotal", visitCounts.get("visitTotal"));
        out.put("pendingHandoverAmount", pendingHandoverAmount(identity));
        fieldMasker.mask(out, MASK_FIELDS);
        return out;
    }

    private BigDecimal orderAmount(SalesIdentity identity, Date from, Date to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(o.amount), 0) FROM sales_order o "
                        + "WHERE o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(from, to));
        appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        appendWarehouse(sql, args, "o.warehouse", identity);
        var scope = dataScope.target().warehouse("o.warehouse").customer("o.customer")
                .salesman("o.salesman", "o.salesman_code").build();
        return amount(sql, args, scope);
    }

    private BigDecimal signedSales(SalesIdentity identity, Date from, Date to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(r.sign_amount), 0) FROM sales_receipt r "
                        + "WHERE r.status = 'APPROVED' "
                        + "AND r.sign_status IN ('已签收', '部分拒收') "
                        + "AND r.sign_time IS NOT NULL "
                        + "AND CAST(r.sign_time AS DATE) BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(from, to));
        appendOwnership(sql, args, "r.salesman", "r.salesman_code", identity);
        appendWarehouse(sql, args, "r.warehouse", identity);
        var scope = dataScope.target().warehouse("r.warehouse").customer("r.customer_name")
                .salesman("r.salesman", "r.salesman_code").build();
        return amount(sql, args, scope);
    }

    private BigDecimal returnAmount(SalesIdentity identity, Date from, Date to) {
        String code = "COALESCE(NULLIF(i.salesman_code, ''), a.salesman_code)";
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(i.amount), 0) FROM sales_return_inbound i "
                        + "LEFT JOIN sales_return_apply a ON a.apply_no = i.source_apply_no "
                        + "WHERE i.status = 'APPROVED' AND i.stock_updated = TRUE "
                        + "AND i.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(from, to));
        appendOwnership(sql, args, "a.salesman", code, identity);
        appendWarehouse(sql, args, "i.warehouse", identity);
        var scope = dataScope.target().warehouse("i.warehouse").customer("i.customer_name")
                .salesman("a.salesman", code).build();
        return amount(sql, args, scope);
    }

    private BigDecimal receiptAmount(SalesIdentity identity, Date from, Date to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(rr.reconcile_amount), 0) FROM fin_reconcile_record rr "
                        + "JOIN fin_ar a ON a.ar_no = rr.ar_no "
                        + "LEFT JOIN fin_receipt_bill b ON b.receipt_no = rr.receipt_no "
                        + "LEFT JOIN sales_receipt r ON r.receipt_no = a.source_bill "
                        + "WHERE rr.counterparty_type = 'CUSTOMER' "
                        + "AND rr.receipt_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(from, to));
        appendReceiptOwnership(sql, args, identity);
        appendWarehouse(sql, args, "r.warehouse", identity);
        var scope = dataScope.target().warehouse("r.warehouse")
                .customer("rr.counterparty_name").build();
        return amount(sql, args, scope);
    }

    private ArTotals arTotals(SalesIdentity identity) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(a.unreceived_amount), 0) AS ar_balance, "
                        + "COUNT(DISTINCT CASE WHEN a.unreceived_amount > 0 "
                        + "THEN COALESCE(r.customer_code, ra.customer_code, a.customer) END) AS pending_customers "
                        + "FROM fin_ar a "
                        + "LEFT JOIN sales_receipt r ON r.receipt_no = a.source_bill "
                        + "LEFT JOIN sales_return_apply ra ON ra.apply_no = a.source_bill "
                        + "WHERE a.status <> 'CANCELLED'");
        List<Object> args = new ArrayList<>();
        appendOwnership(sql, args, "a.salesman", "a.salesman_code", identity);
        appendWarehouse(sql, args, "COALESCE(r.warehouse, ra.warehouse)", identity);
        var scope = dataScope.target().warehouse("COALESCE(r.warehouse, ra.warehouse)").customer("a.customer")
                .salesman("a.salesman", "a.salesman_code").build();
        if (scope.isDenyAll()) return new ArTotals(BigDecimal.ZERO, 0);
        scope.appendTo(sql, args);
        return jdbc.queryForObject(sql.toString(), (rs, rowNum) -> new ArTotals(
                rs.getBigDecimal("ar_balance"), rs.getInt("pending_customers")), args.toArray());
    }

    private int pendingOrderCount(SalesIdentity identity) {
        StringBuilder sql = new StringBuilder(
                "SELECT COUNT(*) FROM sales_order o WHERE o.status = 'PENDING'");
        List<Object> args = new ArrayList<>();
        appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        appendWarehouse(sql, args, "o.warehouse", identity);
        var scope = dataScope.target().warehouse("o.warehouse").customer("o.customer")
                .salesman("o.salesman", "o.salesman_code").build();
        if (scope.isDenyAll()) return 0;
        scope.appendTo(sql, args);
        Long count = jdbc.queryForObject(sql.toString(), Long.class, args.toArray());
        return count == null ? 0 : count.intValue();
    }

    private BigDecimal pendingHandoverAmount(SalesIdentity identity) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(r.total_amount), 0) FROM fin_receipt_bill r "
                        + "WHERE r.business_source='SALES_APP' AND r.salesman_code=? AND r.warehouse_id=? "
                        + "AND r.payment_method='CASH' AND r.status='PENDING' "
                        + "AND r.sales_app_status='PENDING_HANDOVER' AND r.sales_handover_no IS NULL");
        List<Object> args = new ArrayList<>(List.of(identity.salesmanCode(), identity.warehouseId()));
        BigDecimal value = jdbc.queryForObject(sql.toString(), BigDecimal.class, args.toArray());
        return value == null ? BigDecimal.ZERO : value;
    }

    private BigDecimal amount(StringBuilder sql, List<Object> args,
                              DataScopeService.ScopeClause scope) {
        if (scope.isDenyAll()) return BigDecimal.ZERO;
        scope.appendTo(sql, args);
        BigDecimal value = jdbc.queryForObject(sql.toString(), BigDecimal.class, args.toArray());
        return value == null ? BigDecimal.ZERO : value;
    }

    static void appendOwnership(StringBuilder sql, List<Object> args, String nameColumn,
                                String codeColumn, SalesIdentity identity) {
        sql.append(" AND (").append(codeColumn).append(" = ? OR ((")
                .append(codeColumn).append(" IS NULL OR ").append(codeColumn).append(" = '') AND ")
                .append(nameColumn).append(" = ? AND NOT EXISTS (SELECT 1 FROM base_employee legacy_dup "
                + "WHERE legacy_dup.employee_name = ? AND legacy_dup.employee_id <> ?)))");
        args.add(identity.salesmanCode());
        args.add(identity.salesmanName());
        args.add(identity.salesmanName());
        args.add(identity.employeeId());
    }

    private static void appendReceiptOwnership(StringBuilder sql, List<Object> args,
                                               SalesIdentity identity) {
        sql.append(" AND ((COALESCE(a.salesman_code, '') <> '' AND a.salesman_code = ?) "
                + "OR (COALESCE(a.salesman_code, '') = '' AND COALESCE(a.salesman, '') <> '' "
                + "AND a.salesman = ?) "
                + "OR (COALESCE(a.salesman_code, '') = '' AND COALESCE(a.salesman, '') = '' "
                + "AND ((COALESCE(b.salesman_code, '') <> '' AND b.salesman_code = ?) "
                + "OR (COALESCE(b.salesman_code, '') = '' AND b.salesman = ?))))");
        args.add(identity.salesmanCode());
        args.add(identity.salesmanName());
        args.add(identity.salesmanCode());
        args.add(identity.salesmanName());
    }

    private static void appendWarehouse(StringBuilder sql, List<Object> args,
                                        String column, SalesIdentity identity) {
        sql.append(" AND ").append(column).append(" = ?");
        args.add(identity.warehouseName());
    }

    private record ArTotals(BigDecimal balance, int pendingCustomers) {}
}
