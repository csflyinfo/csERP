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
import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** 本人当前仓订单及真实履约时间线；自提与配送分支明确分离。 */
@Service
public class SalesAppOrderQueryService {

    private static final Map<String, String> MASK_FIELDS = Map.ofEntries(
            Map.entry("amount", "VIEW_SALE_AMOUNT"),
            Map.entry("price", "VIEW_SALE_PRICE"),
            Map.entry("deliverAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("signAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("rejectAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("returnAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("requestedAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("paidAmount", "VIEW_AR_BALANCE"),
            Map.entry("unpaidAmount", "VIEW_AR_BALANCE"),
            Map.entry("outboundAmount", "VIEW_SALE_AMOUNT"),
            Map.entry("arAmount", "VIEW_AR_BALANCE"),
            Map.entry("receivedAmount", "VIEW_AR_BALANCE"),
            Map.entry("unreceivedAmount", "VIEW_AR_BALANCE"),
            Map.entry("reconcileAmount", "VIEW_AR_BALANCE"));

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final DataScopeService dataScope;
    private final FieldMasker fieldMasker;

    public SalesAppOrderQueryService(JdbcTemplate jdbc, SalesAppContext context,
                                     DataScopeService dataScope, FieldMasker fieldMasker) {
        this.jdbc = jdbc;
        this.context = context;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
    }

    public PageResult<Map<String, Object>> page(PageRequest request) {
        SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        QueryPart inner = innerQuery(identity, filters, null);
        String quick = text(filters.get("quick"), "ALL").toUpperCase(Locale.ROOT);
        String quickCondition = quickCondition(quick);
        Long total = jdbc.queryForObject("SELECT COUNT(*) FROM (" + inner.sql + ") q WHERE 1=1"
                + quickCondition, Long.class, inner.args.toArray());
        Map<String, Long> statusCounts = new LinkedHashMap<>();
        jdbc.query("SELECT q.progress_code, COUNT(*) AS row_count FROM (" + inner.sql
                        + ") q GROUP BY q.progress_code", rs -> {
                    statusCounts.put(rs.getString("progress_code"), rs.getLong("row_count"));
                }, inner.args.toArray());

        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        List<Object> args = new ArrayList<>(inner.args);
        args.add(pageSize);
        args.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> records = jdbc.query("SELECT * FROM (" + inner.sql + ") q WHERE 1=1"
                        + quickCondition + " ORDER BY q.create_time DESC, q.order_id DESC LIMIT ? OFFSET ?",
                (rs, rowNum) -> mapHead(rs), args.toArray());
        if (inner.goodsRestricted()) {
            records.forEach(SalesAppOrderQueryService::hideWholeOrderAmounts);
        }
        fieldMasker.mask(records, MASK_FIELDS);
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total,
                Map.of("statusCounts", statusCounts, "warehouseName", identity.warehouseName()));
    }

    public Map<String, Object> detail(String orderKey) {
        SalesIdentity identity = context.requireIdentity();
        String key = text(orderKey);
        if (key.isEmpty()) throw new IllegalArgumentException("订单号不能为空");
        QueryPart inner = innerQuery(identity, Map.of(), key);
        List<Map<String, Object>> heads = jdbc.query("SELECT * FROM (" + inner.sql + ") q LIMIT 1",
                (rs, rowNum) -> mapHead(rs), inner.args.toArray());
        if (heads.isEmpty()) throw new IllegalArgumentException("订单不存在或不属于当前业务员");
        Map<String, Object> result = new LinkedHashMap<>(heads.get(0));
        String orderId = (String) result.get("orderId");
        String orderNo = (String) result.get("orderNo");
        String deliveryType = (String) result.get("deliveryType");

        var scope = orderScope();
        StringBuilder detailSql = new StringBuilder(
                "SELECT d.detail_id, d.goods_code, d.goods_name, d.unit_name, d.unit_level, "
                        + "d.convert_qty, d.qty, d.base_qty, d.price, d.amount, d.tax_rate, d.remark "
                        + "FROM sales_order_detail d WHERE d.order_id = ?");
        List<Object> detailArgs = new ArrayList<>();
        detailArgs.add(orderId);
        if (scope.isGoodsRestricted()) {
            detailSql.append(" AND ");
            scope.appendGoodsCodeCondition("d.goods_code", detailSql, detailArgs);
        }
        detailSql.append(" ORDER BY d.detail_id");
        result.put("details", jdbc.query(detailSql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("detailId", rs.getString("detail_id"));
            row.put("goodsCode", rs.getString("goods_code"));
            row.put("goodsName", rs.getString("goods_name"));
            row.put("unitName", rs.getString("unit_name"));
            row.put("unitLevel", rs.getInt("unit_level"));
            row.put("convertQty", rs.getBigDecimal("convert_qty"));
            row.put("qty", rs.getBigDecimal("qty"));
            row.put("baseQty", rs.getBigDecimal("base_qty"));
            row.put("price", rs.getBigDecimal("price"));
            row.put("amount", rs.getBigDecimal("amount"));
            row.put("taxRate", rs.getString("tax_rate"));
            row.put("remark", rs.getString("remark"));
            return row;
        }, detailArgs.toArray()));
        result.put("address", currentAddress((String) result.get("customerCode")));

        List<Map<String, Object>> outbounds = outbounds(orderNo);
        List<Map<String, Object>> receipts = receipts(orderNo);
        List<Map<String, Object>> returns = returns(orderNo);
        List<Map<String, Object>> receivables = receivables(receipts);
        if (inner.goodsRestricted()) {
            hideWholeOrderAmounts(result);
            hideWholeDocumentAmounts(outbounds, "amount");
            hideWholeDocumentAmounts(receipts, "deliverAmount", "signAmount", "rejectAmount");
            hideWholeDocumentAmounts(returns, "requestedAmount", "returnAmount");
            hideWholeDocumentAmounts(receivables, "arAmount", "receivedAmount", "unreceivedAmount");
            receivables.forEach(ar -> {
                @SuppressWarnings("unchecked")
                List<Map<String, Object>> records = (List<Map<String, Object>>) ar.get("reconciliations");
                hideWholeDocumentAmounts(records, "reconcileAmount");
            });
            result.put("partialAmounts", true);
        } else {
            result.put("partialAmounts", false);
        }
        result.put("outbounds", outbounds);
        result.put("shipments", receipts);
        result.put("returns", returns);
        result.put("receivables", receivables);
        result.put("timeline", timeline(result, outbounds, receipts, returns, receivables, deliveryType));
        result.put("progressText", progressText(result, outbounds, receipts));
        result.put("allowedActions", allowedActions(result, outbounds, receipts, inner.goodsRestricted()));
        fieldMasker.mask(result, MASK_FIELDS);
        return result;
    }

    /**
     * 订单可执行动作，按真实状态/数据范围/履约情况计算（不允许前端猜测）：
     * <ul>
     *   <li>EDIT：仅 PENDING 可改；商品范围受限（只展示部分明细）不能整单修改；已有出库单不可改。</li>
     *   <li>CANCEL：PENDING/APPROVED 可撤；已有出库单/发货单（履约已启动）不可撤。</li>
     *   <li>CHANGE_OR_CANCEL：改/撤弹层入口，enabled = 任一可用；reason 为入口不可点时的解释。</li>
     * </ul>
     * 出库单存在即覆盖了发货单（发货单由出库单生成），故撤单不重复查发货单。
     */
    private static List<Map<String, Object>> allowedActions(Map<String, Object> order,
                                                            List<Map<String, Object>> outbounds,
                                                            List<Map<String, Object>> receipts,
                                                            boolean goodsRestricted) {
        String status = text(order.get("status"));
        boolean hasOutbound = !outbounds.isEmpty() || !receipts.isEmpty();
        boolean canEdit = "PENDING".equals(status) && !goodsRestricted && !hasOutbound;
        boolean canCancel = ("PENDING".equals(status) || "APPROVED".equals(status)) && !hasOutbound;
        String editReason = !"PENDING".equals(status)
                ? "仅待审核订单可修改"
                : goodsRestricted ? "商品范围受限，仅展示部分明细，不能完整修改原单"
                : "订单已生成出库单，不允许修改";
        String cancelReason = !"PENDING".equals(status) && !"APPROVED".equals(status)
                ? "当前状态不允许撤销"
                : "订单已生成出库单或发货单，不允许撤销";
        String umbrellaReason = canEdit || canCancel ? null
                : List.of(editReason, cancelReason).stream().distinct()
                        .collect(java.util.stream.Collectors.joining("；"));
        return List.of(
                action("COPY", true, null),
                action("EDIT", canEdit, canEdit ? null : editReason),
                action("CANCEL", canCancel, canCancel ? null : cancelReason),
                action("CHANGE_OR_CANCEL", canEdit || canCancel, umbrellaReason));
    }

    /** 动作条目：enabled 恒在；reason 仅在禁用（或入口整体不可用）时出现，null 不落 key。 */
    private static Map<String, Object> action(String code, boolean enabled, String reason) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("code", code);
        map.put("enabled", enabled);
        if (reason != null) map.put("reason", reason);
        return map;
    }

