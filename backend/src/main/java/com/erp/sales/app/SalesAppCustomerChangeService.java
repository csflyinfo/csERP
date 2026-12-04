package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.SerializationFeature;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * 客户档案变更申请（批三 §5.3，屏7/8）。
 *
 * <p>业务员只能改门店现场可见的五类字段：多地址、联系人、电话、定位、门店照片。
 * 白名单外的键（名称/价格组/等级/信用/账期/归属等）夹带即拒绝；
 * customerCode 是身份字段（取作提交目标，不落入可修改白名单，不可被修改）。
 * 服务端重取 before 快照并计算 base_hash；审核时重算当前快照比对，防止旧申请覆盖
 * PC 新改动。同一客户同时只允许一个 PENDING（事务内锁客户行后检查）。
 * PENDING 可本人撤回 CANCELLED；REJECTED 无重开入口（重新提交 = 新申请）。
 * 审核期间 base_customer 恒为 NORMAL 可交易 —— 本服务不触碰客户状态。</p>
 */
@Component
public class SalesAppCustomerChangeService {

    public static final String IDEM_BIZ_TYPE = "CUST_CHANGE_SUBMIT";
    private static final List<String> WHITELIST = List.of(
            "contactName", "mobile", "longitude", "latitude",
            "storePhotoUrl", "storePhotoObjectKey", "addresses", "reason");
    private static final List<String> FORBIDDEN = List.of(
            // customerCode 是身份字段（controller 从请求体取作提交参数），不是可修改字段：
            // 白名单 WHITELIST 不含它、payload 永不落它，故不在此拦截，也不得出现在此列表。
            "customerName", "priceGroupCode", "customerLevel", "creditLimit",
            "settlementType", "termType", "termDays", "cutoffDay", "paymentDay", "paymentMode",
            "termMonths", "salesman", "salesmanCode", "territory", "routeLine", "channelType",
            "accountPeriodType", "status");
    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final ObjectMapper CANONICAL = new ObjectMapper()
            .configure(SerializationFeature.ORDER_MAP_ENTRIES_BY_KEYS, true);

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;

