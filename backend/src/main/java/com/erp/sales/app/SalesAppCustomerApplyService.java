package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/**
 * 拓店申请（批三 A2，dlg-custnew）：APP 提交 + 本人申请分页/详情。
 *
 * <p>门店名称/联系人/电话/经营地址必填；渠道/预估等级/GPS/门店照片选填。
 * 申请人身份只取 {@link SalesAppContext#requireIdentity()} 的 JWT，请求体夹带
 * salesman/salesmanCode/employeeId 一律忽略（不读不存）。门店照片 objectKey 必须落在
 * {@code SALES_APP/{本人编号}/CUSTOMER/} 命名空间，不能只信 URL。
 * 提交经统一幂等（bizType=CUST_APPLY_SUBMIT），弱网重试不产生重复申请。</p>
 *
 * <p>审核（PENDING → APPROVED/REJECTED）在 {@link com.erp.sales.admin.SalesVisitAdminService}，
 * 驳回原因持久可查；重提是全新申请（新 apply_no），APP 端无重开旧单入口。</p>
 */
@Component
public class SalesAppCustomerApplyService {

    public static final String IDEM_BIZ_TYPE = "CUST_APPLY_SUBMIT";

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private static final ObjectMapper objectMapper = new ObjectMapper();

    public SalesAppCustomerApplyService(JdbcTemplate jdbc, SalesAppContext context) {
        this.jdbc = jdbc;
        this.context = context;
    }

    /** 提交拓店申请：校验必填 → 落库 PENDING。幂等重放返回首次结果。 */
    @Transactional
    public Map<String, Object> submit(Map<String, Object> body) {
        SalesIdentity identity = context.requireIdentity();
        String customerName = text(body.get("customerName"));
        String contactName = text(body.get("contactName"));
        String mobile = text(body.get("mobile"));
        String detailAddress = text(body.get("detailAddress"));
        if (customerName.isEmpty()) throw new IllegalArgumentException("门店名称不能为空");
        if (contactName.isEmpty()) throw new IllegalArgumentException("联系人不能为空");
        if (mobile.isEmpty()) throw new IllegalArgumentException("联系电话不能为空");
        if (mobile.length() > 30) throw new IllegalArgumentException("联系电话长度不能超过 30");
        if (detailAddress.isEmpty()) throw new IllegalArgumentException("经营地址不能为空");

        String channelType = text(body.get("channelType"));
        String estimatedLevel = text(body.get("estimatedLevel"));
        BigDecimal longitude = coordinate(body.get("longitude"), "经度", -180, 180, false);
        BigDecimal latitude = coordinate(body.get("latitude"), "纬度", -90, 90, false);
        String photoUrl = text(body.get("storePhotoUrl"));
        String photoObjectKey = text(body.get("storePhotoObjectKey"));
        if (photoUrl.isEmpty() != photoObjectKey.isEmpty()) {
            throw new IllegalArgumentException("门店照片信息不完整，请重新上传");
        }
        if (!photoObjectKey.isEmpty() && !photoObjectKey.startsWith(
                "SALES_APP/" + identity.salesmanCode() + "/CUSTOMER/")) {
            throw new IllegalArgumentException("门店照片不属于当前人员，请重新上传");
        }

        String applyId = genId("CA");
        String applyNo = nextApplyNo();
        jdbc.update("""
                INSERT INTO cust_apply
                (apply_id, apply_no, customer_name, contact_name, mobile,
                 province, city, district, detail_address, channel_type, estimated_level,
                 longitude, latitude, store_photo_url, store_photo_object_key,
                 applicant_employee_id, applicant_salesman_code, applicant_salesman_name,
                 status)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, 'PENDING')
                """,
                applyId, applyNo, customerName, contactName, mobile,
                text(body.get("province")), text(body.get("city")), text(body.get("district")),
                detailAddress, channelType, estimatedLevel,
                longitude, latitude, photoUrl, photoObjectKey,
                identity.employeeId(), identity.salesmanCode(), identity.salesmanName());

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("applyId", applyId);
        out.put("applyNo", applyNo);
        out.put("status", "PENDING");
        out.put("customerName", customerName);
        out.put("createdAt", LocalDate.now().toString());
        return out;
    }