    private QueryPart innerQuery(SalesIdentity identity, Map<String, Object> filters, String orderKey) {
        StringBuilder from = new StringBuilder(" FROM sales_order so WHERE so.warehouse = ?");
        List<Object> args = new ArrayList<>();
        args.add(identity.warehouseName());
        SalesAppDashboardService.appendOwnership(from, args, "so.salesman", "so.salesman_code", identity);
        var scope = orderScope();
        if (scope.isDenyAll()) from.append(" AND 1=0"); else scope.appendTo(from, args);
        if (orderKey != null) {
            from.append(" AND (so.order_id = ? OR so.order_no = ?)");
            args.add(orderKey);
            args.add(orderKey);
        }
        String customerCode = text(filters.get("customerCode"));
        if (!customerCode.isEmpty()) {
            from.append(" AND so.customer_code = ?");
            args.add(customerCode);
        }
        String keyword = text(filters.get("keyword"));
        if (keyword.isEmpty()) keyword = text(filters.get("_keyword"));
        if (!keyword.isEmpty()) {
            from.append(" AND (UPPER(so.order_no) LIKE ? OR UPPER(so.customer) LIKE ?)");
            String like = "%" + keyword.toUpperCase(Locale.ROOT) + "%";
            args.add(like);
            args.add(like);
        }
        appendDate(from, args, "so.bill_date >= ?", filters.get("dateFrom"), "开始日期");
        appendDate(from, args, "so.bill_date <= ?", filters.get("dateTo"), "结束日期");
        List<Object> selectArgs = new ArrayList<>();
        String visibleAmount = "so.amount";
        if (scope.isGoodsRestricted()) {
            StringBuilder amountSql = new StringBuilder("(SELECT COALESCE(SUM(d.amount),0) "
                    + "FROM sales_order_detail d WHERE d.order_id=so.order_id AND ");
            scope.appendGoodsCodeCondition("d.goods_code", amountSql, selectArgs);
            amountSql.append(")");
            visibleAmount = amountSql.toString();
        }
        StringBuilder sql = new StringBuilder(
                "SELECT so.order_id, so.order_no, so.customer, so.customer_code, so.salesman, so.salesman_code, "
                        + "so.warehouse, so.bill_date, so.expected_delivery_date, so.delivery_type, ")
                .append(visibleAmount).append(" AS visible_amount, ")
                .append("so.paid_amount, so.unpaid_amount, so.outbound_status, so.outbound_amount, so.status, "
                        + "so.creator_name, so.create_time, so.audit_time, so.audit_user, so.remark, ")
                .append(progressCase()).append(" AS progress_code").append(from);
        List<Object> allArgs = new ArrayList<>(selectArgs);
        allArgs.addAll(args);
        return new QueryPart(sql.toString(), allArgs, scope.isGoodsRestricted());
    }

