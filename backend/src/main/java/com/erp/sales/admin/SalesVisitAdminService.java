package com.erp.sales.admin;

import com.erp.base.CustomerImportSupport;
import com.erp.base.service.BaseCustomerCommandService;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.app.SalesAppCustomerChangeService;
import com.erp.sales.app.SalesAppNotificationService;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDate;
import java.time.LocalTime;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * PC 端批三管理（业务员端一期 §5.3 + 计划管理）：拓店申请审核、档案变更审核、
 * 拜访计划代建与查询。列表一律按数据范围（SALESMAN 维度）收窄，审核/代建再对
 * 目标业务员做同范围复核 —— 越权直接报中文错误。
 *
 * <p>审核原子性：先以 {@code UPDATE ... WHERE status='PENDING'} 抢占（影响行数=1 才继续），
 * 全部落库在同一 {@code @Transactional} —— 并发双审只可能一个成功；重复审核返回
 * 首次结果且不重复建档/回写。审核终态（通过/驳回）经
 * {@link SalesAppNotificationService#notifyAfterCommit} 通知申请人
 * （拓店 linkType=CUSTOMER_APPLICATION，档案变更 linkType=CUSTOMER_CHANGE，linkId=申请 ID），
 * 主事务回滚不通知；重复审核
 * 提前返回不重复通知。催办见 {@link #planRemind}。</p>
 */
@Service
public class SalesVisitAdminService {

    private static final DateTimeFormatter D = DateTimeFormatter.ISO_LOCAL_DATE;
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final JdbcTemplate jdbc;
    private final DataScopeService dataScope;
    private final BaseCustomerCommandService customerCommandService;
    private final CustomerImportSupport customerImportSupport;
    private final SalesAppCustomerChangeService changes;
    private final SalesAppNotificationService notifications;

    public SalesVisitAdminService(JdbcTemplate jdbc, DataScopeService dataScope,
                                  BaseCustomerCommandService customerCommandService,
                                  CustomerImportSupport customerImportSupport,
                                  SalesAppCustomerChangeService changes,
                                  SalesAppNotificationService notifications) {
        this.jdbc = jdbc;
        this.dataScope = dataScope;
        this.customerCommandService = customerCommandService;
        this.customerImportSupport = customerImportSupport;
        this.changes = changes;
        this.notifications = notifications;
    }

    // ========================================================================
    //  一、拜访计划管理（代建 ADMIN / 查询）
    // ========================================================================

    /** 计划分页：filters {planDate, salesmanCode}，按数据范围 SALESMAN 收窄。 */
    public PageResult<Map<String, Object>> planPage(PageRequest request) {
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        StringBuilder where = new StringBuilder(" FROM sales_visit_plan p WHERE 1=1");
        List<Object> args = new ArrayList<>();
        String planDate = text(filters.get("planDate"));
        String salesmanCode = text(filters.get("salesmanCode"));
        if (!planDate.isEmpty()) {
            where.append(" AND p.plan_date = ?");
            args.add(planDate);
        }
        if (!salesmanCode.isEmpty()) {
            where.append(" AND p.salesman_code = ?");
            args.add(salesmanCode);
        }
        DataScopeService.ScopeClause scope = dataScope.target()
                .salesman("p.salesman_name", "p.salesman_code").build();
        scope.appendTo(where, args);
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT p.plan_id, p.salesman_code, p.salesman_name, p.plan_date, p.source,
                       p.remark, p.created_by, p.created_at,
                       (SELECT COUNT(*) FROM sales_visit_plan_item i WHERE i.plan_id = p.plan_id) AS item_count,
                       (SELECT COUNT(*) FROM sales_visit_plan_item i WHERE i.plan_id = p.plan_id
                          AND i.status = 'PENDING') AS pending_count,
                       (SELECT COUNT(*) FROM sales_visit_plan_item i WHERE i.plan_id = p.plan_id
                          AND i.status = 'COMPLETED') AS completed_count
                """ + where + " ORDER BY p.plan_date DESC, p.created_at DESC LIMIT ? OFFSET ?",
                pageArgs.toArray());
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> r = lowerKeyed(row);
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("planId", r.get("plan_id"));
            out.put("planDate", r.get("plan_date"));
            out.put("salesmanCode", r.get("salesman_code"));
            out.put("salesmanName", r.get("salesman_name"));
            out.put("source", r.get("source"));
            out.put("remark", r.get("remark"));
            out.put("createdBy", r.get("created_by"));
            out.put("createdAt", r.get("created_at"));
            out.put("itemCount", num(r.get("item_count")));
            out.put("pendingCount", num(r.get("pending_count")));
            out.put("completedCount", num(r.get("completed_count")));
            records.add(out);
        }
        return new PageResult<>(records, pageNo, pageSize, total, Map.of());
    }

    /** 计划详情：过去日期仍待拜访即逾期；当天按 planned_at 早于当前 2 小时判断。 */
    public Map<String, Object> planDetail(String planId) {
        String id = text(planId);
        if (id.isEmpty()) throw new IllegalArgumentException("计划编号不能为空");
        List<Map<String, Object>> planRows = jdbc.queryForList(
                "SELECT * FROM sales_visit_plan WHERE plan_id = ?", id);
        if (planRows.size() != 1) throw new IllegalArgumentException("拜访计划不存在");
        Map<String, Object> plan = lowerKeyed(planRows.get(0));
        requireInScope(text(plan.get("salesman_code")), "无权查看该业务员的拜访计划");

        LocalDate today = LocalDate.now();
        // H2 的 DATE 列经 queryForList 回来是 java.sql.Date，toString 为 ISO 格式。
        LocalDate planDate = LocalDate.parse(String.valueOf(plan.get("plan_date")), D);
        LocalTime cutoff = LocalTime.now().minusHours(2);
        List<Map<String, Object>> items = jdbc.queryForList("""
                SELECT i.item_id, i.customer_code, i.customer_name, i.seq, i.planned_at,
                       i.status, i.source, i.visit_record_id
                FROM sales_visit_plan_item i
                WHERE i.plan_id = ? ORDER BY i.seq ASC, i.item_id ASC
                """, id);
        List<Map<String, Object>> outItems = new ArrayList<>();
        int completed = 0;
        int valid = 0;
        int overdue = 0;
        for (Map<String, Object> raw : items) {
            Map<String, Object> it = lowerKeyed(raw);
            Map<String, Object> o = new LinkedHashMap<>();
            o.put("itemId", it.get("item_id"));
            o.put("customerCode", it.get("customer_code"));
            o.put("customerName", it.get("customer_name"));
            o.put("plannedAt", it.get("planned_at") == null ? "" : it.get("planned_at"));
            o.put("status", it.get("status"));
            o.put("source", it.get("source"));
            o.put("visited", it.get("visit_record_id") != null);
            boolean pending = "PENDING".equals(it.get("status"));
            boolean over = pending && planDate.isBefore(today);
            if (pending && planDate.isEqual(today)
                    && it.get("planned_at") != null && !String.valueOf(it.get("planned_at")).isBlank()) {
                try {
                    LocalTime planned = LocalTime.parse(String.valueOf(it.get("planned_at")));
                    over = planned.isBefore(cutoff);
                } catch (Exception e) {
                    over = false;
                }
            }
            o.put("overdue", over);
            if (over) overdue++;
            Map<String, Object> visit = visitOf(it.get("visit_record_id"));
            if (!visit.isEmpty()) {
                o.put("checkinTime", visit.get("checkinTime"));
                o.put("leaveTime", visit.get("leaveTime"));
                o.put("results", visit.get("results"));
                o.put("validVisit", visit.get("validVisit"));
                if (Boolean.TRUE.equals(visit.get("validVisit"))) valid++;
                if ("COMPLETED".equals(it.get("status"))) completed++;
                o.put("orderAmount", visit.get("orderAmount"));
            } else {
                o.put("orderAmount", null);
            }
            outItems.add(o);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("planId", id);
        out.put("planDate", plan.get("plan_date"));
        out.put("salesmanCode", plan.get("salesman_code"));
        out.put("salesmanName", plan.get("salesman_name"));
        out.put("source", plan.get("source"));
        out.put("remark", plan.get("remark"));
        out.put("items", outItems);
        Map<String, Object> stats = new LinkedHashMap<>();
        stats.put("itemCount", outItems.size());
        stats.put("completedCount", completed);
        stats.put("validCount", valid);
        stats.put("overdueCount", overdue);
        out.put("stats", stats);
        return out;
    }

    /** 代建计划（ADMIN）：日期+业务员+明细，客户必须 NORMAL 且归属该业务员。 */
    @Transactional
    public Map<String, Object> planCreate(Map<String, Object> body) {
        String planDate = text(body.get("planDate"));
        if (planDate.isEmpty()) throw new IllegalArgumentException("计划日期不能为空");
        LocalDate date;
        try {
            date = LocalDate.parse(planDate, D);
        } catch (Exception e) {
            throw new IllegalArgumentException("计划日期格式不正确（应为 yyyy-MM-dd）");
        }
        LocalDate today = LocalDate.now();
        if (date.isBefore(today)) {
            throw new IllegalArgumentException("不能为过去的日期代建拜访计划");
        }
        if (date.isAfter(today.plusDays(6))) {
            throw new IllegalArgumentException("只能代建今天起未来 7 天内的拜访计划");
        }
        String salesmanCode = text(body.get("salesmanCode"));
        if (salesmanCode.isEmpty()) throw new IllegalArgumentException("业务员编码不能为空");
        requireInScope(salesmanCode, "无权为所选业务员代建拜访计划");
        List<Map<String, Object>> empRows = jdbc.queryForList(
                "SELECT employee_name FROM base_employee WHERE employee_code = ?", salesmanCode);
        if (empRows.isEmpty()) throw new IllegalArgumentException("业务员不存在：" + salesmanCode);
        String salesmanName = empRows.get(0).get("EMPLOYEE_NAME") != null
                ? String.valueOf(empRows.get(0).get("EMPLOYEE_NAME"))
                : String.valueOf(empRows.get(0).get("employee_name"));

        // 明细先整体校验（去重 + 存在 + 归属该业务员），任一客户越权整次不落库——
        // 校验失败必须保证「该日期无计划」，而不是留下半张 ADMIN 计划
        @SuppressWarnings("unchecked")
        List<Object> rawItems = body.get("items") instanceof List<?> l ? (List<Object>) (Object) l : List.of();
        Set<String> seen = new HashSet<>();
        List<Map<String, Object>> validated = new ArrayList<>();
        for (Object raw : rawItems) {
            if (!(raw instanceof Map<?, ?> m)) continue;
            String code = text(m.get("customerCode"));
            if (code.isEmpty() || !seen.add(code)) continue;
            List<Map<String, Object>> custRows = jdbc.queryForList(
                    "SELECT customer_name FROM base_customer WHERE customer_code = ? AND status = 'NORMAL'",
                    code);
            if (custRows.isEmpty()) {
                throw new IllegalArgumentException("客户不存在或已停用：" + code);
            }
            List<Map<String, Object>> ownerRows = jdbc.queryForList(
                    "SELECT customer_name FROM base_customer WHERE customer_code = ? "
                            + "AND salesman_code = ? AND status = 'NORMAL'", code, salesmanCode);
            if (ownerRows.isEmpty()) {
                throw new IllegalArgumentException("客户不属于该业务员：" + code);
            }
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("customerCode", code);
            row.put("customerName", custRows.get(0).get("CUSTOMER_NAME") != null
                    ? String.valueOf(custRows.get(0).get("CUSTOMER_NAME"))
                    : String.valueOf(custRows.get(0).get("customer_name")));
            row.put("plannedAt", text(m.get("plannedAt")));
            row.put("remark", text(m.get("remark")));
            validated.add(row);
        }

        List<Map<String, Object>> existing = jdbc.queryForList(
                "SELECT plan_id FROM sales_visit_plan WHERE salesman_code = ? AND plan_date = ?",
                salesmanCode, planDate);
        if (!existing.isEmpty()) {
            throw new IllegalArgumentException("该日期已有拜访计划，请调整后再试");
        }
        String planId = genId("VP");
        jdbc.update("""
                INSERT INTO sales_visit_plan
                (plan_id, salesman_code, salesman_name, plan_date, source, remark, created_by)
                VALUES (?, ?, ?, ?, 'ADMIN', ?, ?)
                """,
                planId, salesmanCode, salesmanName, planDate, text(body.get("remark")), operator());

        List<Map<String, Object>> saved = new ArrayList<>();
        int seq = 0;
        for (Map<String, Object> row : validated) {
            String itemId = genId("PI");
            String plannedAt = String.valueOf(row.get("plannedAt"));
            jdbc.update("""
                    INSERT INTO sales_visit_plan_item
                    (item_id, plan_id, customer_code, customer_name, seq, planned_at, status, source, remark)
                    VALUES (?, ?, ?, ?, ?, ?, 'PENDING', 'ADMIN', ?)
                    """,
                    itemId, planId, row.get("customerCode"), row.get("customerName"),
                    ++seq, plannedAt.isEmpty() ? null : plannedAt, row.get("remark"));
            Map<String, Object> o = new LinkedHashMap<>();
            o.put("itemId", itemId);
            o.put("customerCode", row.get("customerCode"));
            o.put("status", "PENDING");
            saved.add(o);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("planId", planId);
        out.put("planDate", planDate);
        out.put("salesmanCode", salesmanCode);
        out.put("source", "ADMIN");
        out.put("itemCount", saved.size());
        out.put("savedItems", saved);
        return out;
    }

    /**
     * 催办拜访计划：给计划归属业务员发 VISIT 站内消息（linkId=planId）。
     *
     * <p>校验链（任一不满足直接报中文错误，绝不伪成功）：计划存在 → 计划业务员在
     * 当前人数据范围内 → 业务员档案存在且能映射出 employee_id。无待办明细也照发
     * （是否催办由 PC 用户判断，内容如实含待办数）。本方法无主事务写入，
     * notifyAfterCommit 立即落库并返回真实 messageId。
     *
     * @return {planId, salesmanCode, salesmanName, employeeId, notified, messageId}
     */
    public Map<String, Object> planRemind(String planId) {
        String id = text(planId);
        if (id.isEmpty()) throw new IllegalArgumentException("计划编号不能为空");
        List<Map<String, Object>> planRows = jdbc.queryForList(
                "SELECT plan_id, plan_date, salesman_code, salesman_name, "
                        + "(SELECT COUNT(*) FROM sales_visit_plan_item i WHERE i.plan_id = p.plan_id "
                        + "  AND i.status = 'PENDING') AS pending_count "
                        + "FROM sales_visit_plan p WHERE p.plan_id = ?", id);
        if (planRows.size() != 1) throw new IllegalArgumentException("拜访计划不存在");
        Map<String, Object> plan = lowerKeyed(planRows.get(0));
        String salesmanCode = text(plan.get("salesman_code"));
        requireInScope(salesmanCode, "无权催办该业务员的拜访计划");
        // 业务员档案存在且能映射 employee_id 才发；否则报真实错误而不是假装已催办
        List<String> empRows = jdbc.queryForList(
                "SELECT employee_id FROM base_employee WHERE employee_code = ? AND status = 'NORMAL'",
                String.class, salesmanCode);
        if (empRows.isEmpty()) {
            throw new IllegalArgumentException("业务员不存在或已停用，无法催办：" + salesmanCode);
        }
        String employeeId = empRows.get(0);
        String messageId = notifications.notifyAfterCommit(
                employeeId, "VISIT", "拜访计划催办",
                "您的拜访计划（" + text(plan.get("plan_date")) + "，"
                        + num(plan.get("pending_count")) + " 家门店待拜访）请及时执行",
                "VISIT", id);
        if (messageId == null) {
            // 站内消息落库失败（notify 吞异常返回 null）：如实报错，绝不把「已催办」当成功
            throw new IllegalArgumentException("站内消息发送失败，请稍后重试");
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("planId", id);
        out.put("planDate", plan.get("plan_date"));
        out.put("salesmanCode", salesmanCode);
        out.put("salesmanName", plan.get("salesman_name"));
        out.put("employeeId", employeeId);
        out.put("notified", true);
        out.put("messageId", messageId);
        return out;
    }

    // ========================================================================
    //  二、拓店申请审核
    // ========================================================================

    /** 拓店申请分页：filters {status, salesmanCode}，按数据范围 SALESMAN 收窄。 */
    public PageResult<Map<String, Object>> applyPage(PageRequest request) {
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        StringBuilder where = new StringBuilder(" FROM cust_apply a WHERE 1=1");
        List<Object> args = new ArrayList<>();
        String status = text(filters.get("status")).toUpperCase();
        String salesmanCode = text(filters.get("salesmanCode"));
        if (!status.isEmpty() && !"ALL".equals(status)) {
            where.append(" AND a.status = ?");
            args.add(status);
        }
        if (!salesmanCode.isEmpty()) {
            where.append(" AND a.applicant_salesman_code = ?");
            args.add(salesmanCode);
        }
        // 编码+姓名回退两列形式：SELF/指定 ID 按 employee_code 匹配，空编码历史行按唯一姓名回退
        DataScopeService.ScopeClause scope = dataScope.target()
                .salesman("a.applicant_salesman_code", "a.applicant_salesman_code").build();
        scope.appendTo(where, args);
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.apply_id, a.apply_no, a.customer_name, a.contact_name, a.mobile, "
                        + "a.detail_address, a.channel_type, a.estimated_level, a.status, "
                        + "a.applicant_salesman_code, a.applicant_salesman_name, a.reject_reason, "
                        + "a.created_customer_code, a.created_at "
                        + where + " ORDER BY a.created_at DESC, a.apply_no DESC LIMIT ? OFFSET ?",
                pageArgs.toArray());
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) records.add(camelize(row));
        return new PageResult<>(records, pageNo, pageSize, total, Map.of());
    }

    /** 拓店申请详情（含经纬度/照片，供审核页展示）。 */
    public Map<String, Object> applyDetail(String applyId) {
        String id = text(applyId);
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM cust_apply WHERE apply_id = ?", id);
        if (rows.size() != 1) throw new IllegalArgumentException("申请不存在");
        requireInScope(text(lowerKeyed(rows.get(0)).get("applicant_salesman_code")),
                "无权审核该申请");
        return camelize(rows.get(0));
    }

    /**
     * 拓店审核通过：原子 PENDING 抢占 → 建档（同一事务，含地址）→ 回写。
     * 重复审核返回首次结果，不重复建档。
     */
    @Transactional
    public Map<String, Object> applyAudit(String applyId, Map<String, Object> body) {
        String id = text(applyId);
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        String priceGroupCode = text(body.get("priceGroupCode"));
        String creditLimitRaw = body.get("creditLimit") == null ? "" : String.valueOf(body.get("creditLimit"));
        List<Map<String, Object>> rowCheck = jdbc.queryForList(
                "SELECT * FROM cust_apply WHERE apply_id = ?", id);
        if (rowCheck.size() != 1) throw new IllegalArgumentException("申请不存在");
        Map<String, Object> apply = lowerKeyed(rowCheck.get(0));
        requireInScope(text(apply.get("applicant_salesman_code")), "无权审核该申请");

        // 原子抢占：只有 PENDING 且无并发竞争者才能把状态改掉
        int grabbed = jdbc.update("""
                UPDATE cust_apply SET audited_by = ?, audited_at = CURRENT_TIMESTAMP
                WHERE apply_id = ? AND status = 'PENDING'
                """, operator(), id);
        if (grabbed != 1) {
            String current = text(apply.get("status"));
            if ("APPROVED".equals(current)) {
                Map<String, Object> out = new LinkedHashMap<>();
                out.put("applyId", id);
                out.put("status", "APPROVED");
                out.put("alreadyAudited", true);
                out.put("createdCustomerCode", apply.get("created_customer_code"));
                return out;
            }
            if ("PENDING".equals(current)) {
                throw new IllegalArgumentException("该申请正在被其他审核员处理，请稍后重试");
            }
            throw new IllegalArgumentException("该申请已被驳回");
        }

        Map<String, Object> customer = new LinkedHashMap<>();
        customer.put("customerCode", customerImportSupport.nextCustomerCode());
        customer.put("customerName", apply.get("customer_name"));
        customer.put("channelType", apply.get("channel_type"));
        customer.put("contactName", apply.get("contact_name"));
        customer.put("mobile", apply.get("mobile"));
        customer.put("longitude", apply.get("longitude"));
        customer.put("latitude", apply.get("latitude"));
        customer.put("storePhotoUrl", apply.get("store_photo_url"));
        customer.put("priceGroupCode", priceGroupCode);
        if (!creditLimitRaw.isEmpty()) customer.put("creditLimit", creditLimitRaw);
        customer.put("salesman", apply.get("applicant_salesman_name"));
        customer.put("salesmanCode", apply.get("applicant_salesman_code"));
        // 经营地址落成默认地址（含省市区三级）
        Map<String, Object> addr = new LinkedHashMap<>();
        addr.put("detailAddress", apply.get("detail_address"));
        addr.put("province", apply.get("province"));
        addr.put("city", apply.get("city"));
        addr.put("district", apply.get("district"));
        addr.put("isDefault", true);
        customer.put("addresses", List.of(addr));

        var created = customerCommandService.createFromApply(customer);
        jdbc.update("""
                UPDATE cust_apply SET status = 'APPROVED', audit_price_group_code = ?,
                      audit_credit_limit = ?, created_customer_code = ?
                WHERE apply_id = ? AND status = 'PENDING'
                """, priceGroupCode.isEmpty() ? null : priceGroupCode,
                creditLimitRaw.isEmpty() ? null : creditLimitRaw,
                created.getCustomerCode(), id);
        // 审核通过 → 通知申请人（提交后才发；重复审核提前返回不会走到这里）
        notifications.notifyAfterCommit(
                text(apply.get("applicant_employee_id")),
                "CUSTOMER_APPLICATION", "拓店申请审核通过",
                "您提交的拓店申请（门店：" + text(apply.get("customer_name"))
                        + "）已审核通过，客户档案编码：" + created.getCustomerCode(),
                "CUSTOMER_APPLICATION", id);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", id);
        out.put("status", "APPROVED");
        out.put("alreadyAudited", false);
        out.put("createdCustomerCode", created.getCustomerCode());
        return out;
    }

    /** 拓店驳回：原因必填；原子 PENDING 抢占。 */
    @Transactional
    public Map<String, Object> applyReject(String applyId, Map<String, Object> body) {
        String id = text(applyId);
        String reason = text(body.get("reason"));
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        if (reason.isEmpty()) throw new IllegalArgumentException("驳回原因必填");
        List<Map<String, Object>> rowCheck = jdbc.queryForList(
                "SELECT applicant_employee_id, applicant_salesman_code, customer_name, status "
                        + "FROM cust_apply WHERE apply_id = ?", id);
        if (rowCheck.size() != 1) throw new IllegalArgumentException("申请不存在");
        requireInScope(text(lowerKeyed(rowCheck.get(0)).get("applicant_salesman_code")),
                "无权审核该申请");
        int updated = jdbc.update("""
                UPDATE cust_apply SET status = 'REJECTED', reject_reason = ?,
                      audited_by = ?, audited_at = CURRENT_TIMESTAMP
                WHERE apply_id = ? AND status = 'PENDING'
                """, reason, operator(), id);
        if (updated != 1) {
            throw new IllegalArgumentException("该申请已审核，无法驳回");
        }
        // 驳回 → 通知申请人（提交后才发；原因必填已校验）
        notifications.notifyAfterCommit(
                text(lowerKeyed(rowCheck.get(0)).get("applicant_employee_id")),
                "CUSTOMER_APPLICATION", "拓店申请被驳回",
                "您提交的拓店申请（门店：" + text(lowerKeyed(rowCheck.get(0)).get("customer_name"))
                        + "）被驳回，原因：" + reason,
                "CUSTOMER_APPLICATION", id);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", id);
        out.put("status", "REJECTED");
        return out;
    }

    // ========================================================================
    //  三、客户档案变更审核
    // ========================================================================

    /** 变更申请分页：filters {status, salesmanCode}，按数据范围 SALESMAN 收窄。 */
    public PageResult<Map<String, Object>> changePage(PageRequest request) {
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        StringBuilder where = new StringBuilder(
                " FROM base_customer_change_apply a JOIN base_customer c ON c.customer_code = a.customer_code "
                        + "WHERE 1=1");
        List<Object> args = new ArrayList<>();
        String status = text(filters.get("status")).toUpperCase();
        String salesmanCode = text(filters.get("salesmanCode"));
        if (!status.isEmpty() && !"ALL".equals(status)) {
            where.append(" AND a.status = ?");
            args.add(status);
        }
        if (!salesmanCode.isEmpty()) {
            where.append(" AND a.applicant_salesman_code = ?");
            args.add(salesmanCode);
        }
        // 编码+姓名回退两列形式：SELF/指定 ID 按 employee_code 匹配，空编码历史行按唯一姓名回退
        DataScopeService.ScopeClause scope = dataScope.target()
                .salesman("a.applicant_salesman_code", "a.applicant_salesman_code").build();
        scope.appendTo(where, args);
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.apply_id, a.customer_code, c.customer_name, a.status, a.reason, "
                        + "a.audit_reason, a.before_json, a.after_json, a.applicant_salesman_code, "
                        + "a.applicant_salesman_name, a.audited_by, a.audited_at, a.created_at "
                        + where + " ORDER BY a.created_at DESC, a.apply_id DESC LIMIT ? OFFSET ?",
                pageArgs.toArray());
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> r = camelize(row);
            r.put("summary", summaryOf(row));
            records.add(r);
        }
        return new PageResult<>(records, pageNo, pageSize, total, Map.of());
    }

    /** 变更申请详情：真实 before/after diff 列表 + 快照原文。 */
    public Map<String, Object> changeDetail(String applyId) {
        String id = text(applyId);
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.*, c.customer_name FROM base_customer_change_apply a "
                        + "JOIN base_customer c ON c.customer_code = a.customer_code "
                        + "WHERE a.apply_id = ?", id);
        if (rows.size() != 1) throw new IllegalArgumentException("申请不存在");
        Map<String, Object> row = lowerKeyed(rows.get(0));
        requireInScope(text(row.get("applicant_salesman_code")), "无权审核该申请");
        Map<String, Object> out = camelize(rows.get(0));
        out.put("diff", SalesAppCustomerChangeService.diffOf(rows.get(0)));
        out.remove("payloadJson");
        return out;
    }

    /**
     * 变更审核通过：先重算当前客户快照 hash，与提交时 base_hash 比对（防陈旧覆盖）；
     * 一致才回写白名单字段并落 after_json/APPROVED —— 全部同一事务。
     */
    @Transactional
    public Map<String, Object> changeApprove(String applyId) {
        String id = text(applyId);
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM base_customer_change_apply WHERE apply_id = ?", id);
        if (rows.size() != 1) throw new IllegalArgumentException("申请不存在");
        Map<String, Object> apply = lowerKeyed(rows.get(0));
        requireInScope(text(apply.get("applicant_salesman_code")), "无权审核该申请");
        if (!"PENDING".equals(apply.get("status"))) {
            String current = text(apply.get("status"));
            if ("APPROVED".equals(current)) {
                Map<String, Object> out = new LinkedHashMap<>();
                out.put("applyId", id);
                out.put("status", "APPROVED");
                out.put("alreadyAudited", true);
                return out;
            }
            throw new IllegalArgumentException("该申请已驳回或撤回，无法审核");
        }
        Map<String, Object> current = changes.currentSnapshotAndHash(text(apply.get("customer_code")));
        String currentHash = String.valueOf(current.get("hash"));
        String baseHash = text(apply.get("base_hash"));
        if (!baseHash.isEmpty() && !baseHash.equals(currentHash)) {
            throw new IllegalArgumentException("客户档案已被修改，请刷新后重新审核");
        }
        @SuppressWarnings("unchecked")
        Map<String, Object> payload = parsePayload(text(apply.get("payload_json")));
        customerCommandService.applyChangeWriteback(text(apply.get("customer_code")), payload);
        // after_json 必须取「回写后」的真实快照（V143 注释：审核回写后实际快照落 after_json）
        String afterJson = writeJson(changes.currentSnapshotAndHash(
                text(apply.get("customer_code"))).get("snapshot"));
        int updated = jdbc.update("""
                UPDATE base_customer_change_apply
                SET status = 'APPROVED', after_json = ?, base_hash = ?,
                    audited_by = ?, audited_at = CURRENT_TIMESTAMP
                WHERE apply_id = ? AND status = 'PENDING'
                """, afterJson, currentHash, operator(), id);
        if (updated != 1) throw new IllegalArgumentException("该申请已审核，无法重复审核");
        // 变更通过 → 通知申请人（提交后才发；重复审核提前返回不会走到这里）
        notifications.notifyAfterCommit(
                text(apply.get("applicant_employee_id")),
                "CUSTOMER_APPLICATION", "客户档案变更审核通过",
                "客户「" + customerNameOf(text(apply.get("customer_code")))
                        + "」的档案变更已审核通过",
                "CUSTOMER_CHANGE", id);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", id);
        out.put("status", "APPROVED");
        out.put("alreadyAudited", false);
        return out;
    }

    /** 变更驳回：原因必填；原子 PENDING 抢占。 */
    @Transactional
    public Map<String, Object> changeReject(String applyId, Map<String, Object> body) {
        String id = text(applyId);
        String reason = text(body.get("reason"));
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        if (reason.isEmpty()) throw new IllegalArgumentException("驳回原因必填");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT applicant_employee_id, applicant_salesman_code, customer_code, status "
                        + "FROM base_customer_change_apply WHERE apply_id = ?", id);
        if (rows.size() != 1) throw new IllegalArgumentException("申请不存在");
        requireInScope(text(lowerKeyed(rows.get(0)).get("applicant_salesman_code")),
                "无权审核该申请");
        int updated = jdbc.update("""
                UPDATE base_customer_change_apply
                SET status = 'REJECTED', audit_reason = ?, audited_by = ?, audited_at = CURRENT_TIMESTAMP
                WHERE apply_id = ? AND status = 'PENDING'
                """, reason, operator(), id);
        if (updated != 1) throw new IllegalArgumentException("该申请已审核，无法驳回");
        // 变更驳回 → 通知申请人（提交后才发）
        notifications.notifyAfterCommit(
                text(lowerKeyed(rows.get(0)).get("applicant_employee_id")),
                "CUSTOMER_APPLICATION", "客户档案变更被驳回",
                "客户「" + customerNameOf(text(lowerKeyed(rows.get(0)).get("customer_code")))
                        + "」的档案变更被驳回，原因：" + reason,
                "CUSTOMER_CHANGE", id);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", id);
        out.put("status", "REJECTED");
        return out;
    }

    // ========================================================================
    //  内部工具
    // ========================================================================

    /** 数据范围复核：目标业务员必须在当前人 SALESMAN 范围内（超管全放行）。 */
    private void requireInScope(String salesmanCode, String message) {
        if (salesmanCode.isEmpty()) return;
        // H2 无法推断 SELECT ? AS 的占位符类型（HY004 Unknown data type），显式 CAST；
        // 目标类型用 CHAR(32) 而非 VARCHAR：MySQL 的 CAST 不支持 VARCHAR，H2/MySQL 双兼容；
        // 不能写裸 CHAR——H2(MODE=MySQL) 把 CHAR 解析成 CHAR(1)，'S001' 被截断成 'S'，
        // 导致任何非超管的范围内校验恒失败（已实测：CAST('S001' AS CHAR) => 'S'）
        StringBuilder sql = new StringBuilder(
                "SELECT COUNT(*) FROM (SELECT CAST(? AS CHAR(32)) AS salesman_code) t WHERE 1=1");
        List<Object> args = new ArrayList<>();
        args.add(salesmanCode);
        // 两列形式（编码+姓名回退）：SELF/指定 ID 解析成 employee_code 集合，匹配编码列，
        // 仅空编码历史行才按唯一姓名回退——单列形式会把姓名集合（如「张三」）去比编码列
        // （如 S001），合法的本人/范围内业务员反而被误拒
        DataScopeService.ScopeClause scope = dataScope.target()
                .salesman("t.salesman_code", "t.salesman_code").build();
        scope.appendTo(sql, args);
        Long count = jdbc.queryForObject(sql.toString(), Long.class, args.toArray());
        if (count == null || count == 0) throw new IllegalArgumentException(message);
    }

    private String operator() {
        CurrentUser.Principal p = CurrentUser.get();
        if (p == null) return "";
        String name = p.displayName();
        if (name == null || name.isBlank()) name = p.username();
        return name == null ? "" : name;
    }

    /** 客户编码 → 客户名称（查不到原样返回编码，通知正文不因档案缺失而中断）。 */
    private String customerNameOf(String customerCode) {
        if (customerCode.isEmpty()) return "";
        List<String> rows = jdbc.queryForList(
                "SELECT customer_name FROM base_customer WHERE customer_code = ?",
                String.class, customerCode);
        return rows.isEmpty() ? customerCode : rows.get(0);
    }

    /** 拜访记录的展示字段 + orderAmount（仅当 visit_result_ref 解析到真实订单）。 */
    private Map<String, Object> visitOf(Object recordId) {
        Map<String, Object> empty = Map.of();
        if (recordId == null) return empty;
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT checkin_time, leave_time, results, valid_visit, visit_result_ref "
                        + "FROM sales_visit_record WHERE record_id = ?", String.valueOf(recordId));
        if (rows.size() != 1) return empty;
        Map<String, Object> r = lowerKeyed(rows.get(0));
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("checkinTime", r.get("checkin_time"));
        out.put("leaveTime", r.get("leave_time"));
        out.put("results", r.get("results"));
        out.put("validVisit", r.get("valid_visit") != null && Integer.parseInt(String.valueOf(r.get("valid_visit"))) > 0);
        String refs = text(r.get("visit_result_ref"));
        Object orderAmount = null;
        if (!refs.isEmpty()) {
            try {
                Map<String, Object> ref = MAPPER.readValue(refs, new TypeReference<>() {});
                if (ref.get("orderNo") != null && !String.valueOf(ref.get("orderNo")).isBlank()) {
                    List<Map<String, Object>> orders = jdbc.queryForList(
                            "SELECT amount FROM sales_order WHERE order_no = ?",
                            String.valueOf(ref.get("orderNo")));
                    if (!orders.isEmpty()) {
                        Object amt = orders.get(0).get("AMOUNT");
                        if (amt == null) amt = orders.get(0).get("amount");
                        if (amt != null) orderAmount = amt;
                    }
                }
            } catch (Exception ignore) {
                // 引用解析失败 → orderAmount 保持 null（不阻塞详情）
            }
        }
        out.put("orderAmount", orderAmount);
        return out;
    }

    private static String summaryOf(Map<String, Object> row) {
        try {
            Map<String, Object> before = MAPPER.readValue(text(row.get("before_json")),
                    new TypeReference<>() {});
            Map<String, Object> after = MAPPER.readValue(text(row.get("after_json")),
                    new TypeReference<>() {});
            List<String> parts = new ArrayList<>();
            if (!eq(before.get("contactName"), after.get("contactName"))) parts.add("联系人变更");
            if (!eq(before.get("mobile"), after.get("mobile"))) parts.add("联系电话变更");
            if (!eq(before.get("longitude"), after.get("longitude"))
                    || !eq(before.get("latitude"), after.get("latitude"))) parts.add("门店定位变更");
            if (!eq(before.get("storePhotoUrl"), after.get("storePhotoUrl"))) parts.add("门头照更新");
            if (before.get("addresses") != null && after.get("addresses") != null
                    && !String.valueOf(before.get("addresses")).equals(String.valueOf(after.get("addresses")))) {
                parts.add("收货地址变更");
            }
            return parts.isEmpty() ? "档案变更" : String.join("、", parts);
        } catch (Exception e) {
            return "档案变更";
        }
    }

    private static boolean eq(Object a, Object b) {
        return String.valueOf(a == null ? "" : a).equals(String.valueOf(b == null ? "" : b));
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> parsePayload(String json) {
        try {
            return MAPPER.readValue(json, new TypeReference<>() {});
        } catch (Exception e) {
            throw new IllegalArgumentException("申请载荷解析失败，请刷新后重试");
        }
    }

    private static String writeJson(Object value) {
        try {
            return MAPPER.writeValueAsString(value);
        } catch (Exception e) {
            throw new IllegalStateException("序列化失败", e);
        }
    }

    private static String text(Object v) {
        return v == null ? "" : String.valueOf(v).trim();
    }

    private static String genId(String prefix) {
        return prefix + java.util.UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
    }

    private static int num(Object v) {
        if (v == null) return 0;
        try {
            return Integer.parseInt(String.valueOf(v));
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    private static Map<String, Object> lowerKeyed(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            out.put(e.getKey() == null ? "" : e.getKey().toLowerCase(Locale.ROOT), e.getValue());
        }
        return out;
    }

    private static Map<String, Object> camelize(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            String k = e.getKey().toLowerCase(Locale.ROOT);
            StringBuilder sb = new StringBuilder();
            boolean upper = false;
            for (char c : k.toCharArray()) {
                if (c == '_') { upper = true; continue; }
                sb.append(upper ? Character.toUpperCase(c) : c);
                upper = false;
            }
            out.put(sb.toString(), e.getValue());
        }
        return out;
    }
}
