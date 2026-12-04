package com.erp.sales.app;

import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.sql.Date;
import java.time.LocalDate;
import java.time.YearMonth;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * 业务员端业绩看板（原型屏28）。四期间：本月/上月/本季/本年。
 *
 * <p>口径与工作台完全一致（订单按审核业务日期、签收按签收日、退货按入库审核日、
 * 净销售=签收−退货允许负、回款按核销日期、应收及其中正数逾期均为当前快照），本人当前仓 + 数据范围
 * 过滤，绝不借用 PC 报表权限。上期净销售为 0 时环比返回 null，不产生无穷/伪 0。
 *
 * <p>环比口径：上月（LAST_MONTH）取上一完整自然月；本月/本季/本年取紧邻的上一
 * 等长天数期间（previousStart/previousEnd 原样下发，前端可展示，不猜期间）。
 */
@Service
public class SalesAppPerformanceService {

    private static final Set<String> PERIODS = Set.of("MONTH", "LAST_MONTH", "QUARTER", "YEAR");
    private static final String CODE_COALESCE = "COALESCE(NULLIF(i.salesman_code, ''), a.salesman_code)";

    private static final Map<String, String> MASK_FIELDS = Map.ofEntries(
            Map.entry("orderAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("signedSales", "VIEW_SALE_AMOUNT"),
            Map.entry("returnAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("netSales", "VIEW_SALE_AMOUNT"),
            Map.entry("previousNetSales", "VIEW_SALE_AMOUNT"),
            Map.entry("growthRate", "VIEW_SALE_AMOUNT"),
            Map.entry("amount", "VIEW_SALE_AMOUNT"),
            Map.entry("receiptAmount", "VIEW_AR_BALANCE"),
            Map.entry("arBalance", "VIEW_AR_BALANCE"),
            Map.entry("overdueArBalance", "VIEW_AR_BALANCE"));

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final DataScopeService dataScope;
    private final FieldMasker fieldMasker;

    public SalesAppPerformanceService(JdbcTemplate jdbc, SalesAppContext context,
                                      DataScopeService dataScope, FieldMasker fieldMasker) {
        this.jdbc = jdbc;
        this.context = context;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
    }

    public Map<String, Object> summary(String period) {
        return summary(period, LocalDate.now());
    }

    Map<String, Object> summary(String period, LocalDate today) {
        SalesIdentity identity = context.requireIdentity();
        String p = normalizePeriod(period);
        PeriodRange current = currentRange(p, today);
        PeriodRange previous = previousRange(p, current);

        BigDecimal orderAmount = orderAmount(identity, current.from(), current.to());
        BigDecimal signedSales = signedSales(identity, current.from(), current.to());
        BigDecimal returnAmount = returnAmount(identity, current.from(), current.to());
        BigDecimal netSales = signedSales.subtract(returnAmount);
        BigDecimal previousNetSales = netSales(identity, previous.from(), previous.to());
        BigDecimal receiptAmount = receiptAmount(identity, current.from(), current.to());
        BigDecimal arBalance = arBalance(identity);
        BigDecimal overdueArBalance = arBalance(identity, today);
        BigDecimal growthRate = growthRate(netSales, previousNetSales);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("period", p);
        out.put("periodStart", current.from().toString());
        out.put("periodEnd", current.to().toString());
        out.put("warehouseId", identity.warehouseId());
        out.put("warehouseName", identity.warehouseName());
        out.put("orderAmount", orderAmount);
        out.put("signedSales", signedSales);
        out.put("returnAmount", returnAmount);
        out.put("netSales", netSales);
        out.put("receiptAmount", receiptAmount);
        out.put("arBalance", arBalance);
        out.put("overdueArBalance", overdueArBalance);

        Map<String, Object> comparison = new LinkedHashMap<>();
        comparison.put("previousStart", previous.from().toString());
        comparison.put("previousEnd", previous.to().toString());
        comparison.put("previousNetSales", previousNetSales);
        comparison.put("netSales", netSales);
        comparison.put("growthRate", growthRate);
        out.put("comparison", comparison);

        out.put("trend", trend(identity, today));
        out.put("customerTop5", customerTop5(identity, current));
        out.put("goodsTop5", goodsTop5(identity, current));

        fieldMasker.mask(out, MASK_FIELDS);
        return out;
    }

    private static String normalizePeriod(String period) {
        String p = period == null || period.isBlank() ? "MONTH" : period.trim().toUpperCase(Locale.ROOT);
        if (!PERIODS.contains(p)) throw new IllegalArgumentException("期间参数不合法");
        return p;
    }

    /** 本期：本月=期初至当天；上月=完整自然月；本季/本年=期初至当天。 */
    private static PeriodRange currentRange(String period, LocalDate today) {
        return switch (period) {
            case "LAST_MONTH" -> {
                LocalDate from = today.withDayOfMonth(1).minusMonths(1);
                yield new PeriodRange(from, from.plusMonths(1).minusDays(1));
            }
            case "QUARTER" -> {
                int quarterStartMonth = ((today.getMonthValue() - 1) / 3) * 3 + 1;
                yield new PeriodRange(today.withMonth(quarterStartMonth).withDayOfMonth(1), today);
            }
            case "YEAR" -> new PeriodRange(today.withDayOfYear(1), today);
            default -> new PeriodRange(today.withDayOfMonth(1), today);
        };
    }

    /**
     * 上一期间：上月取上一完整自然月；其余取紧邻的上一等长天数期间
     * （[currentStart−天数, currentStart−1 天]），并原样下发 previousStart/end。
     */
    private static PeriodRange previousRange(String period, PeriodRange current) {
        if ("LAST_MONTH".equals(period)) {
            LocalDate from = current.from().minusMonths(1);
            return new PeriodRange(from, current.from().minusDays(1));
        }
        long days = ChronoUnit.DAYS.between(current.from(), current.to()) + 1;
        return new PeriodRange(current.from().minusDays(days), current.from().minusDays(1));
    }

    // ============================ 六卡（与工作台口径一致） ============================

    private BigDecimal orderAmount(SalesIdentity identity, LocalDate from, LocalDate to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(o.amount), 0) FROM sales_order o "
                        + "WHERE o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(Date.valueOf(from), Date.valueOf(to)));
        SalesAppDashboardService.appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        appendWarehouse(sql, args, "o.warehouse", identity);
        var scope = dataScope.target().warehouse("o.warehouse").customer("o.customer")
                .salesman("o.salesman", "o.salesman_code").build();
        return amount(sql, args, scope);
    }

    private BigDecimal signedSales(SalesIdentity identity, LocalDate from, LocalDate to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(r.sign_amount), 0) FROM sales_receipt r "
                        + "WHERE r.status = 'APPROVED' "
                        + "AND r.sign_status IN ('已签收', '部分拒收') "
                        + "AND r.sign_time IS NOT NULL "
                        + "AND CAST(r.sign_time AS DATE) BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(Date.valueOf(from), Date.valueOf(to)));
        SalesAppDashboardService.appendOwnership(sql, args, "r.salesman", "r.salesman_code", identity);
        appendWarehouse(sql, args, "r.warehouse", identity);
        var scope = dataScope.target().warehouse("r.warehouse").customer("r.customer_name")
                .salesman("r.salesman", "r.salesman_code").build();
        return amount(sql, args, scope);
    }