    private DataScopeService.ScopeClause orderScope() {
        return dataScope.target().warehouse("so.warehouse").customer("so.customer")
                .salesman("so.salesman", "so.salesman_code").creator("so.creator_name")
                .goodsLines("so.order_id", "sales_order_detail", "order_id").build();
    }

    private static String progressCase() {
        return "CASE "
                + "WHEN so.status IN ('CLOSED','CANCELLED','DELETED') THEN 'CANCELLED' "
                + "WHEN so.status = 'PENDING' THEN 'PENDING' "
                + "WHEN EXISTS (SELECT 1 FROM sales_receipt r WHERE r.source_order_no=so.order_no "
                + "AND r.sign_status='部分拒收') THEN 'PARTIAL_REJECT' "
                + "WHEN EXISTS (SELECT 1 FROM sales_receipt r WHERE r.source_order_no=so.order_no "
                + "AND r.sign_status='全部拒收') THEN 'REJECTED' "
                + "WHEN EXISTS (SELECT 1 FROM sales_receipt r WHERE r.source_order_no=so.order_no "
                + "AND r.sign_status='已签收') THEN 'SIGNED' "
                + "WHEN EXISTS (SELECT 1 FROM sales_receipt r WHERE r.source_order_no=so.order_no "
                + "AND r.dispatch_status IN ('DISPATCHED','LOADED','DEPARTED','DELIVERING')) THEN 'DELIVERING' "
                + "WHEN so.delivery_type='SELF_PICKUP' AND EXISTS (SELECT 1 FROM sales_receipt r "
                + "WHERE r.source_order_no=so.order_no) THEN 'WAIT_SIGN' "
                + "ELSE 'WAIT_SHIP' END";
    }

