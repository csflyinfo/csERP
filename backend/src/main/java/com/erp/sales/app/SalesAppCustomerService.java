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
import java.sql.Timestamp;
import java.time.DayOfWeek;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** 客户分页、搜索与列表卡片聚合；归属、订单和应收均在数据库内过滤，避免内存分页漏权。 */
@Service
public class SalesAppCustomerService {

    private static final Map<String, String> MASK_FIELDS = Map.of(
            "monthOrderAmount", "VIEW_SALE_AMOUNT",
            "arBalance", "VIEW_AR_BALANCE",
            "overdueAmount", "VIEW_AR_BALANCE",
            "mobile", "VIEW_CUSTOMER_MOBILE");
    private static final Map<String, String> DETAIL_MASK_FIELDS = Map.of(
            "arBalance", "VIEW_AR_BALANCE",
            "overdueAmount", "VIEW_AR_BALANCE",
            "advanceBalance", "VIEW_PRE_RECEIVED",
            "creditLimit", "VIEW_CREDIT_LIMIT",
            "availableCredit", "VIEW_CREDIT_LIMIT",
            "amount", "VIEW_SALE_AMOUNT",
            "averagePrice", "VIEW_SALE_PRICE",
            // 最近往来收款行金额与收款记录页同口径（VIEW_FUND_FLOW），
            // 不复用 "amount"（那是销售订单金额口径 VIEW_SALE_AMOUNT）。
            "receiptAmount", "VIEW_FUND_FLOW",
            "mobile", "VIEW_CUSTOMER_MOBILE",
            "contactMobile", "VIEW_CUSTOMER_MOBILE");

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final DataScopeService dataScope;
    private final FieldMasker fieldMasker;

    public SalesAppCustomerService(JdbcTemplate jdbc, SalesAppContext context,
                                   DataScopeService dataScope, FieldMasker fieldMasker) {
        this.jdbc = jdbc;
        this.context = context;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
    }

    public PageResult<Map<String, Object>> page(PageRequest request) {
        return page(request, LocalDate.now());
    }