    public SalesAppCustomerChangeService(JdbcTemplate jdbc, SalesAppContext context,
                                         SalesAppCustomerService customers) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
    }

    /** 提交变更申请：校验白名单 → 重取 before 快照 → 单 PENDING 检查 → 落库。 */
    @Transactional
    public Map<String, Object> submit(String customerCode, Map<String, Object> body) {
        SalesIdentity identity = context.requireIdentity();
        String code = customerCode == null ? "" : customerCode.trim();
        if (code.isEmpty()) throw new IllegalArgumentException("客户编码不能为空");
        // 归属 + 状态校验（查无记录与越权统一报错，防探测）
        customers.requireOwnedCustomer(code);

        Map<String, Object> payload = new LinkedHashMap<>();
        for (String key : WHITELIST) {
            if (body.containsKey(key)) payload.put(key, body.get(key));
        }
        if (payload.isEmpty() || (payload.size() == 1 && payload.containsKey("reason"))) {
            throw new IllegalArgumentException("请至少提交一项可修改字段");
        }
        for (String key : FORBIDDEN) {
            if (body.containsKey(key)) {
                throw new IllegalArgumentException("档案变更申请不允许修改字段：" + key);
            }
        }
        validatePayloadValues(payload);

        // 事务内锁客户行，防并发双 PENDING
        List<String> locks = jdbc.queryForList(
                "SELECT customer_code FROM base_customer WHERE customer_code = ? FOR UPDATE",
                String.class, code);
        if (locks.isEmpty()) throw new IllegalArgumentException("客户不存在或不属于当前业务员");
        Integer pending = jdbc.queryForObject(
                "SELECT COUNT(*) FROM base_customer_change_apply "
                        + "WHERE customer_code = ? AND status = 'PENDING'", Integer.class, code);
        if (pending != null && pending > 0) {
            throw new IllegalArgumentException("该客户已有待审核的变更申请，请等待审核完成");
        }

        Map<String, Object> before = snapshot(code);
        String beforeJson = writeJson(before);
        String hash = sha256(canonicalJson(before));
        // after 预览 = before 应用 payload（供 APP 进度与 PC 详情展示真实 diff）
        Map<String, Object> after = new LinkedHashMap<>(before);
        applyPayloadToSnapshot(after, payload);

        String applyId = SalesAppCustomerApplyService.genId("CA");
        jdbc.update("""
                INSERT INTO base_customer_change_apply
                (apply_id, customer_code, applicant_employee_id, applicant_salesman_code,
                 applicant_salesman_name, status, payload_json, before_json, after_json,
                 reason, base_hash)
                VALUES (?, ?, ?, ?, ?, 'PENDING', ?, ?, ?, ?, ?)
                """,
                applyId, code, identity.employeeId(), identity.salesmanCode(), identity.salesmanName(),
                writeJson(payload), beforeJson, writeJson(after),
                SalesAppCustomerApplyService.text(body.get("reason")), hash);

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", applyId);
        out.put("customerCode", code);
        out.put("status", "PENDING");
        out.put("baseHash", hash);
        return out;
    }

    /** 本人申请分页：statusFilter ALL/PENDING/APPROVED/REJECTED/CANCELLED。 */
    public PageResult<Map<String, Object>> myPage(PageRequest request) {
        SalesIdentity identity = context.requireIdentity();
        String statusFilter = SalesAppCustomerApplyService.text(
                request.filters() == null ? null : request.filters().get("status"), "ALL").toUpperCase();
        if (!List.of("ALL", "PENDING", "APPROVED", "REJECTED", "CANCELLED").contains(statusFilter)) {
            throw new IllegalArgumentException("不支持的状态筛选：" + statusFilter);
        }
        StringBuilder where = new StringBuilder(
                " FROM base_customer_change_apply a JOIN base_customer c ON c.customer_code = a.customer_code "
                        + "WHERE a.applicant_salesman_code = ?");
        List<Object> args = new ArrayList<>();
        args.add(identity.salesmanCode());
        if (!"ALL".equals(statusFilter)) {
            where.append(" AND a.status = ?");
            args.add(statusFilter);
        }
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.apply_id, a.customer_code, c.customer_name, a.status, a.reason, "
                        + "a.audit_reason, a.payload_json, a.before_json, a.after_json, "
                        + "a.audited_by, a.audited_at, a.cancelled_at, a.created_at "
                        + where + " ORDER BY a.created_at DESC, a.apply_id DESC LIMIT ? OFFSET ?",
                pageArgs.toArray());
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> r = SalesAppCustomerApplyService.camelize(row);
            r.put("summary", summary(row));
            records.add(r);
        }
        return new PageResult<>(records, pageNo, pageSize, total, Map.of());
    }

    /** 本人申请详情：真实 before/after diff 列表（字段级）。 */
    public Map<String, Object> myDetail(String applyId) {
        SalesIdentity identity = context.requireIdentity();
        String id = applyId == null ? "" : applyId.trim();
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.*, c.customer_name FROM base_customer_change_apply a "
                        + "JOIN base_customer c ON c.customer_code = a.customer_code "
                        + "WHERE a.apply_id = ? AND a.applicant_salesman_code = ?",
                id, identity.salesmanCode());
        if (rows.size() != 1) {
            throw new IllegalArgumentException("申请不存在或不属于当前业务员");
        }
        Map<String, Object> row = rows.get(0);
        Map<String, Object> result = SalesAppCustomerApplyService.camelize(row);
        result.put("diff", diffOf(row));
        result.remove("payloadJson");
        result.remove("beforeJson");
        result.remove("afterJson");
        return result;
    }

    /** 本人撤回：仅 PENDING 可撤；REJECTED 无重开入口（重新提交即新申请）。 */
    @Transactional
    public Map<String, Object> cancel(String applyId) {
        SalesIdentity identity = context.requireIdentity();
        String id = applyId == null ? "" : applyId.trim();
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        int updated = jdbc.update("""
                UPDATE base_customer_change_apply SET status = 'CANCELLED', cancelled_at = CURRENT_TIMESTAMP
                WHERE apply_id = ? AND applicant_employee_id = ? AND status = 'PENDING'
                """, id, identity.employeeId());
        if (updated != 1) {
            throw new IllegalArgumentException("申请不存在或当前状态不可撤回");
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", id);
        out.put("status", "CANCELLED");
        return out;
    }

    // ========================================================================

    private void validatePayloadValues(Map<String, Object> payload) {
        if (payload.containsKey("mobile")) {
            String mobile = SalesAppCustomerApplyService.text(payload.get("mobile"));
            if (mobile.length() > 30) throw new IllegalArgumentException("联系电话长度不能超过 30");
        }
        if (payload.containsKey("longitude")) {
            SalesAppCustomerApplyService.coordinate(payload.get("longitude"), "经度", -180, 180, false);
        }
        if (payload.containsKey("latitude")) {
            SalesAppCustomerApplyService.coordinate(payload.get("latitude"), "纬度", -90, 90, false);
        }
        Object photoUrl = payload.get("storePhotoUrl");
        Object photoKey = payload.get("storePhotoObjectKey");
        if (photoUrl == null && photoKey != null || photoUrl != null && photoKey == null) {
            throw new IllegalArgumentException("门店照片信息不完整，请重新上传");
        }
        if (payload.containsKey("addresses") && !(payload.get("addresses") instanceof List<?>)) {
            throw new IllegalArgumentException("地址格式不正确");
        }
    }

    /** 重取客户五类字段当前快照（含多地址）。queryForList 列名回大写，统一归并成驼峰。 */
    private Map<String, Object> snapshot(String customerCode) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT customer_code, contact_name, mobile, longitude, latitude, store_photo_url "
                        + "FROM base_customer WHERE customer_code = ?", customerCode);
        if (rows.size() != 1) throw new IllegalArgumentException("客户不存在");
        Map<String, Object> snap = new LinkedHashMap<>();
        Map<String, Object> row = lowerKeyed(rows.get(0));
        snap.put("contactName", nvl(row, "contact_name"));
        snap.put("mobile", nvl(row, "mobile"));
        snap.put("longitude", nvl(row, "longitude"));
        snap.put("latitude", nvl(row, "latitude"));
        snap.put("storePhotoUrl", nvl(row, "store_photo_url"));
        List<Map<String, Object>> addrRows = jdbc.queryForList(
                "SELECT address_id, address_name, contact_name, contact_mobile, province, city, district, "
                        + "detail_address, longitude, latitude, is_default, sort_order, remark "
                        + "FROM base_customer_address WHERE customer_code = ? AND status = 'NORMAL' "
                        + "ORDER BY is_default DESC, sort_order ASC, address_id ASC", customerCode);
        List<Map<String, Object>> addresses = new ArrayList<>();
        for (Map<String, Object> r : addrRows) {
            Map<String, Object> addr = lowerKeyed(r);
            Map<String, Object> camel = new LinkedHashMap<>();
            for (String k : List.of("address_name", "contact_name", "contact_mobile", "province",
                    "city", "district", "detail_address", "longitude", "latitude",
                    "is_default", "sort_order", "remark")) {
                camel.put(toCamel(k), nvl(addr, k));
            }
            addresses.add(camel);
        }
        snap.put("addresses", addresses);
        return snap;
    }

    private static Map<String, Object> lowerKeyed(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            out.put(e.getKey() == null ? "" : e.getKey().toLowerCase(Locale.ROOT), e.getValue());
        }
        return out;
    }

    private static String toCamel(String snake) {
        StringBuilder sb = new StringBuilder();
        boolean upper = false;
        for (char c : snake.toCharArray()) {
            if (c == '_') { upper = true; continue; }
            sb.append(upper ? Character.toUpperCase(c) : c);
            upper = false;
        }
        return sb.toString();
    }

    private static Object nvl(Map<String, Object> row, String key) {
        Object v = row.get(key);
        return v == null ? "" : v;
    }

    /** 把 payload 应用到 before 快照，得到 after 预览（地址整表替换）。 */
    @SuppressWarnings("unchecked")
    private static void applyPayloadToSnapshot(Map<String, Object> after, Map<String, Object> payload) {
        if (payload.containsKey("contactName")) after.put("contactName", payload.get("contactName"));
        if (payload.containsKey("mobile")) after.put("mobile", payload.get("mobile"));
        if (payload.containsKey("longitude")) after.put("longitude", payload.get("longitude"));
        if (payload.containsKey("latitude")) after.put("latitude", payload.get("latitude"));
        if (payload.containsKey("storePhotoUrl")) after.put("storePhotoUrl", payload.get("storePhotoUrl"));
        if (payload.containsKey("addresses")) after.put("addresses", payload.get("addresses"));
    }

    /** 列表摘要文案：如「联系人变更、收货地址变更」。 */
    @SuppressWarnings("unchecked")
    private static String summary(Map<String, Object> row) {
        try {
            row = lowerKeyed(row);
            Map<String, Object> before = MAPPER.readValue(str(row, "before_json"), new TypeReference<>() {});
            Map<String, Object> after = MAPPER.readValue(str(row, "after_json"), new TypeReference<>() {});
            List<String> parts = new ArrayList<>();
            if (changed(before.get("contactName"), after.get("contactName"))) parts.add("联系人变更");
            if (changed(before.get("mobile"), after.get("mobile"))) parts.add("联系电话变更");
            if (changed(before.get("longitude"), after.get("longitude"))
                    || changed(before.get("latitude"), after.get("latitude"))) parts.add("门店定位变更");
            if (changed(before.get("storePhotoUrl"), after.get("storePhotoUrl"))) parts.add("门头照更新");
            List<Map<String, Object>> beforeAddrs = (List<Map<String, Object>>) before.get("addresses");
            List<Map<String, Object>> afterAddrs = (List<Map<String, Object>>) after.get("addresses");
            if (!sameAddresses(beforeAddrs, afterAddrs)) parts.add("收货地址变更");
            if (parts.isEmpty()) return "档案变更";
            return String.join("、", parts);
        } catch (Exception e) {
            return "档案变更";
        }
    }

    private static boolean changed(Object a, Object b) {
        return !java.util.Objects.equals(a == null ? "" : a, b == null ? "" : b);
    }

    private static boolean sameAddresses(List<Map<String, Object>> a, List<Map<String, Object>> b) {
        if (a == null) a = List.of();
        if (b == null) b = List.of();
        if (a.size() != b.size()) return false;
        for (int i = 0; i < a.size(); i++) {
            Map<String, Object> x = a.get(i);
            Map<String, Object> y = b.get(i);
            for (String key : List.of("addressName", "contactName", "contactMobile", "province",
                    "city", "district", "detailAddress", "longitude", "latitude", "isDefault", "remark")) {
                if (changed(x.get(key), y.get(key))) return false;
            }
        }
        return true;
    }

    /** 审核前复核：当前客户快照与申请时是否一致（防旧申请覆盖 PC 新改动）。 */
    public Map<String, Object> currentSnapshotAndHash(String customerCode) {
        Map<String, Object> snap = snapshot(customerCode);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("snapshot", snap);
        out.put("hash", sha256(canonicalJson(snap)));
        return out;
    }

    /** PC 详情 / APP 详情的字段级 diff 列表。 */
    @SuppressWarnings("unchecked")
    public static List<Map<String, Object>> diffOf(Map<String, Object> row) {
        List<Map<String, Object>> diff = new ArrayList<>();
        try {
            row = lowerKeyed(row);
            Map<String, Object> before = MAPPER.readValue(str(row, "before_json"), new TypeReference<>() {});
            Map<String, Object> after = MAPPER.readValue(str(row, "after_json"), new TypeReference<>() {});
            String[] scalarKeys = {"contactName", "mobile", "longitude", "latitude", "storePhotoUrl"};
            String[] labels = {"联系人", "联系电话", "经度", "纬度", "门店照片"};
            for (int i = 0; i < scalarKeys.length; i++) {
                Object b = before.get(scalarKeys[i]);
                Object a = after.get(scalarKeys[i]);
                if (changed(b, a)) {
                    diff.add(field(labels[i], b == null ? "" : String.valueOf(b), a == null ? "" : String.valueOf(a)));
                }
            }
            List<Map<String, Object>> ba = (List<Map<String, Object>>) before.get("addresses");
            List<Map<String, Object>> aa = (List<Map<String, Object>>) after.get("addresses");
            if (!sameAddresses(ba, aa)) {
                diff.add(field("收货地址", addressText(ba), addressText(aa)));
            }
        } catch (Exception ignore) {
            // 快照解析失败 → 空 diff，不阻塞详情展示
        }
        return diff;
    }

    private static Map<String, Object> field(String label, String before, String after) {
        Map<String, Object> f = new LinkedHashMap<>();
        f.put("field", label);
        f.put("before", before);
        f.put("after", after);
        return f;
    }

    private static String addressText(List<Map<String, Object>> addrs) {
        if (addrs == null || addrs.isEmpty()) return "（无地址）";
        StringBuilder sb = new StringBuilder();
        for (Map<String, Object> a : addrs) {
            if (sb.length() > 0) sb.append("；");
            String detail = str(a, "detail_address");
            sb.append(detail.isEmpty() ? str(a, "detailAddress") : detail);
        }
        return sb.toString();
    }

    static String str(Map<String, Object> row, String key) {
        Object v = row.get(key);
        return v == null ? "" : String.valueOf(v);
    }

    private static String canonicalJson(Object value) {
        try {
            return CANONICAL.writeValueAsString(value);
        } catch (JsonProcessingException e) {
            throw new IllegalArgumentException("快照无法序列化", e);
        }
    }

    private static String writeJson(Object value) {
        try {
            return MAPPER.writeValueAsString(value);
        } catch (JsonProcessingException e) {
            throw new IllegalStateException("快照无法序列化", e);
        }
    }

    private static String sha256(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("当前运行环境不支持 SHA-256", e);
        }
    }
}