    private static String quickCondition(String quick) {
        return switch (quick) {
            case "ALL" -> "";
            case "PENDING" -> " AND q.progress_code='PENDING'";
            case "WAIT_SHIP" -> " AND q.progress_code IN ('WAIT_SHIP','WAIT_SIGN')";
            case "DELIVERING" -> " AND q.progress_code='DELIVERING'";
            case "SIGNED" -> " AND q.progress_code IN ('SIGNED','PARTIAL_REJECT')";
            case "CANCELLED" -> " AND q.progress_code='CANCELLED'";
            default -> throw new IllegalArgumentException("不支持的订单状态筛选：" + quick);
        };
    }

    private List<Map<String, Object>> outbounds(String orderNo) {
        return jdbc.query("SELECT outbound_id, outbound_no, status, qty, amount, delivery_type, created_at "
                + "FROM sales_outbound WHERE source_order=? ORDER BY created_at, outbound_no", (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("outboundId", rs.getString("outbound_id"));
            row.put("outboundNo", rs.getString("outbound_no"));
            row.put("status", rs.getString("status"));
            row.put("qty", rs.getBigDecimal("qty"));
            row.put("amount", rs.getBigDecimal("amount"));
            row.put("deliveryType", rs.getString("delivery_type"));
            row.put("createdAt", time(rs, "created_at"));
            return row;
        }, orderNo);
    }

