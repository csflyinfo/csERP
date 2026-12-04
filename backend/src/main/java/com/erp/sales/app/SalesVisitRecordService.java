package com.erp.sales.app;

import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.format.DateTimeFormatter;
import java.time.temporal.TemporalAdjusters;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;

/**
 * 轻量拜访签到/离店/记录（批三 §5.3，屏33/34/35/36）。
 *
 * <p>无轨迹、无围栏。签到只接受主动提交的单次经纬度/精度/采集参考时间，
 * 服务端写签到时间并复核员工/客户归属/计划明细匹配；客户 360 无计划签到
 * 自动确保当天 SELF 计划明细（计划本身不存在则建计划）。</p>
 *
 * <p>有效拜访 = 签到 + 离店 + 至少一个结果（开单/收款/退货/沟通）。
 * 仅签到不完成 → 记录保留 VISITING 且明确不计有效。离店结果为空一律拒绝；
 * 单据关联走显式 visit_result_ref（同客户/本人校验，不按时间窗猜测）。</p>
 */
@Component
public class SalesVisitRecordService {

    public static final String IDEM_BIZ_TYPE_CHECKIN = "VISIT_CHECKIN";
    public static final String IDEM_BIZ_TYPE_CHECKOUT = "VISIT_CHECKOUT";
    private static final Set<String> RESULT_TYPES = Set.of("ORDER", "RECEIPT", "RETURN", "COMMUNICATION");
    private static final DateTimeFormatter DT = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");
    private static final DateTimeFormatter D = DateTimeFormatter.ISO_LOCAL_DATE;
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final SalesVisitPlanService plans;

