package com.erp.base.service;

import com.baomidou.mybatisplus.core.conditions.query.QueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.UpdateWrapper;
import com.erp.base.entity.BaseCustomer;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/**
 * 正式客户档案统一命令服务（批三，方案 §5.3 落地前置）。
 *
 * <p>PC 原有创建/更新（{@code BaseController.customer/create|update}）、拓店审核通过建档、
 * 档案变更审核回写全部共用本服务：编码、名称、地址、坐标、默认价格组、信用、归属的
 * 校验与落库口径一致，且<b>整体在一个事务内</b> —— 杜绝旧的「先 DELETE 地址再 INSERT，
 * 中途失败留下空地址」半更新。</p>
 *
 * <p><b>地址三态语义</b>（{@code addresses} 字段）：
 * <ul>
 *   <li>请求未携带该字段 → 地址不变；</li>
 *   <li>携带且为空数组 → 明确清空全部地址；</li>
 *   <li>携带且非空 → 全量替换。</li>
 * </ul>
 * 更新请求中<b>未携带</b>的字段一律保持原值（部分变更绝不透传名称/价格组/信用/归属）。</p>
 *
 * <p><b>坐标校验</b>：经度 [-180,180]、纬度 [-90,90]，非数字或越界抛
 * {@link IllegalArgumentException}（中文业务错误），绝不静默置 null；
 * 显式空串视为「清空坐标」。</p>
 *
 * <p>变更申请只允许五类白名单字段回写 —— 白名单由调用方（业务员端服务）强制裁剪，
 * 本服务对收到的请求只应用其中出现的字段，不信任任何未提交字段。</p>
 */
@Service
public class BaseCustomerCommandService {

    private final BaseCustomerService customerService;
    private final JdbcTemplate jdbc;

    public BaseCustomerCommandService(BaseCustomerService customerService, JdbcTemplate jdbc) {
        this.customerService = customerService;
        this.jdbc = jdbc;
    }

    /** 新建客户：校验价格组 → 落主档 → 落地址，同一事务。 */
    @Transactional
    public BaseCustomer createCustomer(Map<String, Object> request) {
        String priceGroupError = validatePriceGroup(request.get("priceGroupCode"));
        if (priceGroupError != null) throw new IllegalArgumentException(priceGroupError);
        BaseCustomer entity = new BaseCustomer();
        entity.setCustomerId(genId("C"));
        fillCustomerEntity(entity, request);
        entity.setStatus("NORMAL");
        customerService.save(entity);
        saveCustomerAddresses(entity.getCustomerCode(), request.get("addresses"),
                request.containsKey("addresses"));
        return entity;
    }

    /**
     * 部分更新客户：只应用请求中出现的字段；地址按三态语义处理；
     * 返回 {@code before} / {@code after} 快照供操作日志做字段级 diff。
     */
    @Transactional
    public CustomerUpdateResult updateCustomer(Map<String, Object> request) {
        String code = str(request.get("customerCode"));
        if (code.isEmpty()) throw new IllegalArgumentException("客户编码不能为空");
        String priceGroupError = validatePriceGroup(request.get("priceGroupCode"));
        if (priceGroupError != null) throw new IllegalArgumentException(priceGroupError);
        BaseCustomer entity = customerService.getOne(new QueryWrapper<BaseCustomer>().eq("customer_code", code));
        if (entity == null) throw new IllegalArgumentException("客户不存在");
        Map<String, Object> before = snapshot(entity);
        String originalCode = entity.getCustomerCode();
        fillCustomerEntity(entity, request);
        entity.setCustomerCode(originalCode);
        if (request.get("status") != null) {
            String status = String.valueOf(request.get("status")).trim();
            if ("正常".equals(status)) status = "NORMAL";
            else if ("停用".equals(status)) status = "STOPPED";
            entity.setStatus(status);
        }
        customerService.updateById(entity);
        if (request.containsKey("salesman")
                && (entity.getSalesman() == null || entity.getSalesman().isBlank())) {
            // MyBatis-Plus updateById 默认跳过 null；清空归属必须显式 SET NULL，姓名和编号一起清。
            UpdateWrapper<BaseCustomer> clearOwnership = new UpdateWrapper<>();
            clearOwnership.eq("customer_id", entity.getCustomerId())
                    .set("salesman", null).set("salesman_code", null);
            customerService.update(clearOwnership);
        }
        saveCustomerAddresses(originalCode, request.get("addresses"), request.containsKey("addresses"));
        BaseCustomer after = customerService.getOne(new QueryWrapper<BaseCustomer>().eq("customer_code", originalCode));
        return new CustomerUpdateResult(after, before, snapshot(after));
    }