    private List<Map<String, Object>> receipts(String orderNo) {
        return jdbc.query("SELECT receipt_id, receipt_no, source_outbound_no, status, ar_status, receive_status, "
                + "deliver_amount, sign_amount, reject_amount, sign_status, sign_time, sign_user, driver, "
                + "dispatch_id, dispatch_status, create_time FROM sales_receipt WHERE source_order_no=? "
                + "ORDER BY create_time, receipt_no", (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("receiptId", rs.getString("receipt_id"));
            row.put("receiptNo", rs.getString("receipt_no"));
            row.put("sourceOutboundNo", rs.getString("source_outbound_no"));
            row.put("status", rs.getString("status"));
            row.put("arStatus", rs.getString("ar_status"));
            row.put("receiveStatus", rs.getString("receive_status"));
            row.put("deliverAmount", rs.getBigDecimal("deliver_amount"));
            row.put("signAmount", rs.getBigDecimal("sign_amount"));
            row.put("rejectAmount", rs.getBigDecimal("reject_amount"));
            row.put("signStatus", rs.getString("sign_status"));
            row.put("signTime", time(rs, "sign_time"));
            row.put("signUser", rs.getString("sign_user"));
            row.put("driver", rs.getString("driver"));
            row.put("dispatchId", rs.getString("dispatch_id"));
            row.put("dispatchStatus", rs.getString("dispatch_status"));
            row.put("createdAt", time(rs, "create_time"));
            return row;
        }, orderNo);
    }

    private List<Map<String, Object>> returns(String orderNo) {
        return jdbc.query("SELECT a.apply_id, a.apply_no, a.status, a.amount AS requested_amount, "
                + "a.return_amount, a.return_reason, a.create_time, a.audit_time, "
                + "i.inbound_no, i.status AS inbound_status, i.audit_time AS inbound_time "
                + "FROM sales_return_apply a LEFT JOIN sales_return_inbound i ON i.source_apply_no=a.apply_no "
                + "WHERE EXISTS (SELECT 1 FROM sales_outbound o WHERE o.source_order=? "
                + "AND (o.outbound_no=a.source_outbound_no OR EXISTS (SELECT 1 FROM sales_return_apply_detail d "
                + "WHERE d.apply_id=a.apply_id AND d.source_outbound_no=o.outbound_no))) "
                + "ORDER BY a.create_time, a.apply_no", (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("applyId", rs.getString("apply_id"));
            row.put("applyNo", rs.getString("apply_no"));
            row.put("status", rs.getString("status"));
            row.put("requestedAmount", rs.getBigDecimal("requested_amount"));
            row.put("returnAmount", rs.getBigDecimal("return_amount"));
            row.put("returnReason", rs.getString("return_reason"));
            row.put("createdAt", time(rs, "create_time"));
            row.put("auditTime", time(rs, "audit_time"));
            row.put("inboundNo", rs.getString("inbound_no"));
            row.put("inboundStatus", rs.getString("inbound_status"));
            row.put("inboundTime", time(rs, "inbound_time"));
            return row;
        }, orderNo);
    }

    private List<Map<String, Object>> receivables(List<Map<String, Object>> receipts) {
        List<Map<String, Object>> result = new ArrayList<>();
        for (Map<String, Object> receipt : receipts) {
            String receiptNo = (String) receipt.get("receiptNo");
            List<Map<String, Object>> rows = jdbc.query(
                    "SELECT ar_id, ar_no, ar_amount, received_amount, unreceived_amount, due_date, status "
                            + "FROM fin_ar WHERE source_bill=? ORDER BY ar_no", (rs, rowNum) -> {
                        Map<String, Object> row = new LinkedHashMap<>();
                        row.put("arId", rs.getString("ar_id"));
                        row.put("arNo", rs.getString("ar_no"));
                        row.put("sourceReceiptNo", receiptNo);
                        row.put("arAmount", rs.getBigDecimal("ar_amount"));
                        row.put("receivedAmount", rs.getBigDecimal("received_amount"));
                        row.put("unreceivedAmount", rs.getBigDecimal("unreceived_amount"));
                        Date dueDate = rs.getDate("due_date");
                        row.put("dueDate", dueDate == null ? null : dueDate.toLocalDate().toString());
                        row.put("status", rs.getString("status"));
                        return row;
                    }, receiptNo);
            for (Map<String, Object> ar : rows) {
                ar.put("reconciliations", jdbc.query(
                        "SELECT record_id, receipt_no, reconcile_amount, created_at FROM fin_reconcile_record "
                                + "WHERE ar_no=? OR business_no=? ORDER BY created_at, record_id", (rs, rowNum) -> {
                            Map<String, Object> record = new LinkedHashMap<>();
                            record.put("recordId", rs.getString("record_id"));
                            record.put("receiptNo", rs.getString("receipt_no"));
                            record.put("reconcileAmount", rs.getBigDecimal("reconcile_amount"));
                            record.put("createdAt", time(rs, "created_at"));
                            return record;
                        }, ar.get("arNo"), ar.get("arNo")));
            }
            result.addAll(rows);
        }
        return result;
    }

