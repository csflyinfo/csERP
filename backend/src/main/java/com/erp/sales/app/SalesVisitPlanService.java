package com.erp.sales.app;

import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * 轻量拜访计划（批三 §5.3，屏25/26）：今天起未来 7 天，SELF 本人自建 / ADMIN 后台代建。
 *
 * <p>边界：SELF 计划仅本人可改；日期已有 ADMIN 计划时 APP 拒绝整次保存与快速加入
 * （「该日期计划由后台代建，如需调整请联系后台」）。savePlan 整次保存幂等
 * （同一批客户重试不产生重复行）：保留已执行（VISITING/COMPLETED）明细，
 * 仅替换 PENDING 明细；同一批内客户去重后按提交顺序编 seq。
 * quickAdd 当天快速加入：客户已在计划中则无操作返回。计划不含轨迹/围栏/状态异常。</p>
 */
@Component
public class SalesVisitPlanService {

    public static final String IDEM_BIZ_TYPE_SAVE = "VISIT_PLAN_SAVE";
    private static final DateTimeFormatter DATE = DateTimeFormatter.ISO_LOCAL_DATE;
    private static final String EXECUTING = "VISITING";

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;

    public SalesVisitPlanService(JdbcTemplate jdbc, SalesAppContext context,
                                 SalesAppCustomerService customers) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
    }

    /** 今天起未来 7 天计划：无计划日期返回空 items（source 为 null）。 */
    public Map<String, Object> getPlans() {
        SalesIdentity identity = context.requireIdentity();
        LocalDate today = LocalDate.now();
        List<Map<String, Object>> days = new ArrayList<>();
        for (int i = 0; i < 7; i++) {
            LocalDate date = today.plusDays(i);
            Map<String, Object> day = new LinkedHashMap<>();
            day.put("date", date.format(DATE));
            String planId = planIdOf(identity.salesmanCode(), date);
            day.put("planId", planId);
            if (planId == null) {
                day.put("source", null);
                day.put("remark", "");
                day.put("items", List.of());
                days.add(day);
                continue;
            }
            List<Map<String, Object>> planRows = jdbc.queryForList(
                    "SELECT source, remark FROM sales_visit_plan WHERE plan_id = ?", planId);
            if (planRows.isEmpty()) {
                day.put("source", null);
                day.put("remark", "");
                day.put("items", List.of());
                days.add(day);
                continue;
            }
            day.put("source", nvl(planRows.get(0), "SOURCE", "source"));
            day.put("remark", nvl(planRows.get(0), "REMARK", "remark"));
            List<Map<String, Object>> items = jdbc.queryForList("""
                    SELECT i.item_id, i.customer_code, c.customer_name, i.planned_at, i.status,
                           i.source, i.remark, i.visit_record_id, c.shipping_address
                    FROM sales_visit_plan_item i
                    LEFT JOIN base_customer c ON c.customer_code = i.customer_code
                    WHERE i.plan_id = ? ORDER BY i.seq ASC, i.item_id ASC
                    """, planId);
            List<Map<String, Object>> outItems = new ArrayList<>();
            for (Map<String, Object> it : items) {
                Map<String, Object> item = lowerKeyed(it);
                Map<String, Object> o = new LinkedHashMap<>();
                o.put("itemId", item.get("item_id"));
                o.put("customerCode", item.get("customer_code"));
                o.put("customerName", item.get("customer_name") == null ? "" : item.get("customer_name"));
                o.put("address", item.get("shipping_address") == null ? "" : item.get("shipping_address"));
                o.put("plannedAt", item.get("planned_at") == null ? "" : item.get("planned_at"));
                o.put("status", item.get("status"));
                o.put("source", item.get("source"));
                o.put("remark", item.get("remark") == null ? "" : item.get("remark"));
                // 拜访中/已完成明细挂真实拜访记录号，供 APP 继续离店与查看结果详情
                o.put("recordId", item.get("visit_record_id") == null ? "" : item.get("visit_record_id"));
                outItems.add(o);
            }
            day.put("items", outItems);
            days.add(day);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("days", days);
        return out;
    }

    /**
     * 整次保存：日期窗口 [today, today+6]；SELF 计划可全量覆盖 PENDING 明细；
     * 保留已执行明细；已有 ADMIN 计划拒绝。
     */
    @Transactional
    public Map<String, Object> savePlan(Map<String, Object> body) {
        SalesIdentity identity = context.requireIdentity();
        LocalDate date = parseDate(body.get("date"), false);
        validateWindow(date);
        String remark = SalesAppCustomerApplyService.text(body.get("remark"));

        String planId = planIdOf(identity.salesmanCode(), date);
        if (planId != null && planSource(planId).equals("ADMIN")) {
            throw new IllegalArgumentException("该日期计划由后台代建，如需调整请联系后台");
        }

        List<Map<String, Object>> submitted = normalizeItems(body.get("items"));
        Set<String> seen = new HashSet<>();
        List<Map<String, Object>> pendingItems = new ArrayList<>();
        for (Map<String, Object> raw : submitted) {
            String code = SalesAppCustomerApplyService.text(raw.get("customerCode"));
            if (code.isEmpty() || !seen.add(code)) continue; // 空行/重复去重
            Map<String, Object> customer = customers.requireOwnedCustomer(code);
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("customerCode", code);
            item.put("customerName", customer.get("customerName") == null ? "" : customer.get("customerName"));
            item.put("plannedAt", SalesAppCustomerApplyService.text(raw.get("plannedAt")));
            item.put("remark", SalesAppCustomerApplyService.text(raw.get("remark")));
            pendingItems.add(item);
        }

        // 新计划不允许空明细；已有 SELF 计划仍可按整次保存契约清空待拜访明细。
        if (planId == null && pendingItems.isEmpty()) {
            throw new IllegalArgumentException("请至少添加一家拜访门店");
        }
        if (planId == null) {
            planId = createPlan(identity, date, "SELF", remark);
        } else {
            jdbc.update("UPDATE sales_visit_plan SET remark = ?, updated_at = CURRENT_TIMESTAMP "
                    + "WHERE plan_id = ? AND source = 'SELF'", remark, planId);
        }

        // 保留已执行明细（VISITING/COMPLETED），替换 PENDING 明细
        jdbc.update("DELETE FROM sales_visit_plan_item WHERE plan_id = ? AND status = 'PENDING'", planId);
        int maxSeq = seqMax(planId);
        List<Map<String, Object>> saved = new ArrayList<>();
        for (Map<String, Object> item : pendingItems) {
            String itemId = SalesAppCustomerApplyService.genId("PI");
            jdbc.update("""
                    INSERT INTO sales_visit_plan_item
                    (item_id, plan_id, customer_code, customer_name, seq, planned_at, status, source, remark)
                    VALUES (?, ?, ?, ?, ?, ?, 'PENDING', 'SELF', ?)
                    """,
                    itemId, planId, item.get("customerCode"), item.get("customerName"), ++maxSeq,
                    item.get("plannedAt"), item.get("remark"));
            Map<String, Object> o = new LinkedHashMap<>();
            o.put("itemId", itemId);
            o.put("customerCode", item.get("customerCode"));
            o.put("status", "PENDING");
            saved.add(o);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("date", date.format(DATE));
        out.put("itemCount", pendingItems.size());
        out.put("savedItems", saved);
        return out;
    }

    /** 当天快速加入：无计划则建 SELF 计划；客户已在计划中则无操作幂等返回。 */
    @Transactional
    public Map<String, Object> quickAdd(String customerCode) {
        SalesIdentity identity = context.requireIdentity();
        String code = SalesAppCustomerApplyService.text(customerCode);
        if (code.isEmpty()) throw new IllegalArgumentException("客户编码不能为空");
        LocalDate date = LocalDate.now();

        // 后台代建的日期不允许 APP 快速加入——先于客户归属校验，避免把「后台代建」误报成越权
        String planId = planIdOf(identity.salesmanCode(), date);
        if (planId != null && planSource(planId).equals("ADMIN")) {
            throw new IllegalArgumentException("该日期计划由后台代建，如需调整请联系后台");
        }
        Map<String, Object> customer = customers.requireOwnedCustomer(code);
        if (planId == null) planId = createPlan(identity, date, "SELF", "");

        List<Map<String, Object>> exists = jdbc.queryForList(
                "SELECT item_id FROM sales_visit_plan_item WHERE plan_id = ? AND customer_code = ?",
                planId, code);
        if (!exists.isEmpty()) {
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("itemId", exists.get(0).get("ITEM_ID") != null ? exists.get(0).get("ITEM_ID")
                    : exists.get(0).get("item_id"));
            out.put("customerCode", code);
            out.put("date", date.format(DATE));
            out.put("existed", true);
            return out;
        }
        String itemId = SalesAppCustomerApplyService.genId("PI");
        jdbc.update("""
                INSERT INTO sales_visit_plan_item
                (item_id, plan_id, customer_code, customer_name, seq, planned_at, status, source, remark)
                VALUES (?, ?, ?, ?, ?, NULL, 'PENDING', 'SELF', '')
                """,
                itemId, planId, code,
                str(customer.get("customerName")), seqMax(planId) + 1);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("itemId", itemId);
        out.put("customerCode", code);
        out.put("date", date.format(DATE));
        out.put("existed", false);
        return out;
    }

    /** 今天统计：pendingVisit = 今天 PENDING 明细数，visitTotal = 今天明细总数（首页同口径）。 */
    public Map<String, Object> todayCounts() {
        SalesIdentity identity = context.requireIdentity();
        String planId = planIdOf(identity.salesmanCode(), LocalDate.now());
        Map<String, Object> out = new LinkedHashMap<>();
        if (planId == null) {
            out.put("pendingVisit", 0);
            out.put("visitTotal", 0);
            return out;
        }
        Integer total = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_visit_plan_item WHERE plan_id = ?", Integer.class, planId);
        Integer pending = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_visit_plan_item WHERE plan_id = ? AND status = 'PENDING'",
                Integer.class, planId);
        out.put("pendingVisit", pending == null ? 0 : pending);
        out.put("visitTotal", total == null ? 0 : total);
        return out;
    }

    // ========================================================================

    /** 今日起第 n 天计划（n∈[0,6]），供签到自动确保计划项使用；返回 null 表示无计划。 */
    String planIdOf(String salesmanCode, LocalDate date) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT plan_id FROM sales_visit_plan WHERE salesman_code = ? AND plan_date = ?",
                salesmanCode, date.format(DATE));
        if (rows.isEmpty()) return null;
        Object id = rows.get(0).get("PLAN_ID");
        if (id == null) id = rows.get(0).get("plan_id");
        return id == null ? null : String.valueOf(id);
    }

    /** 供签到服务：无计划则建 SELF 计划并返回 plan_id。 */
    @Transactional
    String ensurePlan(SalesIdentity identity, LocalDate date) {
        String planId = planIdOf(identity.salesmanCode(), date);
        if (planId == null) planId = createPlan(identity, date, "SELF", "");
        return planId;
    }

    /** 供签到服务：往计划追加一个客户明细；已存在则返回现有 item_id。 */
    @Transactional
    String ensureItem(String planId, String customerCode, String customerName) {
        List<Map<String, Object>> exists = jdbc.queryForList(
                "SELECT item_id FROM sales_visit_plan_item WHERE plan_id = ? AND customer_code = ?",
                planId, customerCode);
        if (!exists.isEmpty()) {
            Object id = exists.get(0).get("ITEM_ID");
            if (id == null) id = exists.get(0).get("item_id");
            return id == null ? null : String.valueOf(id);
        }
        String itemId = SalesAppCustomerApplyService.genId("PI");
        jdbc.update("""
                INSERT INTO sales_visit_plan_item
                (item_id, plan_id, customer_code, customer_name, seq, planned_at, status, source, remark)
                VALUES (?, ?, ?, ?, ?, NULL, 'PENDING', 'SELF', '')
                """,
                itemId, planId, customerCode, customerName, seqMax(planId) + 1);
        return itemId;
    }

    private String createPlan(SalesIdentity identity, LocalDate date, String source, String remark) {
        String planId = SalesAppCustomerApplyService.genId("VP");
        jdbc.update("""
                INSERT INTO sales_visit_plan
                (plan_id, salesman_code, salesman_name, plan_date, source, remark, created_by)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                planId, identity.salesmanCode(), identity.salesmanName(), date.format(DATE),
                source, remark, identity.employeeId());
        return planId;
    }

    private String planSource(String planId) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT source FROM sales_visit_plan WHERE plan_id = ?", planId);
        if (rows.isEmpty()) return "";
        Object v = rows.get(0).get("SOURCE");
        if (v == null) v = rows.get(0).get("source");
        return v == null ? "" : String.valueOf(v);
    }

    private int seqMax(String planId) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT COALESCE(MAX(seq), 0) AS mx FROM sales_visit_plan_item WHERE plan_id = ?", planId);
        if (rows.isEmpty()) return 0;
        Object v = rows.get(0).get("MX");
        if (v == null) v = rows.get(0).get("mx");
        if (v == null) return 0;
        try {
            return Integer.parseInt(String.valueOf(v));
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    private void validateWindow(LocalDate date) {
        LocalDate today = LocalDate.now();
        if (date.isBefore(today) || date.isAfter(today.plusDays(6))) {
            throw new IllegalArgumentException("计划日期只能选择今天起未来 7 天");
        }
    }

    private LocalDate parseDate(Object raw, boolean required) {
        String s = SalesAppCustomerApplyService.text(raw);
        if (s.isEmpty()) {
            if (required) throw new IllegalArgumentException("计划日期不能为空");
            return null;
        }
        try {
            return LocalDate.parse(s, DATE);
        } catch (Exception e) {
            throw new IllegalArgumentException("计划日期格式不正确（应为 yyyy-MM-dd）");
        }
    }

    @SuppressWarnings("unchecked")
    private List<Map<String, Object>> normalizeItems(Object raw) {
        if (raw == null) return List.of();
        if (!(raw instanceof List<?> list)) {
            throw new IllegalArgumentException("计划明细格式不正确");
        }
        List<Map<String, Object>> items = new ArrayList<>();
        for (Object o : list) {
            if (o instanceof Map<?, ?> m) {
                Map<String, Object> row = new LinkedHashMap<>();
                for (Map.Entry<?, ?> e : m.entrySet()) {
                    row.put(String.valueOf(e.getKey()), e.getValue());
                }
                items.add(row);
            }
        }
        return items;
    }

    private static Map<String, Object> lowerKeyed(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            out.put(e.getKey() == null ? "" : e.getKey().toLowerCase(Locale.ROOT), e.getValue());
        }
        return out;
    }

    private static String nvl(Map<String, Object> row, String upper, String lower) {
        Object v = row.get(upper);
        if (v == null) v = row.get(lower);
        return v == null ? "" : String.valueOf(v);
    }

    private static String str(Object v) {
        return v == null ? "" : String.valueOf(v);
    }
}