    /** 本人申请分页：statusFilter ALL/PENDING/APPROVED/REJECTED。 */
    public PageResult<Map<String, Object>> myPage(PageRequest request) {
        SalesIdentity identity = context.requireIdentity();
        String statusFilter = text(request.filters() == null ? null : request.filters().get("status"), "ALL")
                .toUpperCase();
        if (!List.of("ALL", "PENDING", "APPROVED", "REJECTED").contains(statusFilter)) {
            throw new IllegalArgumentException("不支持的状态筛选：" + statusFilter);
        }
        StringBuilder where = new StringBuilder(
                " FROM cust_apply WHERE applicant_salesman_code = ?");
        List<Object> args = new ArrayList<>();
        args.add(identity.salesmanCode());
        if (!"ALL".equals(statusFilter)) {
            where.append(" AND status = ?");
            args.add(statusFilter);
        }
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT apply_id, apply_no, customer_name, contact_name, mobile, detail_address, "
                        + "channel_type, estimated_level, status, reject_reason, created_customer_code, "
                        + "created_at " + where + " ORDER BY created_at DESC, apply_no DESC LIMIT ? OFFSET ?",
                pageArgs.toArray());
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            records.add(camelize(row));
        }
        return new PageResult<>(records, pageNo, pageSize, total, Map.of());
    }

    /** 本人申请详情（含审核结果与驳回原因）。 */
    public Map<String, Object> myDetail(String applyId) {
        SalesIdentity identity = context.requireIdentity();
        String id = applyId == null ? "" : applyId.trim();
        if (id.isEmpty()) throw new IllegalArgumentException("申请编号不能为空");
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM cust_apply WHERE apply_id = ? AND applicant_salesman_code = ?",
                id, identity.salesmanCode());
        if (rows.size() != 1) {
            throw new IllegalArgumentException("申请不存在或不属于当前业务员");
        }
        return camelize(rows.get(0));
    }

    // ========================================================================

    private String nextApplyNo() {
        String date = LocalDate.now().format(DateTimeFormatter.ofPattern("yyyyMMdd"));
        List<String> rows = jdbc.queryForList(
                "SELECT MAX(apply_no) FROM cust_apply WHERE apply_no LIKE ?", String.class, "CAPP" + date + "%");
        String max = rows.isEmpty() || rows.get(0) == null ? null : rows.get(0);
        int next = 1;
        if (max != null && max.length() >= 4) {
            try { next = Integer.parseInt(max.substring(max.length() - 4)) + 1; }
            catch (NumberFormatException ignore) { /* 从头开始，不阻塞业务 */ }
        }
        return String.format("CAPP%s%04d", date, next);
    }

    static BigDecimal coordinate(Object raw, String label, int min, int max, boolean required) {
        if (raw == null || String.valueOf(raw).isBlank()) {
            if (required) throw new IllegalArgumentException(label + "不能为空");
            return null;
        }
        BigDecimal v;
        try {
            v = new BigDecimal(String.valueOf(raw).trim());
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException(label + "格式不正确");
        }
        if (v.compareTo(BigDecimal.valueOf(min)) < 0 || v.compareTo(BigDecimal.valueOf(max)) > 0) {
            throw new IllegalArgumentException(label + "超出合法范围（" + min + "~" + max + "）");
        }
        return v;
    }

    static String text(Object v) {
        return v == null ? "" : String.valueOf(v).trim();
    }

    static String text(Object v, String defaultValue) {
        String s = text(v);
        return s.isEmpty() ? defaultValue : s;
    }

    static String genId(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
    }

    /** queryForList 返回大写列名 → 驼峰 JSON。 */
    static Map<String, Object> camelize(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            String k = e.getKey().toLowerCase(java.util.Locale.ROOT);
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

    static String writeJson(Object value) {
        try {
            return objectMapper.writeValueAsString(value);
        } catch (Exception e) {
            throw new IllegalStateException("序列化失败", e);
        }
    }
}