    private List<Map<String, Object>> timeline(Map<String, Object> order, List<Map<String, Object>> outbounds,
                                               List<Map<String, Object>> shipments, List<Map<String, Object>> returns,
                                               List<Map<String, Object>> receivables, String deliveryType) {
        List<Map<String, Object>> events = new ArrayList<>();
        events.add(event("SUBMITTED", "订单已提交", text(order.get("creatorName")) + " · 库存已按基本单位锁定",
                (String) order.get("createdAt"), "DONE"));
        if (order.get("auditTime") != null) {
            events.add(event("APPROVED", "订单已审核", text(order.get("auditUser"), "内勤") + " 审核通过",
                    (String) order.get("auditTime"), "DONE"));
        } else if ("PENDING".equals(order.get("status"))) {
            events.add(event("APPROVAL", "等待内勤审核", "审核通过后才会进入出库履约", null, "CURRENT"));
        }
        for (Map<String, Object> outbound : outbounds) {
            events.add(event("OUTBOUND_CREATED", "出库单已生成", text(outbound.get("outboundNo")) + " · "
                    + statusText((String) outbound.get("status")), (String) outbound.get("createdAt"), "DONE"));
        }
        for (Map<String, Object> shipment : shipments) {
            String receiptNo = text(shipment.get("receiptNo"));
            events.add(event("OUTBOUND_APPROVED", "已完成出库", receiptNo + " · 发货单已生成",
                    (String) shipment.get("createdAt"), "DONE"));
            if ("DELIVERY".equals(deliveryType)) appendDispatchEvents(events, shipment);
            if (shipment.get("signTime") != null) {
                String signStatus = text(shipment.get("signStatus"), "已签收");
                events.add(event("SIGNED", signStatus, text(shipment.get("signUser"), "客户") + " · 已登记签收/拒收结果",
                        (String) shipment.get("signTime"), "DONE"));
            } else {
                events.add(event("SIGN", "DELIVERY".equals(deliveryType) ? "等待配送签收" : "等待客户自提签收",
                        "DELIVERY".equals(deliveryType) ? "待司机送达并登记签收/拒收" : "自提单不进入 TMS 派单",
                        null, "CURRENT"));
            }
        }
        if (outbounds.isEmpty() && !"PENDING".equals(order.get("status"))
                && !"CANCELLED".equals(order.get("progressCode"))) {
            events.add(event("OUTBOUND", "待出库发货", "仓库：" + text(order.get("warehouse")), null, "CURRENT"));
        }
        for (Map<String, Object> returned : returns) {
            events.add(event("RETURN_APPLIED", "退货申请 " + text(returned.get("applyNo")),
                    statusText((String) returned.get("status")) + " · 金额详见退货记录",
                    (String) returned.get("createdAt"), "DONE"));
            if (returned.get("inboundTime") != null) {
                events.add(event("RETURN_INBOUNDED", "退货已实际入库", text(returned.get("inboundNo"))
                        + " · 按此日期扣减净销售", (String) returned.get("inboundTime"), "DONE"));
            }
        }
        for (Map<String, Object> ar : receivables) {
            @SuppressWarnings("unchecked")
            List<Map<String, Object>> records = (List<Map<String, Object>>) ar.get("reconciliations");
            for (Map<String, Object> record : records) {
                events.add(event("RECONCILED", "收款核销 " + text(record.get("receiptNo")),
                        "核销流水已入账，金额详见收款记录",
                        (String) record.get("createdAt"), "DONE"));
            }
        }
        return events;
    }