    public SalesVisitRecordService(JdbcTemplate jdbc, SalesAppContext context,
                                   SalesAppCustomerService customers, SalesVisitPlanService plans) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
        this.plans = plans;
    }

    /**
     * 签到：单次定位提交。重复签到返回首次结果（当天同客户已有 VISITING 记录）。
     * 计划明细 PENDING/COMPLETED → VISITING 并挂 visit_record_id；无计划自动确保 SELF 明细。
     */
    @Transactional
    public Map<String, Object> checkin(String customerCode, Map<String, Object> location) {
        SalesIdentity identity = context.requireIdentity();
        String code = SalesAppCustomerApplyService.text(customerCode);
        if (code.isEmpty()) throw new IllegalArgumentException("客户编码不能为空");
        Map<String, Object> customer = customers.requireOwnedCustomer(code);
        String customerName = str(customer.get("customerName"));

        Map<String, Object> loc = location == null ? Map.of() : location;
        BigDecimal longitude = coord(loc.get("longitude"), "经度", -180, 180);
        BigDecimal latitude = coord(loc.get("latitude"), "纬度", -90, 90);
        BigDecimal accuracy = coord(loc.get("accuracy"), "定位精度", 0, 10000);
        String referenceTime = SalesAppCustomerApplyService.text(loc.get("referenceTime"));

        // 防重复：今天同客户已有进行中记录 → 直接返回首次结果（与幂等键无关的兜底）
        String existingId = todayRecordId(identity.salesmanCode(), code);
        if (existingId != null) {
            Map<String, Object> row = recordRow(existingId);
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("recordId", existingId);
            out.put("customerCode", code);
            out.put("customerName", customerName);
            out.put("checkinTime", nvl(row, "checkin_time"));
            out.put("status", nvl(row, "status"));
            out.put("repeated", true);
            return out;
        }

        String recordId = SalesAppCustomerApplyService.genId("VR");
        String now = LocalDateTime.now().format(DT);
        jdbc.update("""
                INSERT INTO sales_visit_record
                (record_id, customer_code, customer_name, employee_id, salesman_code,
                 checkin_time, checkin_longitude, checkin_latitude, checkin_accuracy,
                 checkin_reference_time, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'VISITING')
                """,
                recordId, code, customerName, identity.employeeId(), identity.salesmanCode(),
                now, longitude, latitude, accuracy, referenceTime);

        // 计划联动：今天计划 + 客户明细；无则自动确保 SELF 明细
        LocalDate today = LocalDate.now();
        String planId = plans.planIdOf(identity.salesmanCode(), today);
        String itemId = null;
        if (planId != null) {
            itemId = plans.ensureItem(planId, code, customerName);
        } else {
            planId = plans.ensurePlan(identity, today);
            itemId = plans.ensureItem(planId, code, customerName);
        }
        if (itemId != null) {
            jdbc.update("""
                    UPDATE sales_visit_plan_item SET status = 'VISITING', visit_record_id = ?
                    WHERE item_id = ? AND status IN ('PENDING', 'COMPLETED')
                    """, recordId, itemId);
        }
        jdbc.update("UPDATE sales_visit_record SET plan_id = ?, plan_item_id = ? WHERE record_id = ?",
                planId, itemId, recordId);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("recordId", recordId);
        out.put("customerCode", code);
        out.put("customerName", customerName);
        out.put("checkinTime", now);
        out.put("status", "VISITING");
        out.put("repeated", false);
        return out;
    }

    /**
     * 离店完成：需已签到；结果非空且每项 ∈ ORDER/RECEIPT/RETURN/COMMUNICATION；
     * 单据关联 refs 必须同客户/本人真实存在；照片对象校验 VISIT 命名空间；
     * 参数 SALES_APP_VISIT_PHOTO_REQUIRED=true 时照片必传。重复离店返回首次结果。
     */
    @Transactional
    public Map<String, Object> checkout(String recordId, Map<String, Object> body) {
        SalesIdentity identity = context.requireIdentity();
        String id = SalesAppCustomerApplyService.text(recordId);
        if (id.isEmpty()) throw new IllegalArgumentException("拜访记录编号不能为空");

        Map<String, Object> row = recordRow(id);
        if (row.isEmpty()) throw new IllegalArgumentException("拜访记录不存在");
        String status = nvl(row, "status");
        String checkinTime = nvl(row, "checkin_time");
        if (checkinTime.isEmpty()) throw new IllegalArgumentException("记录尚未签到，不能完成拜访");
        if (!"VISITING".equals(status)) {
            // 已 COMPLETED → 幂等重放首次结果
            return completedPayload(row);
        }

        List<String> results = normalizeResults(body.get("results"));
        if (results.isEmpty()) throw new IllegalArgumentException("请至少选择一个拜访结果");

        Map<String, Object> refs = new LinkedHashMap<>();
        if (body.get("refs") instanceof Map<?, ?> m) {
            for (Map.Entry<?, ?> e : m.entrySet()) {
                refs.put(String.valueOf(e.getKey()), e.getValue());
            }
        }
        if (results.contains("ORDER")) {
            Map<String, Object> src = validateRef("sales_order", "order_no", refs.get("orderNo"), "订单号", row);
            // 源单快照：订单按编号归属本人即可引用；金额/客户随引用落快照，供后台详情与留痕
            refs.put("orderAmount", src.get("amount"));
            refs.put("orderCustomerCode", src.get("customer_code"));
        }
        if (results.contains("RECEIPT")) validateRef("sales_receipt", "receipt_no", refs.get("receiptNo"), "收款单号", row);
        if (results.contains("RETURN")) validateRef("sales_return_apply", "apply_no", refs.get("applyNo"), "退货单号", row);

        List<Map<String, Object>> photos = normalizePhotos(body.get("photos"));
        if (photoRequired() && photos.isEmpty()) {
            throw new IllegalArgumentException("门店照片必拍，请拍照后再完成拜访");
        }
        for (Map<String, Object> p : photos) {
            String objectKey = str(p.get("objectKey"));
            if (!objectKey.startsWith("SALES_APP/" + identity.salesmanCode() + "/VISIT/")) {
                throw new IllegalArgumentException("拜访照片不属于当前人员，请重新上传");
            }
        }

        Map<?, ?> location = body.get("location") instanceof Map<?, ?> m ? m : Map.of();
        BigDecimal leaveLongitude = coord(location.get("longitude"), "离店经度", -180, 180);
        BigDecimal leaveLatitude = coord(location.get("latitude"), "离店纬度", -90, 90);
        BigDecimal leaveAccuracy = coord(location.get("accuracy"), "离店定位精度", 0, 10000);
        String leaveReferenceTime = SalesAppCustomerApplyService.text(location.get("referenceTime"));
        if (leaveLongitude == null || leaveLatitude == null) {
            throw new IllegalArgumentException("离店定位经纬度不能为空");
        }
        if (leaveLongitude.signum() == 0 && leaveLatitude.signum() == 0) {
            throw new IllegalArgumentException("离店定位坐标无效，请重新定位");
        }
        if (leaveReferenceTime.isEmpty() || leaveReferenceTime.length() > 40) {
            throw new IllegalArgumentException("离店定位采集时间不能为空或格式不正确");
        }

        String communication = SalesAppCustomerApplyService.text(body.get("communication"));
        if (communication.length() > 2000) throw new IllegalArgumentException("沟通记录长度不能超过 2000");
        String leaveTime = LocalDateTime.now().format(DT);
        String refsJson = writeJson(refs);
        String resultsValue = String.join(",", results);
        jdbc.update("""
                UPDATE sales_visit_record
                SET leave_time = ?, status = 'COMPLETED', results = ?, communication = ?,
                     visit_result_ref = ?, valid_visit = 1, leave_longitude = ?,
                     leave_latitude = ?, leave_accuracy = ?, leave_reference_time = ?
                WHERE record_id = ? AND status = 'VISITING'
                """, leaveTime, resultsValue, communication, refsJson,
                leaveLongitude, leaveLatitude, leaveAccuracy, leaveReferenceTime, id);
        for (Map<String, Object> p : photos) {
            jdbc.update("""
                    INSERT INTO sales_visit_photo (photo_id, record_id, customer_code, photo_url,
                                                   object_key, photo_type)
                    VALUES (?, ?, ?, ?, ?, 'SCENE')
                    """,
                    SalesAppCustomerApplyService.genId("VP"), id, nvl(row, "customer_code"),
                    str(p.get("url")), str(p.get("objectKey")));
        }
        // 计划明细完成
        jdbc.update("""
                UPDATE sales_visit_plan_item SET status = 'COMPLETED'
                WHERE item_id = (SELECT plan_item_id FROM sales_visit_record WHERE record_id = ?)
                  AND status = 'VISITING'
                """, id);

        row = recordRow(id);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("recordId", id);
        out.put("status", "COMPLETED");
        out.put("checkinTime", nvl(row, "checkin_time"));
        out.put("leaveTime", nvl(row, "leave_time"));
        out.put("results", nvl(row, "results"));
        out.put("validVisit", true);
        return out;
    }

    /**
     * 拜访记录详情（只读）：本人隔离（salesman_code 归属校验），返回真实记录字段、
     * 单据引用快照（visit_result_ref）、现场照片与签到/离店真实位置；不新造任何口径。
     */
    public Map<String, Object> detail(String recordId) {
        SalesIdentity identity = context.requireIdentity();
        String id = SalesAppCustomerApplyService.text(recordId);
        if (id.isEmpty()) throw new IllegalArgumentException("拜访记录编号不能为空");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM sales_visit_record WHERE record_id = ? AND salesman_code = ?",
                id, identity.salesmanCode());
        if (rows.isEmpty()) throw new IllegalArgumentException("拜访记录不存在");
        Map<String, Object> row = lowerKeyed(rows.get(0));

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("recordId", row.get("record_id"));
        out.put("customerCode", row.get("customer_code"));
        out.put("customerName", row.get("customer_name") == null ? "" : row.get("customer_name"));
        out.put("checkinTime", nvl(row, "checkin_time"));
        out.put("leaveTime", nvl(row, "leave_time"));
        out.put("status", nvl(row, "status"));
        out.put("results", nvl(row, "results"));
        out.put("communication", nvl(row, "communication"));
        out.put("validVisit", validVisit(row));
        out.put("planSource", planSource(row.get("plan_id")));
        out.put("refs", parseRefs(nvl(row, "visit_result_ref")));
        out.put("checkinLocation", locationPayload(
                row.get("checkin_longitude"), row.get("checkin_latitude"),
                row.get("checkin_accuracy"), row.get("checkin_reference_time")));
        out.put("leaveLocation", locationPayload(
                row.get("leave_longitude"), row.get("leave_latitude"),
                row.get("leave_accuracy"), row.get("leave_reference_time")));

        List<Map<String, Object>> photoRows = jdbc.queryForList(
                "SELECT photo_url, object_key, photo_type FROM sales_visit_photo "
                        + "WHERE record_id = ? ORDER BY created_at ASC, photo_id ASC", id);
        List<Map<String, Object>> photos = new ArrayList<>();
        for (Map<String, Object> p : photoRows) {
            Map<String, Object> lp = lowerKeyed(p);
            Map<String, Object> o = new LinkedHashMap<>();
            o.put("url", nvl(lp, "photo_url"));
            o.put("objectKey", nvl(lp, "object_key"));
            o.put("type", nvl(lp, "photo_type"));
            photos.add(o);
        }
        out.put("photos", photos);
        return out;
    }

    /**
     * 拜访记录列表：period THIS_WEEK/LAST_WEEK/THIS_MONTH。
     * 仅打卡未完成（VISITING）记录明确标记 validVisit=false 不计有效。
     */
    public Map<String, Object> records(String period) {
        SalesIdentity identity = context.requireIdentity();
        String p = SalesAppCustomerApplyService.text(period).toUpperCase();
        if (!List.of("THIS_WEEK", "LAST_WEEK", "THIS_MONTH").contains(p)) {
            throw new IllegalArgumentException("不支持的时间范围：" + p);
        }
        LocalDate today = LocalDate.now();
        LocalDate start = switch (p) {
            case "THIS_WEEK" -> today.with(TemporalAdjusters.previousOrSame(java.time.DayOfWeek.MONDAY));
            case "LAST_WEEK" -> today.with(TemporalAdjusters.previousOrSame(java.time.DayOfWeek.MONDAY)).minusWeeks(1);
            default -> today.withDayOfMonth(1);
        };
        String from = start.atStartOfDay().format(DT);
        String to = (p.equals("LAST_WEEK")
                ? start.plusWeeks(1)
                : (p.equals("THIS_WEEK") ? start.plusWeeks(1) : today.plusDays(1)))
                .atStartOfDay().format(DT);
        if (p.equals("THIS_WEEK") && today.isBefore(start.plusWeeks(1))) {
            to = today.plusDays(1).atStartOfDay().format(DT);
        }

        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT r.record_id, r.customer_code, r.customer_name, r.checkin_time, r.leave_time,
                       r.status, r.results, r.communication, r.valid_visit, p.source AS plan_source
                FROM sales_visit_record r
                LEFT JOIN sales_visit_plan p ON p.plan_id = r.plan_id
                WHERE r.salesman_code = ? AND r.created_at >= ? AND r.created_at < ?
                ORDER BY r.checkin_time DESC
                """, identity.salesmanCode(), from, to);
        List<Map<String, Object>> records = new ArrayList<>();
        List<Object> recordIds = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> r = lowerKeyed(row);
            recordIds.add(r.get("record_id"));
            // 输出统一驼峰键（recordId/checkinTime/...），与 APP 其余接口一致
            Map<String, Object> o = new LinkedHashMap<>();
            o.put("recordId", r.get("record_id"));
            o.put("customerCode", r.get("customer_code"));
            o.put("customerName", r.get("customer_name") == null ? "" : r.get("customer_name"));
            o.put("checkinTime", nvl(r, "checkin_time"));
            o.put("leaveTime", nvl(r, "leave_time"));
            o.put("status", nvl(r, "status"));
            o.put("results", nvl(r, "results"));
            o.put("communication", nvl(r, "communication"));
            o.put("planSource", r.get("plan_source") == null ? "" : r.get("plan_source"));
            o.put("photoCount", 0);
            records.add(o);
        }
        Map<String, Integer> photoCounts = photoCounts(recordIds);
        for (Map<String, Object> r : records) {
            boolean valid = "COMPLETED".equals(r.get("status"))
                    && String.valueOf(r.get("checkinTime")).length() > 0
                    && String.valueOf(r.get("leaveTime")).length() > 0
                    && !String.valueOf(r.get("results")).isEmpty();
            r.put("validVisit", valid);
            r.put("photoCount", photoCounts.getOrDefault(String.valueOf(r.get("recordId")), 0));
        }

        Integer planned = jdbc.queryForObject("""
                SELECT COUNT(*) FROM sales_visit_plan_item i
                JOIN sales_visit_plan p ON p.plan_id = i.plan_id
                WHERE p.salesman_code = ? AND p.plan_date >= ? AND p.plan_date < ?
                """, Integer.class, identity.salesmanCode(), start.format(D), to.substring(0, 10));
        int plannedCount = planned == null ? 0 : planned;
        int completed = (int) records.stream().filter(r -> "COMPLETED".equals(r.get("status"))).count();
        int checkinOnly = (int) records.stream().filter(r -> "VISITING".equals(r.get("status"))).count();
        int valid = (int) records.stream().filter(r -> Boolean.TRUE.equals(r.get("validVisit"))).count();
        Map<String, Object> stats = new LinkedHashMap<>();
        stats.put("validCount", valid);
        stats.put("checkinOnlyCount", checkinOnly);
        stats.put("plannedCount", plannedCount);
        stats.put("completedCount", completed);
        stats.put("completionRate", plannedCount == 0 ? null : Math.round(completed * 100.0 / plannedCount));

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("period", p);
        out.put("from", from);
        out.put("records", records);
        out.put("stats", stats);
        return out;
    }

    // ========================================================================

    private String todayRecordId(String salesmanCode, String customerCode) {
        String from = LocalDate.now().atStartOfDay().format(DT);
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT record_id FROM sales_visit_record
                WHERE salesman_code = ? AND customer_code = ? AND status = 'VISITING' AND created_at >= ?
                ORDER BY checkin_time DESC LIMIT 1
                """, salesmanCode, customerCode, from);
        if (rows.isEmpty()) return null;
        Object id = rows.get(0).get("RECORD_ID");
        if (id == null) id = rows.get(0).get("record_id");
        return id == null ? null : String.valueOf(id);
    }

    private Map<String, Object> recordRow(String recordId) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM sales_visit_record WHERE record_id = ?", recordId);
        if (rows.isEmpty()) return Map.of();
        return lowerKeyed(rows.get(0));
    }

    private String planSource(Object planId) {
        if (planId == null) return "";
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT source FROM sales_visit_plan WHERE plan_id = ?", String.valueOf(planId));
        if (rows.isEmpty()) return "";
        return nvl(lowerKeyed(rows.get(0)), "source");
    }

    /** 单据引用快照 JSON → Map；快照损坏时展示为空，不阻断详情。 */
    private Map<String, Object> parseRefs(String json) {
        if (json == null || json.isBlank()) return Map.of();
        try {
            @SuppressWarnings("unchecked")
            Map<String, Object> parsed = MAPPER.readValue(json, Map.class);
            return parsed == null ? Map.of() : parsed;
        } catch (Exception e) {
            return Map.of();
        }
    }

    private Map<String, Object> locationPayload(Object longitude, Object latitude,
                                                Object accuracy, Object referenceTime) {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("longitude", longitude);
        out.put("latitude", latitude);
        out.put("accuracy", accuracy);
        out.put("referenceTime", str(referenceTime));
        return out;
    }

    private Map<String, Object> completedPayload(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("recordId", row.get("record_id"));
        out.put("status", nvl(row, "status"));
        out.put("checkinTime", nvl(row, "checkin_time"));
        out.put("leaveTime", nvl(row, "leave_time"));
        out.put("results", nvl(row, "results"));
        out.put("validVisit", validVisit(row));
        return out;
    }

    private static boolean validVisit(Map<String, Object> row) {
        return "COMPLETED".equals(nvl(row, "status"))
                && !nvl(row, "checkin_time").isEmpty()
                && !nvl(row, "leave_time").isEmpty()
                && !nvl(row, "results").isEmpty();
    }

    private List<String> normalizeResults(Object raw) {
        if (!(raw instanceof List<?> list)) {
            throw new IllegalArgumentException("拜访结果格式不正确");
        }
        TreeSet<String> seen = new TreeSet<>();
        for (Object o : list) {
            String v = String.valueOf(o).trim().toUpperCase();
            if (v.isEmpty()) continue;
            if (!RESULT_TYPES.contains(v)) {
                throw new IllegalArgumentException("不支持的拜访结果：" + v);
            }
            seen.add(v);
        }
        return new ArrayList<>(seen);
    }

    /**
     * 单据真实性校验：编号优先——order_no 唯一识别源单，归属校验按源单业务员与本记录业务员
     * 一致（本人隔离），不做同客户匹配（拜访可为名下任一客户写单）。返回源单行供调用方快照。
     */
    private Map<String, Object> validateRef(String table, String column, Object refValue, String label,
                                            Map<String, Object> record) {
        String ref = SalesAppCustomerApplyService.text(refValue);
        if (ref.isEmpty()) throw new IllegalArgumentException("请填写" + label);
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM " + table + " WHERE " + column + " = ? AND salesman_code = ?",
                ref, nvl(record, "salesman_code"));
        if (rows.isEmpty()) {
            throw new IllegalArgumentException(label + "不存在或不属于当前客户/业务员");
        }
        return lowerKeyed(rows.get(0));
    }

    @SuppressWarnings("unchecked")
    private List<Map<String, Object>> normalizePhotos(Object raw) {
        List<Map<String, Object>> photos = new ArrayList<>();
        if (raw instanceof List<?> list) {
            for (Object o : list) {
                if (o instanceof Map<?, ?> m) {
                    Map<String, Object> p = new LinkedHashMap<>();
                    for (Map.Entry<?, ?> e : m.entrySet()) {
                        p.put(String.valueOf(e.getKey()), e.getValue());
                    }
                    photos.add(p);
                }
            }
        }
        return photos;
    }

    private boolean photoRequired() {
        try {
            // sys_param_runtime 真实列是 param_key（V144 种子与全库其他读取一致）
            List<Map<String, Object>> rows = jdbc.queryForList(
                    "SELECT param_value FROM sys_param_runtime WHERE param_key = ?",
                    "SALES_APP_VISIT_PHOTO_REQUIRED");
            if (rows.isEmpty()) return false;
            Object v = rows.get(0).get("PARAM_VALUE");
            if (v == null) v = rows.get(0).get("param_value");
            return v != null && ("true".equalsIgnoreCase(String.valueOf(v).trim())
                    || "1".equals(String.valueOf(v).trim()));
        } catch (Exception e) {
            return false; // 参数表不可读 → 默认不强制
        }
    }

    private Map<String, Integer> photoCounts(List<Object> recordIds) {
        Map<String, Integer> counts = new LinkedHashMap<>();
        if (recordIds.isEmpty()) return counts;
        StringBuilder sql = new StringBuilder(
                "SELECT record_id, COUNT(*) AS cnt FROM sales_visit_photo WHERE record_id IN (");
        for (int i = 0; i < recordIds.size(); i++) sql.append(i == 0 ? "?" : ", ?");
        sql.append(") GROUP BY record_id");
        List<Map<String, Object>> rows = jdbc.queryForList(sql.toString(), recordIds.toArray(new Object[0]));
        for (Map<String, Object> row : rows) {
            Object rid = row.get("RECORD_ID");
            if (rid == null) rid = row.get("record_id");
            Object cnt = row.get("CNT");
            if (cnt == null) cnt = row.get("cnt");
            if (rid != null) counts.put(String.valueOf(rid), cnt == null ? 0 : Integer.parseInt(String.valueOf(cnt)));
        }
        return counts;
    }

    private static BigDecimal coord(Object raw, String label, int min, int max) {
        return SalesAppCustomerApplyService.coordinate(raw, label, min, max, false);
    }

    private static Map<String, Object> lowerKeyed(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            out.put(e.getKey() == null ? "" : e.getKey().toLowerCase(Locale.ROOT), e.getValue());
        }
        return out;
    }

    private static String nvl(Map<String, Object> row, String key) {
        Object v = row.get(key);
        return v == null ? "" : String.valueOf(v);
    }

    private static String str(Object v) {
        return v == null ? "" : String.valueOf(v);
    }

    private static String writeJson(Object value) {
        try {
            return MAPPER.writeValueAsString(value);
        } catch (Exception e) {
            throw new IllegalStateException("序列化失败", e);
        }
    }
}