    /**
     * 档案变更审核回写（白名单专用）：只应用联系人/电话/定位/门店照片/地址，
     * 不接收名称/编码/价格组/等级/信用/账期/归属 —— 白名单在业务员端强制，此处再兜底：
     * 请求含 {@code customerName/customerCode/priceGroupCode/customerLevel/creditLimit/
     * settlementType/termType/termDays/cutoffDay/paymentDay/paymentMode/termMonths/
     * salesman/salesmanCode} 任一键即拒绝。
     */
    @Transactional
    public void applyChangeWriteback(String customerCode, Map<String, Object> whitelist) {
        for (String forbidden : CHANGE_FORBIDDEN_KEYS) {
            if (whitelist.containsKey(forbidden)) {
                throw new IllegalArgumentException("档案变更申请不允许修改字段：" + forbidden);
            }
        }
        BaseCustomer entity = customerService.getOne(new QueryWrapper<BaseCustomer>().eq("customer_code", customerCode));
        if (entity == null) throw new IllegalArgumentException("客户不存在");
        if (whitelist.containsKey("contactName")) entity.setContactName(str(whitelist.get("contactName")));
        if (whitelist.containsKey("mobile")) entity.setMobile(str(whitelist.get("mobile")));
        if (whitelist.containsKey("longitude")) entity.setLongitude(parseCoordinate(whitelist.get("longitude"), "经度", -180, 180));
        if (whitelist.containsKey("latitude")) entity.setLatitude(parseCoordinate(whitelist.get("latitude"), "纬度", -90, 90));
        if (whitelist.containsKey("storePhotoUrl")) entity.setStorePhotoUrl(str(whitelist.get("storePhotoUrl")));
        customerService.updateById(entity);
        saveCustomerAddresses(customerCode, whitelist.get("addresses"), whitelist.containsKey("addresses"));
    }

    /**
     * 拓店审核通过建档：由申请载荷构造正式客户（编码由调用方生成，可用
     * {@link com.erp.base.CustomerImportSupport#nextCustomerCode()}），
     * 归属写入申请人，价格组/信用额度取审核录入值。
     */
    @Transactional
    public BaseCustomer createFromApply(Map<String, Object> request) {
        String priceGroupError = validatePriceGroup(request.get("priceGroupCode"));
        if (priceGroupError != null) throw new IllegalArgumentException(priceGroupError);
        BaseCustomer entity = new BaseCustomer();
        entity.setCustomerId(genId("C"));
        entity.setCustomerCode(str(request.get("customerCode")));
        entity.setCustomerName(str(request.get("customerName")));
        entity.setChannelType(str(request.get("channelType")));
        entity.setContactName(str(request.get("contactName")));
        entity.setMobile(str(request.get("mobile")));
        entity.setLongitude(parseCoordinate(request.get("longitude"), "经度", -180, 180));
        entity.setLatitude(parseCoordinate(request.get("latitude"), "纬度", -90, 90));
        entity.setStorePhotoUrl(str(request.get("storePhotoUrl")));
        entity.setPriceGroupCode(str(request.get("priceGroupCode")));
        if (request.get("creditLimit") != null) {
            entity.setCreditLimit(toDecimal(request.get("creditLimit"), "信用额度"));
        }
        String salesman = str(request.get("salesman"));
        String salesmanCode = str(request.get("salesmanCode"));
        if (!salesman.isEmpty() && !salesmanCode.isEmpty()) {
            entity.setSalesman(salesman);
            entity.setSalesmanCode(salesmanCode);
        }
        entity.setStatus("NORMAL");
        customerService.save(entity);
        saveCustomerAddresses(entity.getCustomerCode(), request.get("addresses"),
                request.containsKey("addresses"));
        return entity;
    }

    private static final List<String> CHANGE_FORBIDDEN_KEYS = List.of(
            "customerName", "customerCode", "priceGroupCode", "customerLevel", "creditLimit",
            "settlementType", "termType", "termDays", "cutoffDay", "paymentDay", "paymentMode",
            "termMonths", "salesman", "salesmanCode", "territory", "routeLine", "channelType",
            "accountPeriodType");

    // ========================================================================
    //  地址三态保存：未提交=不变；空数组=清空；非空=全量替换（同一事务内先删后插）
    // ========================================================================