    private BigDecimal returnAmount(SalesIdentity identity, LocalDate from, LocalDate to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(i.amount), 0) FROM sales_return_inbound i "
                        + "LEFT JOIN sales_return_apply a ON a.apply_no = i.source_apply_no "
                        + "WHERE i.status = 'APPROVED' AND i.stock_updated = TRUE "
                        + "AND i.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(Date.valueOf(from), Date.valueOf(to)));
        SalesAppDashboardService.appendOwnership(sql, args, "a.salesman", CODE_COALESCE, identity);
        appendWarehouse(sql, args, "i.warehouse", identity);
        var scope = dataScope.target().warehouse("i.warehouse").customer("i.customer_name")
                .salesman("a.salesman", CODE_COALESCE).build();
        return amount(sql, args, scope);
    }

    /** 净销售 = 签收 − 退货；跨期退货扣当期，历史签收月份不回溯，允许负数。 */
    private BigDecimal netSales(SalesIdentity identity, LocalDate from, LocalDate to) {
        return signedSales(identity, from, to).subtract(returnAmount(identity, from, to));
    }

    private BigDecimal receiptAmount(SalesIdentity identity, LocalDate from, LocalDate to) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(rr.reconcile_amount), 0) FROM fin_reconcile_record rr "
                        + "JOIN fin_ar a ON a.ar_no = rr.ar_no "
                        + "LEFT JOIN fin_receipt_bill b ON b.receipt_no = rr.receipt_no "
                        + "LEFT JOIN sales_receipt r ON r.receipt_no = a.source_bill "
                        + "WHERE rr.counterparty_type = 'CUSTOMER' "
                        + "AND rr.receipt_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(Date.valueOf(from), Date.valueOf(to)));
        appendReceiptOwnership(sql, args, identity);
        appendWarehouse(sql, args, "r.warehouse", identity);
        var scope = dataScope.target().warehouse("r.warehouse")
                .customer("rr.counterparty_name").build();
        return amount(sql, args, scope);
    }

    /** 应收为当前快照，与期间无关（同工作台）。 */
    private BigDecimal arBalance(SalesIdentity identity) {
        return arBalance(identity, null);
    }

    /**
     * overdueBefore 非空时只汇总正数未收且到期日早于该日的逾期应收；
     * 与应收余额共用归属、当前仓和数据范围，不允许扩大可见数据。
     */
    private BigDecimal arBalance(SalesIdentity identity, LocalDate overdueBefore) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(SUM(a.unreceived_amount), 0) FROM fin_ar a "
                        + "LEFT JOIN sales_receipt r ON r.receipt_no = a.source_bill "
                        + "LEFT JOIN sales_return_apply ra ON ra.apply_no = a.source_bill "
                        + "WHERE a.status <> 'CANCELLED'");
        List<Object> args = new ArrayList<>();
        SalesAppDashboardService.appendOwnership(sql, args, "a.salesman", "a.salesman_code", identity);
        appendWarehouse(sql, args, "COALESCE(r.warehouse, ra.warehouse)", identity);
        if (overdueBefore != null) {
            sql.append(" AND a.unreceived_amount > 0 AND a.due_date IS NOT NULL AND a.due_date < ?");
            args.add(Date.valueOf(overdueBefore));
        }
        var scope = dataScope.target().warehouse("COALESCE(r.warehouse, ra.warehouse)").customer("a.customer")
                .salesman("a.salesman", "a.salesman_code").build();
        if (scope.isDenyAll()) return BigDecimal.ZERO;
        scope.appendTo(sql, args);
        BigDecimal value = jdbc.queryForObject(sql.toString(), BigDecimal.class, args.toArray());
        return value == null ? BigDecimal.ZERO : value;
    }

    /** 上期为 0 返回 null（前端显示「—」），不返回无穷或伪 0。 */
    private static BigDecimal growthRate(BigDecimal netSales, BigDecimal previousNetSales) {
        if (previousNetSales == null || previousNetSales.signum() == 0) return null;
        return netSales.subtract(previousNetSales)
                .divide(previousNetSales, 4, RoundingMode.HALF_UP);
    }

    private BigDecimal amount(StringBuilder sql, List<Object> args,
                              DataScopeService.ScopeClause scope) {
        if (scope.isDenyAll()) return BigDecimal.ZERO;
        scope.appendTo(sql, args);
        BigDecimal value = jdbc.queryForObject(sql.toString(), BigDecimal.class, args.toArray());
        return value == null ? BigDecimal.ZERO : value;
    }

    /** 与工作台同口径的当前仓硬约束；私有复制，避免改动 SalesAppDashboardService。 */
    private static void appendWarehouse(StringBuilder sql, List<Object> args,
                                        String column, SalesIdentity identity) {
        sql.append(" AND ").append(column).append(" = ?");
        args.add(identity.warehouseName());
    }

    /** 与工作台同口径的回款归属（应收自身编号/姓名优先，再回退收款单）。 */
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

    // ============================ 趋势与榜单 ============================

    /** 近 6 个月订单额（含 0 补月，month=yyyy-MM）；与六卡同一归属/当前仓/数据范围。 */
    private List<Map<String, Object>> trend(SalesIdentity identity, LocalDate today) {
        LocalDate from = today.minusMonths(5).withDayOfMonth(1);
        StringBuilder sql = new StringBuilder(
                "SELECT EXTRACT(YEAR FROM o.bill_date) AS y, EXTRACT(MONTH FROM o.bill_date) AS m, "
                        + "COALESCE(SUM(o.amount), 0) AS amt FROM sales_order o "
                        + "WHERE o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(List.of(Date.valueOf(from), Date.valueOf(today)));
        SalesAppDashboardService.appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        appendWarehouse(sql, args, "o.warehouse", identity);
        var scope = dataScope.target().warehouse("o.warehouse").customer("o.customer")
                .salesman("o.salesman", "o.salesman_code").build();
        if (scope.isDenyAll()) return List.of();
        scope.appendTo(sql, args);
        sql.append(" GROUP BY EXTRACT(YEAR FROM o.bill_date), EXTRACT(MONTH FROM o.bill_date)");
        Map<YearMonth, BigDecimal> byMonth = jdbc.query(sql.toString(), (rs) -> {
            Map<YearMonth, BigDecimal> m = new LinkedHashMap<>();
            while (rs.next()) {
                YearMonth ym = YearMonth.of(rs.getInt("y"), rs.getInt("m"));
                m.put(ym, rs.getBigDecimal("amt"));
            }
            return m;
        }, args.toArray());

        List<Map<String, Object>> out = new ArrayList<>();
        YearMonth first = YearMonth.from(from);
        YearMonth last = YearMonth.from(today);
        for (YearMonth ym = first; !ym.isAfter(last); ym = ym.plusMonths(1)) {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("month", ym.toString());
            row.put("orderAmount", byMonth.getOrDefault(ym, BigDecimal.ZERO));
            out.add(row);
        }
        return out;
    }

    /** 客户 Top5：期内已审核订单含税金额降序；并列按客户编码稳定排序。 */
    private List<Map<String, Object>> customerTop5(SalesIdentity identity, PeriodRange range) {
        StringBuilder sql = new StringBuilder(
                "SELECT COALESCE(NULLIF(o.customer_code, ''), o.customer) AS customer_key, "
                        + "MAX(o.customer) AS customer_name, COALESCE(SUM(o.amount), 0) AS amt, "
                        + "COUNT(*) AS order_cnt FROM sales_order o "
                        + "WHERE o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(
                List.of(Date.valueOf(range.from()), Date.valueOf(range.to())));
        SalesAppDashboardService.appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        appendWarehouse(sql, args, "o.warehouse", identity);
        var scope = dataScope.target().warehouse("o.warehouse").customer("o.customer")
                .salesman("o.salesman", "o.salesman_code").build();
        if (scope.isDenyAll()) return List.of();
        scope.appendTo(sql, args);
        sql.append(" GROUP BY COALESCE(NULLIF(o.customer_code, ''), o.customer) "
                + "ORDER BY amt DESC, customer_key ASC LIMIT 5");
        return jdbc.query(sql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("customerCode", rs.getString("customer_key"));
            row.put("customerName", rs.getString("customer_name"));
            row.put("orderCount", rs.getInt("order_cnt"));
            row.put("amount", rs.getBigDecimal("amt"));
            return row;
        }, args.toArray());
    }

    /** 商品 Top5：期内已审核订单明细含税金额降序；并列按商品编码稳定排序。 */
    private List<Map<String, Object>> goodsTop5(SalesIdentity identity, PeriodRange range) {
        StringBuilder sql = new StringBuilder(
                "SELECT d.goods_code, MAX(d.goods_name) AS goods_name, "
                        + "COALESCE(SUM(d.amount), 0) AS amt, COALESCE(SUM(d.qty), 0) AS qty "
                        + "FROM sales_order_detail d "
                        + "JOIN sales_order o ON o.order_id = d.order_id "
                        + "WHERE o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ?");
        List<Object> args = new ArrayList<>(
                List.of(Date.valueOf(range.from()), Date.valueOf(range.to())));
        SalesAppDashboardService.appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        appendWarehouse(sql, args, "o.warehouse", identity);
        var scope = dataScope.target().warehouse("o.warehouse").customer("o.customer")
                .salesman("o.salesman", "o.salesman_code").build();
        if (scope.isDenyAll()) return List.of();
        scope.appendTo(sql, args);
        sql.append(" GROUP BY d.goods_code ORDER BY amt DESC, d.goods_code ASC LIMIT 5");
        return jdbc.query(sql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("goodsCode", rs.getString("goods_code"));
            row.put("goodsName", rs.getString("goods_name"));
            row.put("totalQty", rs.getBigDecimal("qty"));
            row.put("amount", rs.getBigDecimal("amt"));
            return row;
        }, args.toArray());
    }

    private record PeriodRange(LocalDate from, LocalDate to) {}
}