    private void appendDispatchEvents(List<Map<String, Object>> events, Map<String, Object> shipment) {
        String dispatchId = text(shipment.get("dispatchId"));
        if (dispatchId.isEmpty()) {
            if (shipment.get("signTime") == null) {
                events.add(event("DISPATCH", "等待配送调度", "发货单待 TMS 派单", null, "CURRENT"));
            }
            return;
        }
        List<Map<String, Object>> dispatches = jdbc.query(
                "SELECT dispatch_no, status, driver_name, arrange_time, depart_time FROM tms_dispatch "
                        + "WHERE dispatch_id=? LIMIT 1", (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("dispatchNo", rs.getString("dispatch_no"));
                    row.put("status", rs.getString("status"));
                    row.put("driverName", rs.getString("driver_name"));
                    row.put("arrangeTime", time(rs, "arrange_time"));
                    row.put("departTime", time(rs, "depart_time"));
                    return row;
                }, dispatchId);
        if (dispatches.isEmpty()) return;
        Map<String, Object> dispatch = dispatches.get(0);
        events.add(event("DISPATCHED", "已派单 " + text(dispatch.get("dispatchNo")),
                "司机 " + text(dispatch.get("driverName"), "待分配"), (String) dispatch.get("arrangeTime"), "DONE"));
        if (dispatch.get("departTime") != null) {
            events.add(event("DEPARTED", "司机已出发", text(dispatch.get("driverName")) + " 配送中",
                    (String) dispatch.get("departTime"), "DONE"));
        }
    }

    private String currentAddress(String customerCode) {
        List<String> addresses = jdbc.queryForList("SELECT CONCAT(COALESCE(province,''),COALESCE(city,''),"
                + "COALESCE(district,''),COALESCE(detail_address,'')) FROM base_customer_address "
                + "WHERE customer_code=? AND status='NORMAL' ORDER BY is_default DESC, sort_order, address_id LIMIT 1",
                String.class, customerCode);
        if (!addresses.isEmpty() && addresses.get(0) != null && !addresses.get(0).isBlank()) return addresses.get(0);
        List<String> fallback = jdbc.queryForList(
                "SELECT COALESCE(NULLIF(shipping_address,''),address_detail) FROM base_customer WHERE customer_code=?",
                String.class, customerCode);
        return fallback.isEmpty() ? "" : fallback.get(0);
    }

    private static String progressText(Map<String, Object> order, List<Map<String, Object>> outbounds,
                                       List<Map<String, Object>> shipments) {
        return switch (text(order.get("progressCode"))) {
            case "PENDING" -> "订单已提交，等待内勤审核";
            case "DELIVERING" -> "司机配送中";
            case "SIGNED" -> "客户已签收";
            case "PARTIAL_REJECT" -> "部分签收，部分拒收";
            case "REJECTED" -> "客户全部拒收";
            case "CANCELLED" -> "订单已关闭或取消";
            case "WAIT_SIGN" -> "备货完成，等待客户自提签收";
            default -> {
                if (outbounds.isEmpty()) yield "内勤已审核，等待出库";
                if (shipments.isEmpty()) yield "出库单已生成，等待出库审核";
                yield "已完成出库，等待配送调度";
            }
        };
    }