    @SuppressWarnings("unchecked")
    private void saveCustomerAddresses(String customerCode, Object addressesRaw, boolean submitted) {
        if (customerCode == null || customerCode.isBlank()) return;
        if (!submitted) return; // 未提交 → 不变
        if (!(addressesRaw instanceof List<?> list)) {
            throw new IllegalArgumentException("地址格式不正确");
        }
        jdbc.update("DELETE FROM base_customer_address WHERE customer_code = ?", customerCode);
        if (list.isEmpty()) return; // 明确空数组 → 清空（上面已删除）
        int sort = 0;
        boolean hasDefault = false;
        for (Object o : list) {
            if (!(o instanceof Map<?, ?> raw)) continue;
            Map<String, Object> row = (Map<String, Object>) raw;
            String detail = str(row.get("detailAddress"));
            if (detail.isEmpty()) continue; // 空行跳过
            boolean isDefault = Boolean.TRUE.equals(row.get("isDefault")) && !hasDefault;
            if (isDefault) hasDefault = true;
            BigDecimal longitude = parseCoordinateOrNull(row.get("longitude"), "地址经度", -180, 180);
            BigDecimal latitude = parseCoordinateOrNull(row.get("latitude"), "地址纬度", -90, 90);
            jdbc.update("""
                INSERT INTO base_customer_address
                (address_id, customer_code, address_name, contact_name, contact_mobile,
                 province, city, district, detail_address, longitude, latitude,
                 is_default, sort_order, remark, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'NORMAL')
                """,
                genId("ADDR"), customerCode,
                str(row.get("addressName")), str(row.get("contactName")), str(row.get("contactMobile")),
                str(row.get("province")), str(row.get("city")), str(row.get("district")),
                detail, longitude, latitude,
                isDefault ? 1 : 0, ++sort, str(row.get("remark")));
        }
    }

    // ========================================================================
    //  客户主档字段填充（部分更新只应用出现的字段）
    // ========================================================================

    private void fillCustomerEntity(BaseCustomer entity, Map<String, Object> request) {
        if (request.containsKey("customerCode")) {
            String code = str(request.get("customerCode"));
            entity.setCustomerCode(code.isEmpty() ? entity.getCustomerId() : code);
        }
        if (request.containsKey("customerName")) entity.setCustomerName(str(request.get("customerName")));
        if (request.containsKey("channelType")) entity.setChannelType(str(request.get("channelType")));
        if (request.containsKey("contactName")) entity.setContactName(str(request.get("contactName")));
        if (request.containsKey("mobile")) entity.setMobile(str(request.get("mobile")));
        if (request.containsKey("territory")) entity.setTerritory(str(request.get("territory")));
        if (request.containsKey("routeLine")) entity.setRouteLine(str(request.get("routeLine")));
        if (request.containsKey("salesman")) {
            String salesman = str(request.get("salesman"));
            entity.setSalesman(salesman.isEmpty() ? null : salesman);
            entity.setSalesmanCode(salesman.isEmpty() ? null : resolveSalesmanCode(salesman));
        }
        if (request.containsKey("customerLevel")) entity.setCustomerLevel(str(request.get("customerLevel")));
        if (request.containsKey("creditLimit")) entity.setCreditLimit(toDecimal(request.get("creditLimit"), "信用额度"));
        if (request.containsKey("invoiceTitle")) entity.setInvoiceTitle(str(request.get("invoiceTitle")));
        if (request.containsKey("taxNo")) entity.setTaxNo(str(request.get("taxNo")));
        if (request.containsKey("shippingAddress")) entity.setShippingAddress(str(request.get("shippingAddress")));
        if (request.containsKey("priceGroupCode")) entity.setPriceGroupCode(str(request.get("priceGroupCode")));
        if (request.containsKey("longitude")) entity.setLongitude(parseCoordinate(request.get("longitude"), "经度", -180, 180));
        if (request.containsKey("latitude")) entity.setLatitude(parseCoordinate(request.get("latitude"), "纬度", -90, 90));
        if (request.containsKey("storePhotoUrl")) entity.setStorePhotoUrl(str(request.get("storePhotoUrl")));
        if (request.containsKey("settlementType")) entity.setSettlementType(str(request.get("settlementType")));
        if (request.containsKey("termType")) entity.setTermType(str(request.get("termType")));
        if (request.containsKey("termDays")) entity.setTermDays(parseInt(request.get("termDays"), "账期天数"));
        if (request.containsKey("cutoffDay")) entity.setCutoffDay(str(request.get("cutoffDay")));
        if (request.containsKey("paymentDay")) entity.setPaymentDay(str(request.get("paymentDay")));
        if (request.containsKey("paymentMode")) entity.setPaymentMode(str(request.get("paymentMode")));
        if (request.containsKey("termMonths")) entity.setTermMonths(parseInt(request.get("termMonths"), "账期月数"));
    }