    PageResult<Map<String, Object>> page(PageRequest request, LocalDate today) {
        SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        String quick = text(filters.get("quick"), "ALL").toUpperCase();
        if (!List.of("ALL", "NO", "OD", "NV", "V").contains(quick)) {
            throw new IllegalArgumentException("不支持的客户快捷筛选：" + quick);
        }
        String sort = text(filters.get("sort"), "LAST").toUpperCase();
        if (!List.of("LAST", "DIST").contains(sort)) {
            throw new IllegalArgumentException("不支持的客户排序方式：" + sort);
        }
        String orderStatus = text(filters.get("orderStatus"), "").toUpperCase();
        if (!orderStatus.isEmpty()
                && !List.of("M_NO", "M_YES", "W_NO", "W_YES").contains(orderStatus)) {
            throw new IllegalArgumentException("不支持的下单情况筛选：" + orderStatus);
        }

        QueryPart base = baseQuery(identity, filters, today);
        ListSummary baseSummary = summarize(base);
        QueryPart filtered = new QueryPart(new StringBuilder(base.sql), new ArrayList<>(base.args));
        switch (quick) {
            case "OD" -> filtered.sql.append(" AND COALESCE(o.today_ordered, 0) = 1");
            case "NO" -> filtered.sql.append(" AND COALESCE(o.today_ordered, 0) = 0");
            case "V" -> filtered.sql.append(" AND COALESCE(v.visited_today, 0) = 1");
            case "NV" -> filtered.sql.append(" AND COALESCE(v.visited_today, 0) = 0");
            default -> { }
        }
        ListSummary filteredSummary = summarize(filtered);

        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        String distanceExpression = "NULL";
        List<Object> selectArgs = new ArrayList<>();
        String orderBy;
        String planPriority = List.of("NV", "V").contains(quick)
                ? "CASE WHEN COALESCE(p.planned_today, 0) = 1 THEN 0 ELSE 1 END, " : "";
        if ("DIST".equals(sort)) {
            Double latitude = decimal(filters.get("latitude"));
            Double longitude = decimal(filters.get("longitude"));
            if (latitude == null || longitude == null) {
                throw new IllegalArgumentException("距离排序需要当前定位，请先允许定位权限");
            }
            distanceExpression = "CASE WHEN c.latitude IS NULL OR c.longitude IS NULL THEN NULL "
                    + "ELSE 6371 * 2 * ASIN(SQRT(LEAST(1, "
                    + "POWER(SIN(RADIANS(c.latitude - ?) / 2), 2) "
                    + "+ COS(RADIANS(?)) * COS(RADIANS(c.latitude)) "
                    + "* POWER(SIN(RADIANS(c.longitude - ?) / 2), 2)))) END";
            selectArgs.add(latitude);
            selectArgs.add(latitude);
            selectArgs.add(longitude);
            orderBy = " ORDER BY " + planPriority
                    + "CASE WHEN c.latitude IS NULL OR c.longitude IS NULL "
                    + "THEN 1 ELSE 0 END, distance_km ASC, c.customer_code ASC";
        } else {
            orderBy = " ORDER BY " + planPriority
                    + "CASE WHEN o.last_order_date IS NULL THEN 1 ELSE 0 END, "
                    + "o.last_order_date DESC, c.customer_code ASC";
        }

        StringBuilder dataSql = new StringBuilder(
                "SELECT c.customer_id, c.customer_code, c.customer_name, c.channel_type, "
                        + "c.contact_name, c.mobile, c.territory, c.route_line, c.salesman, "
                        + "c.salesman_code, c.customer_level, c.credit_limit, c.longitude, c.latitude, "
                        + "COALESCE(NULLIF(c.address_detail, ''), NULLIF(c.shipping_address, ''), "
                        + "(SELECT ca.detail_address FROM base_customer_address ca "
                        + "WHERE ca.customer_code = c.customer_code AND ca.status = 'NORMAL' "
                        + "ORDER BY ca.is_default DESC, ca.sort_order ASC, ca.address_id ASC LIMIT 1)) "
                        + "AS address_detail, c.shipping_address, o.last_order_date, "
                        + "COALESCE(o.month_order_amount, 0) AS month_order_amount, "
                        + "COALESCE(o.today_ordered, 0) AS today_ordered, "
                        + "COALESCE(a.ar_balance, 0) AS ar_balance, "
                        + "COALESCE(a.overdue_amount, 0) AS overdue_amount, "
                        + "COALESCE(v.visited_today, 0) AS visited_today, "
                        + "COALESCE(p.planned_today, 0) AS planned_today, "
                        + distanceExpression + " AS distance_km ");
        dataSql.append(filtered.sql).append(orderBy).append(" LIMIT ? OFFSET ?");
        List<Object> dataArgs = new ArrayList<>(selectArgs);
        dataArgs.addAll(filtered.args);
        dataArgs.add(pageSize);
        dataArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> records = jdbc.query(dataSql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("customerId", rs.getString("customer_id"));
            row.put("customerCode", rs.getString("customer_code"));
            row.put("customerName", rs.getString("customer_name"));
            row.put("channelType", rs.getString("channel_type"));
            row.put("contactName", rs.getString("contact_name"));
            row.put("mobile", rs.getString("mobile"));
            row.put("territory", rs.getString("territory"));
            row.put("routeLine", rs.getString("route_line"));
            row.put("salesman", rs.getString("salesman"));
            row.put("salesmanCode", rs.getString("salesman_code"));
            row.put("customerLevel", rs.getString("customer_level"));
            row.put("creditLimit", rs.getBigDecimal("credit_limit"));
            row.put("longitude", rs.getBigDecimal("longitude"));
            row.put("latitude", rs.getBigDecimal("latitude"));
            row.put("addressDetail", rs.getString("address_detail"));
            row.put("shippingAddress", rs.getString("shipping_address"));
            Date lastOrder = rs.getDate("last_order_date");
            row.put("lastOrderDate", lastOrder == null ? null : lastOrder.toLocalDate().toString());
            row.put("monthOrderAmount", rs.getBigDecimal("month_order_amount"));
            row.put("todayOrdered", rs.getInt("today_ordered") == 1);
            row.put("arBalance", rs.getBigDecimal("ar_balance"));
            row.put("overdueAmount", rs.getBigDecimal("overdue_amount"));
            row.put("distanceKm", rs.getBigDecimal("distance_km"));
            row.put("visitedToday", rs.getInt("visited_today") == 1);
            row.put("plannedToday", rs.getInt("planned_today") == 1);
            row.put("hasLocation", rs.getBigDecimal("longitude") != null
                    && rs.getBigDecimal("latitude") != null);
            return row;
        }, dataArgs.toArray());
        fieldMasker.mask(records, MASK_FIELDS);

        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("all", baseSummary.total());
        summary.put("orderedToday", baseSummary.orderedToday());
        summary.put("notOrderedToday", baseSummary.total() - baseSummary.orderedToday());
        summary.put("visitedToday", baseSummary.visitedToday());
        summary.put("notVisitedToday", baseSummary.total() - baseSummary.visitedToday());
        summary.put("unlocated", filteredSummary.unlocated());
        return new PageResult<>(records, pageNo, pageSize, filteredSummary.total(), summary);
    }

    /** 高级筛选选项同样受本人归属和数据范围约束，不能暴露其他业务员客户档案。 */
    public Map<String, Object> filterOptions() {
        SalesIdentity identity = context.requireIdentity();
        QueryPart base = baseQuery(identity, Map.of(), LocalDate.now());
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("territories", distinctOptions(base, "territory"));
        result.put("channelTypes", distinctOptions(base, "channel_type"));
        result.put("customerLevels", distinctOptions(base, "customer_level"));
        result.put("salesmen", distinctOptions(base, "salesman"));
        return result;
    }

    private List<String> distinctOptions(QueryPart base, String column) {
        Set<String> values = new LinkedHashSet<>();
        jdbc.query("SELECT DISTINCT c." + column + " AS option_value " + base.sql
                        + " ORDER BY option_value",
                rs -> {
                    String value = rs.getString("option_value");
                    if (value != null && !value.trim().isEmpty()) values.add(value.trim());
                }, base.args.toArray());
        return List.copyOf(values);
    }

    /**
     * APP 客户读取的唯一归属入口。客户主档是当前快照，不能用历史单据归属替代；
     * 查无记录与越权统一返回同一业务错误，避免探测其他客户档案。
     */
    public Map<String, Object> requireOwnedCustomer(String customerCode) {
        String code = customerCode == null ? "" : customerCode.trim();
        if (code.isEmpty()) throw new IllegalArgumentException("客户编码不能为空");
        SalesIdentity identity = context.requireIdentity();
        StringBuilder sql = new StringBuilder(
                "SELECT c.customer_id, c.customer_code, c.customer_name, c.channel_type, "
                        + "c.contact_name, c.mobile, c.territory, c.route_line, c.salesman, "
                        + "c.salesman_code, c.customer_level, c.credit_limit, c.longitude, c.latitude, "
                        + "c.address_detail, c.shipping_address, c.settlement_type, c.term_type, c.term_days, "
                        + "c.store_photo_url "
                        + "FROM base_customer c WHERE c.customer_code = ? AND c.status = 'NORMAL' ");
        List<Object> args = new ArrayList<>();
        args.add(code);
        SalesAppDashboardService.appendOwnership(sql, args, "c.salesman", "c.salesman_code", identity);
        var scope = dataScope.target().customer("c.customer_name")
                .salesman("c.salesman", "c.salesman_code").archiveMode().build();
        if (scope.isDenyAll()) {
            sql.append(" AND 1 = 0");
        } else {
            scope.appendTo(sql, args);
        }
        List<Map<String, Object>> rows = jdbc.query(sql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("customerId", rs.getString("customer_id"));
            row.put("customerCode", rs.getString("customer_code"));
            row.put("customerName", rs.getString("customer_name"));
            row.put("channelType", rs.getString("channel_type"));
            row.put("contactName", rs.getString("contact_name"));
            row.put("mobile", rs.getString("mobile"));
            row.put("territory", rs.getString("territory"));
            row.put("routeLine", rs.getString("route_line"));
            row.put("salesman", rs.getString("salesman"));
            row.put("salesmanCode", rs.getString("salesman_code"));
            row.put("customerLevel", rs.getString("customer_level"));
            row.put("creditLimit", rs.getBigDecimal("credit_limit"));
            row.put("longitude", rs.getBigDecimal("longitude"));
            row.put("latitude", rs.getBigDecimal("latitude"));
            row.put("addressDetail", rs.getString("address_detail"));
            row.put("shippingAddress", rs.getString("shipping_address"));
            row.put("settlementType", rs.getString("settlement_type"));
            row.put("termType", rs.getString("term_type"));
            row.put("termDays", rs.getInt("term_days"));
            row.put("storePhotoUrl", rs.getString("store_photo_url"));
            return row;
        }, args.toArray());
        if (rows.size() != 1) throw new IllegalArgumentException("客户不存在或不属于当前业务员");
        return rows.get(0);
    }

    public Map<String, Object> detail(String customerCode) {
        return detail(customerCode, LocalDate.now());
    }

    Map<String, Object> detail(String customerCode, LocalDate today) {
        Map<String, Object> result = new LinkedHashMap<>(requireOwnedCustomer(customerCode));
        SalesIdentity identity = context.requireIdentity();
        String code = (String) result.get("customerCode");

        StringBuilder accountSql = new StringBuilder(
                "SELECT COALESCE((SELECT a.advance_balance FROM fin_customer_account a "
                        + "WHERE a.customer_code = ?), 0) AS advance_balance, "
                        + "COALESCE(SUM(ar.unreceived_amount), 0) AS ar_balance, "
                        + "COALESCE(SUM(CASE WHEN ar.due_date < ? AND ar.unreceived_amount > 0 "
                        + "THEN ar.unreceived_amount ELSE 0 END), 0) AS overdue_amount "
                        + "FROM fin_ar ar LEFT JOIN sales_receipt r ON r.receipt_no = ar.source_bill "
                        + "LEFT JOIN sales_return_apply ra ON ra.apply_no = ar.source_bill "
                        + "WHERE ar.status <> 'CANCELLED' "
                        + "AND COALESCE(r.customer_code, ra.customer_code) = ? ");
        List<Object> accountArgs = new ArrayList<>(List.of(code, Date.valueOf(today), code));
        SalesAppDashboardService.appendOwnership(accountSql, accountArgs,
                "ar.salesman", "ar.salesman_code", identity);
        accountSql.append(" AND COALESCE(r.warehouse, ra.warehouse) = ?");
        accountArgs.add(identity.warehouseName());
        Map<String, Object> account = jdbc.queryForObject(accountSql.toString(),
                (rs, rowNum) -> Map.of(
                        "arBalance", rs.getBigDecimal("ar_balance"),
                        "advanceBalance", rs.getBigDecimal("advance_balance"),
                        "overdueAmount", rs.getBigDecimal("overdue_amount")),
                accountArgs.toArray());
        result.putAll(account);
        BigDecimal creditLimit = (BigDecimal) result.get("creditLimit");
        BigDecimal arBalance = (BigDecimal) result.get("arBalance");
        boolean creditControlled = creditLimit != null && creditLimit.signum() > 0;
        result.put("creditControlled", creditControlled);
        result.put("availableCredit", creditControlled
                ? creditLimit.subtract(arBalance).max(BigDecimal.ZERO) : null);

        result.put("addresses", jdbc.query(
                "SELECT address_id, address_name, contact_name, contact_mobile, province, city, district, "
                        + "detail_address, longitude, latitude, is_default, sort_order, remark "
                        + "FROM base_customer_address WHERE customer_code = ? AND status = 'NORMAL' "
                        + "ORDER BY is_default DESC, sort_order ASC, address_id ASC",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("addressId", rs.getString("address_id"));
                    row.put("addressName", rs.getString("address_name"));
                    row.put("contactName", rs.getString("contact_name"));
                    row.put("contactMobile", rs.getString("contact_mobile"));
                    row.put("province", rs.getString("province"));
                    row.put("city", rs.getString("city"));
                    row.put("district", rs.getString("district"));
                    row.put("detailAddress", rs.getString("detail_address"));
                    row.put("longitude", rs.getBigDecimal("longitude"));
                    row.put("latitude", rs.getBigDecimal("latitude"));
                    row.put("isDefault", rs.getInt("is_default") == 1);
                    row.put("sortOrder", rs.getInt("sort_order"));
                    row.put("remark", rs.getString("remark"));
                    return row;
                }, code));

        StringBuilder recentSql = new StringBuilder(
                "SELECT o.order_id, o.order_no, o.bill_date, o.create_time, o.status, "
                        + "o.outbound_status, o.delivery_type, o.amount FROM sales_order o "
                        + "WHERE o.customer_code = ? AND o.warehouse = ? ");
        List<Object> recentArgs = new ArrayList<>(List.of(code, identity.warehouseName()));
        SalesAppDashboardService.appendOwnership(recentSql, recentArgs,
                "o.salesman", "o.salesman_code", identity);
        recentSql.append(" ORDER BY o.create_time DESC, o.order_id DESC LIMIT 5");
        result.put("recentOrders", jdbc.query(recentSql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("orderId", rs.getString("order_id"));
            row.put("orderNo", rs.getString("order_no"));
            Date billDate = rs.getDate("bill_date");
            row.put("billDate", billDate == null ? null : billDate.toLocalDate().toString());
            var createdAt = rs.getTimestamp("create_time");
            row.put("createdAt", createdAt == null ? null : createdAt.toLocalDateTime().toString());
            row.put("status", rs.getString("status"));
            row.put("outboundStatus", rs.getString("outbound_status"));
            row.put("deliveryType", rs.getString("delivery_type"));
            row.put("amount", rs.getBigDecimal("amount"));
            return row;
        }, recentArgs.toArray()));

        // 最近往来 · 收款：本人 + 当前仓（与收款记录页同口径），按登记时间倒序最多 5 条。
        result.put("recentReceipts", jdbc.query(
                "SELECT r.receipt_no, r.payment_method, r.total_amount, r.sales_app_status, "
                        + "r.receipt_date, r.create_time FROM fin_receipt_bill r "
                        + "WHERE r.business_source = 'SALES_APP' AND r.counterparty_code = ? "
                        + "AND r.salesman_code = ? AND r.warehouse_id = ? "
                        + "ORDER BY r.create_time DESC, r.receipt_no DESC LIMIT 5",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("receiptNo", rs.getString("receipt_no"));
                    row.put("paymentMethod", rs.getString("payment_method"));
                    row.put("paymentMethodText",
                            SalesAppReceiptService.paymentMethodText(rs.getString("payment_method")));
                    row.put("receiptAmount", rs.getBigDecimal("total_amount"));
                    row.put("status", rs.getString("sales_app_status"));
                    row.put("statusText",
                            SalesAppReceiptService.statusText(rs.getString("sales_app_status")));
                    Date receiptDate = rs.getDate("receipt_date");
                    row.put("receiptDate", receiptDate == null ? null : receiptDate.toLocalDate().toString());
                    var created = rs.getTimestamp("create_time");
                    row.put("createdAt", created == null ? null : created.toLocalDateTime().toString());
                    return row;
                }, code, identity.salesmanCode(), identity.warehouseId()));

        // 最近往来 · 退货：本人归属 + 当前仓（与退货记录页同口径），按登记时间倒序最多 5 条。
        StringBuilder returnSql = new StringBuilder(
                "SELECT a.apply_no, a.status, a.amount, a.create_time "
                        + "FROM sales_return_apply a WHERE a.warehouse = ? AND a.customer_code = ? ");
        List<Object> returnArgs = new ArrayList<>(List.of(identity.warehouseName(), code));
        SalesAppDashboardService.appendOwnership(returnSql, returnArgs,
                "a.salesman", "a.salesman_code", identity);
        returnSql.append(" ORDER BY a.create_time DESC, a.apply_no DESC LIMIT 5");
        result.put("recentReturns", jdbc.query(returnSql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("applyNo", rs.getString("apply_no"));
            row.put("status", rs.getString("status"));
            row.put("statusText", SalesAppReturnService.statusText(rs.getString("status")));
            row.put("amount", rs.getBigDecimal("amount"));
            var created = rs.getTimestamp("create_time");
            row.put("createdAt", created == null ? null : created.toLocalDateTime().toString());
            return row;
        }, returnArgs.toArray()));

        StringBuilder frequentSql = new StringBuilder(
                "SELECT d.goods_code, MAX(d.goods_name) AS goods_name, d.unit_name, "
                        + "SUM(d.qty) AS total_qty, SUM(d.amount) / NULLIF(SUM(d.qty), 0) AS average_price, "
                        + "COUNT(DISTINCT o.order_id) AS order_count, MAX(o.bill_date) AS last_order_date "
                        + "FROM sales_order o JOIN sales_order_detail d ON d.order_id = o.order_id "
                        + "WHERE o.customer_code = ? AND o.warehouse = ? AND o.status = 'APPROVED' "
                        + "AND o.bill_date BETWEEN ? AND ? AND d.goods_code IS NOT NULL ");
        List<Object> frequentArgs = new ArrayList<>(List.of(
                code, identity.warehouseName(), Date.valueOf(today.minusDays(89)), Date.valueOf(today)));
        SalesAppDashboardService.appendOwnership(frequentSql, frequentArgs,
                "o.salesman", "o.salesman_code", identity);
        frequentSql.append(" GROUP BY d.goods_code, d.unit_name "
                + "ORDER BY SUM(d.qty) DESC, d.goods_code ASC, d.unit_name ASC LIMIT 5");
        result.put("frequentGoods", jdbc.query(frequentSql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("goodsCode", rs.getString("goods_code"));
            row.put("goodsName", rs.getString("goods_name"));
            row.put("unitName", rs.getString("unit_name"));
            row.put("totalQty", rs.getBigDecimal("total_qty"));
            row.put("averagePrice", rs.getBigDecimal("average_price"));
            row.put("orderCount", rs.getLong("order_count"));
            Date lastOrder = rs.getDate("last_order_date");
            row.put("lastOrderDate", lastOrder == null ? null : lastOrder.toLocalDate().toString());
            return row;
        }, frequentArgs.toArray()));

        fieldMasker.mask(result, DETAIL_MASK_FIELDS);
        return result;
    }

    private QueryPart baseQuery(SalesIdentity identity, Map<String, Object> filters, LocalDate today) {
        Date currentDate = Date.valueOf(today);
        Date monthStart = Date.valueOf(today.withDayOfMonth(1));
        Date weekStart = Date.valueOf(today.with(DayOfWeek.MONDAY));
        StringBuilder sql = new StringBuilder(
                "FROM base_customer c "
                        + "LEFT JOIN (SELECT o.customer_code, MAX(o.bill_date) AS last_order_date, "
                        + "SUM(CASE WHEN o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ? "
                        + "THEN o.amount ELSE 0 END) AS month_order_amount, "
                        + "MAX(CASE WHEN o.bill_date = ? AND o.status IN ('PENDING', 'APPROVED') "
                        + "THEN 1 ELSE 0 END) AS today_ordered, "
                        + "MAX(CASE WHEN o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ? "
                        + "THEN 1 ELSE 0 END) AS month_ordered, "
                        + "MAX(CASE WHEN o.status = 'APPROVED' AND o.bill_date BETWEEN ? AND ? "
                        + "THEN 1 ELSE 0 END) AS week_ordered "
                        + "FROM sales_order o WHERE 1 = 1 ");
        List<Object> args = new ArrayList<>(List.of(monthStart, currentDate, currentDate,
                monthStart, currentDate, weekStart, currentDate));
        SalesAppDashboardService.appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        sql.append(" AND o.warehouse = ? GROUP BY o.customer_code) o ON o.customer_code = c.customer_code ");
        args.add(identity.warehouseName());

        sql.append("LEFT JOIN (SELECT COALESCE(r.customer_code, ra.customer_code) AS customer_code, "
                + "SUM(a.unreceived_amount) AS ar_balance, "
                + "SUM(CASE WHEN a.due_date < ? AND a.unreceived_amount > 0 "
                + "THEN a.unreceived_amount ELSE 0 END) AS overdue_amount "
                + "FROM fin_ar a LEFT JOIN sales_receipt r ON r.receipt_no = a.source_bill "
                + "LEFT JOIN sales_return_apply ra ON ra.apply_no = a.source_bill "
                + "WHERE a.status <> 'CANCELLED' ");
        args.add(currentDate);
        SalesAppDashboardService.appendOwnership(sql, args, "a.salesman", "a.salesman_code", identity);
        sql.append(" AND COALESCE(r.warehouse, ra.warehouse) = ? "
                + "GROUP BY COALESCE(r.customer_code, ra.customer_code)) a ON a.customer_code = c.customer_code ");
        args.add(identity.warehouseName());

        sql.append("LEFT JOIN (SELECT v.customer_code, 1 AS visited_today FROM sales_visit_record v "
                + "WHERE v.salesman_code = ? AND v.valid_visit = 1 "
                + "AND v.checkin_time >= ? AND v.checkin_time < ? GROUP BY v.customer_code) v "
                + "ON v.customer_code = c.customer_code ");
        args.add(identity.salesmanCode());
        args.add(Timestamp.valueOf(today.atStartOfDay()));
        args.add(Timestamp.valueOf(today.plusDays(1).atStartOfDay()));

        sql.append("LEFT JOIN (SELECT i.customer_code, 1 AS planned_today FROM sales_visit_plan p0 "
                + "JOIN sales_visit_plan_item i ON i.plan_id = p0.plan_id "
                + "WHERE p0.salesman_code = ? AND p0.plan_date = ? GROUP BY i.customer_code) p "
                + "ON p.customer_code = c.customer_code ");
        args.add(identity.salesmanCode());
        args.add(currentDate);

        sql.append("WHERE c.status = 'NORMAL' ");
        SalesAppDashboardService.appendOwnership(sql, args, "c.salesman", "c.salesman_code", identity);
        var scope = dataScope.target().customer("c.customer_name")
                .salesman("c.salesman", "c.salesman_code").archiveMode().build();
        if (scope.isDenyAll()) {
            sql.append(" AND 1 = 0");
        } else {
            scope.appendTo(sql, args);
        }

        String keyword = requestKeyword(filters);
        if (!keyword.isEmpty()) {
            sql.append(" AND (c.customer_name LIKE ? OR c.customer_code LIKE ? "
                    + "OR c.mobile LIKE ? OR c.contact_name LIKE ?)");
            String like = "%" + keyword + "%";
            args.add(like);
            args.add(like);
            args.add(like);
            args.add(like);
        }
        appendInFilter(sql, args, "c.territory", filters.get("territory"));
        appendInFilter(sql, args, "c.channel_type", filters.get("channelType"));
        appendInFilter(sql, args, "c.customer_level", filters.get("customerLevel"));
        appendInFilter(sql, args, "c.salesman", filters.get("salesman"));
        String orderStatus = text(filters.get("orderStatus"), "").toUpperCase();
        switch (orderStatus) {
            case "M_YES" -> sql.append(" AND COALESCE(o.month_ordered, 0) = 1");
            case "M_NO" -> sql.append(" AND COALESCE(o.month_ordered, 0) = 0");
            case "W_YES" -> sql.append(" AND COALESCE(o.week_ordered, 0) = 1");
            case "W_NO" -> sql.append(" AND COALESCE(o.week_ordered, 0) = 0");
            default -> { }
        }
        return new QueryPart(sql, args);
    }

    private ListSummary summarize(QueryPart query) {
        String sql = "SELECT COUNT(*) AS total_count, "
                + "COALESCE(SUM(CASE WHEN COALESCE(o.today_ordered, 0) = 1 THEN 1 ELSE 0 END), 0) "
                + "AS ordered_count, "
                + "COALESCE(SUM(CASE WHEN COALESCE(v.visited_today, 0) = 1 THEN 1 ELSE 0 END), 0) "
                + "AS visited_count, "
                + "COALESCE(SUM(CASE WHEN c.longitude IS NULL OR c.latitude IS NULL "
                + "THEN 1 ELSE 0 END), 0) AS unlocated_count " + query.sql;
        return jdbc.queryForObject(sql, (rs, rowNum) -> new ListSummary(
                rs.getLong("total_count"), rs.getLong("ordered_count"),
                rs.getLong("visited_count"), rs.getLong("unlocated_count")), query.args.toArray());
    }

    private static void appendInFilter(StringBuilder sql, List<Object> args,
                                       String column, Object raw) {
        List<String> values = values(raw);
        if (values.isEmpty()) return;
        sql.append(" AND ").append(column).append(" IN (")
                .append(String.join(", ", values.stream().map(v -> "?").toList())).append(")");
        args.addAll(values);
    }

    private static List<String> values(Object raw) {
        if (raw == null) return List.of();
        if (raw instanceof List<?> list) {
            return list.stream().map(String::valueOf).map(String::trim)
                    .filter(v -> !v.isEmpty()).distinct().toList();
        }
        String value = String.valueOf(raw).trim();
        if (value.isEmpty()) return List.of();
        return List.of(value.split(",")).stream().map(String::trim)
                .filter(v -> !v.isEmpty()).distinct().toList();
    }

    private static String requestKeyword(Map<String, Object> filters) {
        Object keyword = filters.get("keyword");
        if (keyword == null) keyword = filters.get("_keyword");
        return keyword == null ? "" : String.valueOf(keyword).trim();
    }

    private static String text(Object value, String fallback) {
        String text = value == null ? "" : String.valueOf(value).trim();
        return text.isEmpty() ? fallback : text;
    }

    private static Double decimal(Object value) {
        if (value == null || String.valueOf(value).isBlank()) return null;
        if (value instanceof Number number) return number.doubleValue();
        try {
            return new BigDecimal(String.valueOf(value)).doubleValue();
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException("定位坐标格式不正确");
        }
    }

    private record QueryPart(StringBuilder sql, List<Object> args) {}
    private record ListSummary(long total, long orderedToday, long visitedToday, long unlocated) {}
}