    private static Map<String, Object> mapHead(ResultSet rs) throws SQLException {
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("orderId", rs.getString("order_id"));
        row.put("orderNo", rs.getString("order_no"));
        row.put("customerName", rs.getString("customer"));
        row.put("customerCode", rs.getString("customer_code"));
        row.put("salesman", rs.getString("salesman"));
        row.put("salesmanCode", rs.getString("salesman_code"));
        row.put("warehouse", rs.getString("warehouse"));
        Date billDate = rs.getDate("bill_date");
        row.put("billDate", billDate == null ? null : billDate.toLocalDate().toString());
        Date expected = rs.getDate("expected_delivery_date");
        row.put("expectedDeliveryDate", expected == null ? null : expected.toLocalDate().toString());
        row.put("deliveryType", rs.getString("delivery_type"));
        row.put("amount", rs.getBigDecimal("visible_amount"));
        row.put("paidAmount", rs.getBigDecimal("paid_amount"));
        row.put("unpaidAmount", rs.getBigDecimal("unpaid_amount"));
        row.put("outboundStatus", rs.getString("outbound_status"));
        row.put("outboundAmount", rs.getBigDecimal("outbound_amount"));
        row.put("status", rs.getString("status"));
        row.put("creatorName", rs.getString("creator_name"));
        row.put("createdAt", time(rs, "create_time"));
        row.put("auditTime", time(rs, "audit_time"));
        row.put("auditUser", rs.getString("audit_user"));
        row.put("remark", rs.getString("remark"));
        row.put("progressCode", rs.getString("progress_code"));
        row.put("progressText", progressLabel(rs.getString("progress_code")));
        return row;
    }

    private static String progressLabel(String code) {
        return switch (code) {
            case "PENDING" -> "待审核";
            case "WAIT_SHIP" -> "待发货";
            case "WAIT_SIGN" -> "待签收";
            case "DELIVERING" -> "配送中";
            case "SIGNED" -> "已签收";
            case "PARTIAL_REJECT" -> "部分拒收";
            case "REJECTED" -> "全部拒收";
            case "CANCELLED" -> "已取消";
            default -> code;
        };
    }

    private static Map<String, Object> event(String code, String title, String subtitle,
                                             String time, String state) {
        Map<String, Object> event = new LinkedHashMap<>();
        event.put("code", code);
        event.put("title", title);
        event.put("subtitle", subtitle);
        event.put("time", time);
        event.put("state", state);
        return event;
    }

    private static String statusText(String status) {
        return switch (text(status)) {
            case "PENDING" -> "待审核";
            case "APPROVED" -> "已审核";
            case "INBOUNDED" -> "已入库";
            case "COMPLETED" -> "已完成";
            case "CLOSED", "CANCELLED" -> "已取消";
            default -> text(status);
        };
    }

    private static String time(ResultSet rs, String column) throws SQLException {
        Timestamp timestamp = rs.getTimestamp(column);
        return timestamp == null ? null : timestamp.toLocalDateTime().toString();
    }

    private static void appendDate(StringBuilder sql, List<Object> args, String condition,
                                   Object raw, String name) {
        String value = text(raw);
        if (value.isEmpty()) return;
        try {
            sql.append(" AND ").append(condition);
            args.add(Date.valueOf(LocalDate.parse(value)));
        } catch (DateTimeParseException ex) {
            throw new IllegalArgumentException(name + "格式不正确");
        }
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static String text(Object value, String fallback) {
        String valueText = text(value);
        return valueText.isEmpty() ? fallback : valueText;
    }

    private static void hideWholeOrderAmounts(Map<String, Object> row) {
        row.put("paidAmount", null);
        row.put("unpaidAmount", null);
        row.put("outboundAmount", null);
    }

    private static void hideWholeDocumentAmounts(List<Map<String, Object>> rows, String... keys) {
        for (Map<String, Object> row : rows) {
            for (String key : keys) row.put(key, null);
        }
    }

    private record QueryPart(String sql, List<Object> args, boolean goodsRestricted) {}
}