    private String resolveSalesmanCode(String salesman) {
        if (salesman == null || salesman.isBlank()) return null;
        List<String> codes = jdbc.queryForList(
                "SELECT employee_code FROM base_employee WHERE employee_name = ?", String.class, salesman);
        if (codes.size() != 1) {
            throw new IllegalArgumentException(codes.isEmpty()
                    ? "业务员未匹配人员档案，请先核对人员档案"
                    : "业务员姓名在人员档案中不唯一，请先按工号核对人员档案");
        }
        return codes.get(0);
    }

    /** 校验价格组：非空则必须启用中且状态正常。返回 null=通过，否则返回错误信息。 */
    private String validatePriceGroup(Object raw) {
        if (raw == null) return null;
        String code = str(raw);
        if (code.isEmpty()) return null; // 空 = 使用商品默认售价
        try {
            List<Map<String, Object>> rows = jdbc.queryForList(
                    "SELECT enabled, status FROM base_price_group WHERE price_group_code = ?", code);
            if (rows.isEmpty()) return "价格组不存在：" + code;
            Map<String, Object> r = rows.get(0);
            Object en = r.get("enabled"); if (en == null) en = r.get("ENABLED");
            Object st = r.get("status"); if (st == null) st = r.get("STATUS");
            boolean enabled = en instanceof Boolean b ? b : (en instanceof Number n && n.intValue() > 0);
            String status = st == null ? "" : String.valueOf(st);
            if (!"NORMAL".equalsIgnoreCase(status)) return "价格组已停用，不允许引用：" + code;
            if (!enabled) return "价格组未启用，不允许引用：" + code;
        } catch (Exception e) {
            // 表不存在或其他异常，放行不阻塞主流程（与历史 PC 行为一致）
        }
        return null;
    }

    // ========================================================================
    //  坐标解析：非数字/越界一律拒绝；空串视为清空
    // ========================================================================

    private static BigDecimal parseCoordinate(Object raw, String label, int min, int max) {
        BigDecimal v = parseCoordinateOrNull(raw, label, min, max);
        if (v == null && raw != null && !String.valueOf(raw).isBlank()) {
            throw new IllegalArgumentException(label + "超出合法范围");
        }
        return v;
    }

    private static BigDecimal parseCoordinateOrNull(Object raw, String label, int min, int max) {
        if (raw == null || String.valueOf(raw).isBlank()) return null; // 空 = 清空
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

    private static BigDecimal toDecimal(Object raw, String label) {
        if (raw == null) return BigDecimal.ZERO;
        try {
            String s = String.valueOf(raw).replaceAll("[^0-9.\\-]", "");
            if (s.isEmpty()) return BigDecimal.ZERO;
            return new BigDecimal(s);
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException(label + "格式不正确");
        }
    }

    private static Integer parseInt(Object raw, String label) {
        if (raw == null) return 0;
        if (raw instanceof Number n) return n.intValue();
        try {
            String s = String.valueOf(raw).replaceAll("[^0-9\\-]", "");
            if (s.isEmpty()) return 0;
            return Integer.parseInt(s);
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException(label + "格式不正确");
        }
    }

    private static String str(Object v) {
        return v == null ? "" : String.valueOf(v).trim();
    }

    private static String genId(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
    }

    /** 快照：蛇形 key 的字段值 Map（与 BaseController.masterSnapshot 口径一致）。 */
    private static Map<String, Object> snapshot(BaseCustomer entity) {
        try {
            com.fasterxml.jackson.databind.ObjectMapper m = new com.fasterxml.jackson.databind.ObjectMapper();
            Map<String, Object> out = new LinkedHashMap<>();
            @SuppressWarnings("unchecked")
            Map<String, Object> raw = m.convertValue(entity, Map.class);
            raw.forEach((k, v) -> out.put(camelToSnake(k), v == null ? "" : v));
            return out;
        } catch (Exception e) {
            return new LinkedHashMap<>();
        }
    }

    private static String camelToSnake(String s) {
        if (s == null || s.isEmpty()) return s;
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (Character.isUpperCase(c)) {
                if (i > 0) sb.append('_');
                sb.append(Character.toLowerCase(c));
            } else {
                sb.append(c);
            }
        }
        return sb.toString();
    }

    /** 部分更新的前后快照（供操作日志 diff）。 */
    public record CustomerUpdateResult(BaseCustomer entity, Map<String, Object> before, Map<String, Object> after) {
    }
}
