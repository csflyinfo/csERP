package com.erp.sales;

import com.erp.common.security.approval.ApprovalService;
import com.erp.common.security.approval.ApprovalType;
import com.erp.common.util.BillNoGenerator;
import com.erp.inventory.service.InventoryCostService;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;

/** PC 与业务员 APP 共用的销售订单创建、低价授权和创建即锁库逻辑。 */
@Service
public class SalesOrderCreateService {

    private final JdbcTemplate jdbc;
    private final BillNoGenerator billNoGen;
    private final InventoryCostService inventoryCostService;
    private final OperationLogService opLog;
    private final ApprovalService approvalService;
    private final com.erp.base.GoodsImportSupport goodsImportSupport;

    public SalesOrderCreateService(JdbcTemplate jdbc, BillNoGenerator billNoGen,
                                   InventoryCostService inventoryCostService, OperationLogService opLog,
                                   ApprovalService approvalService,
                                   com.erp.base.GoodsImportSupport goodsImportSupport) {
        this.jdbc = jdbc;
        this.billNoGen = billNoGen;
        this.inventoryCostService = inventoryCostService;
        this.opLog = opLog;
        this.approvalService = approvalService;
        this.goodsImportSupport = goodsImportSupport;
    }

    /**
     * 库存不足作为普通校验结果返回，保留 PC 原有 ApiResponse.fail 合同；
     * APP 在幂等动作内把失败结果转成异常，确保订单和幂等占位不会提交为成功。
     */
    @Transactional
    public CreateResult create(Map<String, Object> req) {
        return create(req, null, false);
    }

    /** trustedSalesmanCode 仅允许由已从 JWT 人员主键核实身份的调用方传入。 */
    @Transactional
    public CreateResult create(Map<String, Object> req, String trustedSalesmanCode) {
        return create(req, trustedSalesmanCode, false);
    }

    /** APP 提交即占用信用，必须在生成订单和锁库前过超信用红线；PC 保存仍保留原审核时点。 */
    @Transactional
    public CreateResult createForApp(Map<String, Object> req, String trustedSalesmanCode) {
        return create(req, trustedSalesmanCode, true);
    }

    private CreateResult create(Map<String, Object> req, String trustedSalesmanCode,
                                boolean checkCreditBeforeCreate) {
        String orderId = "SO" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
        String orderNo = billNoGen.nextNo(BillNoGenerator.BillType.SALES_ORDER, "sales_order", "order_no");
        String customerCode = str(req.get("customerCode"));
        String customerName = str(req.get("customerName"));
        String salesman = str(req.get("salesman"));
        String salesmanCode = trustedSalesmanCode == null || trustedSalesmanCode.isBlank()
                ? resolveSalesmanCode(salesman) : trustedSalesmanCode;
        String deliveryType = normalizeDeliveryType(req.get("deliveryType"));
        String warehouse = str(req.get("warehouseId"));
        String priceGroup = str(req.get("priceGroupCode"));
        LocalDate billDate = parseDate(req.get("billDate"));
        LocalDate expectedDelivery = parseDate(req.get("expectedDeliveryDate"));
        String remark = str(req.get("remark"));
        List<Map<String, Object>> details = details(req);
        BigDecimal totalAmount = BigDecimal.ZERO;
        for (Map<String, Object> d : details) totalAmount = totalAmount.add(toBd(d.get("amount")));

        goodsImportSupport.assertBizAllowed(details.stream()
                .map(d -> str(d.get("goodsCode"))).filter(s -> !s.isBlank()).distinct().toList(),
                com.erp.base.GoodsImportSupport.Scene.SALE);
        Map<String, BigDecimal> need = needOfPayload(details);
        String shortage = checkStock(warehouse, need, goodsNames(details));
        if (shortage != null) return new CreateResult(null, orderNo, totalAmount, null, shortage);
        requireLowPriceApproval(details, orderNo, req);
        if (checkCreditBeforeCreate) {
            requireOverCreditApproval(customerCode, customerName, orderNo, totalAmount, req);
        }

        jdbc.update("""
                INSERT INTO sales_order (order_id, order_no, customer, customer_code, salesman, salesman_code, warehouse,
                    bill_date, expected_delivery_date, price_group_code, amount, unpaid_amount, status, creator_name, remark, stock_check, delivery_type)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', ?, ?, ?, ?)
                """, orderId, orderNo, customerName, customerCode, salesman, salesmanCode, warehouse,
                billDate, expectedDelivery, priceGroup, totalAmount, totalAmount, currentCreator(), remark,
                warehouse.isBlank() ? null : "通过", deliveryType);
        for (Map<String, Object> d : details) {
            String detailId = "SOD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbc.update("""
                    INSERT INTO sales_order_detail (detail_id, order_id, goods_code, goods_name, unit_name,
                        unit_level, convert_qty, qty, base_qty, price, amount, tax_rate, line_type, sales_attribute, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, detailId, orderId, str(d.get("goodsCode")), str(d.get("goodsName")), str(d.get("unitId")),
                    toInt(d.get("unitLevel"), 1), toBd(d.get("convertQty")), toBd(d.get("qty")),
                    baseQty(d), toBd(d.get("price")), toBd(d.get("amount")), str(d.get("taxRate")),
                    str(d.get("salesAttribute"), "正常"), str(d.get("salesAttribute"), "正常"), str(d.get("remark")));
        }
        Map<String, BigDecimal> locked = lock(warehouse, need);
        opLog.log(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.CREATE,
                com.erp.system.KeyFields.BIZ_SALES_ORDER, orderId, orderNo,
                "创建销售订单，金额 " + plain(totalAmount)
                        + (locked.isEmpty() ? "（未指定仓库，未占用库存）" : "，按基本单位锁定 "
                        + locked.size() + " 个商品库存，仓库：" + warehouse));
        return new CreateResult(orderId, orderNo, totalAmount,
                warehouse.isBlank() ? "已保存（未指定仓库，未占用库存）" : "已保存并占用库存", null);
    }

    /** 创建和编辑共用的低价红线；商品最低售价为空或不大于 0 表示不限制。 */
    public void requireLowPriceApproval(List<Map<String, Object>> details, String orderNo,
                                        Map<String, Object> req) {
        List<String> breaches = new ArrayList<>();
        for (Map<String, Object> d : details) {
            String goodsCode = str(d.get("goodsCode")).trim();
            if (goodsCode.isEmpty()) continue;
            List<Map<String, Object>> goods = jdbc.queryForList(
                    "SELECT min_sale_price FROM base_goods WHERE goods_code = ?", goodsCode);
            if (goods.isEmpty()) continue;
            BigDecimal minPrice = toBd(pick(goods.get(0), "min_sale_price"));
            BigDecimal price = toBd(d.get("price"));
            if (minPrice.signum() > 0 && price.compareTo(minPrice) < 0) {
                String name = str(d.get("goodsName"));
                breaches.add((name.isBlank() ? goodsCode : name) + " 单价 " + plain(price)
                        + " 低于最低售价 " + plain(minPrice));
            }
        }
        if (!breaches.isEmpty()) {
            approvalService.requireApproval(ApprovalType.LOW_PRICE, "sales.order", orderNo,
                    String.join("；", breaches), str(req.get("approverAccount")), str(req.get("approverPassword")));
        }
    }

    /** APP 创建/改单在落库和变更锁库前，按客户编号检查当前未收与本单金额的合计。 */
    public void requireOverCreditApproval(String customerCode, String customerName, String orderNo,
                                          BigDecimal unpaid, Map<String, Object> req) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT c.customer_name AS customer, c.credit_limit AS credit_limit, "
                        + "(SELECT COALESCE(SUM(a.unreceived_amount), 0) FROM fin_ar a "
                        + "WHERE a.customer = c.customer_name) AS ar_outstanding "
                        + "FROM base_customer c WHERE c.customer_code = ?", customerCode);
        if (rows.isEmpty()) return;
        Map<String, Object> row = rows.get(0);
        checkOverCredit(str(pick(row, "customer"), customerName), toBd(pick(row, "ar_outstanding")),
                unpaid, toBd(pick(row, "credit_limit")), orderNo, req);
    }

    /** PC 审核和快速开单继续使用已落库订单的本单未收金额，保留最终审核防线。 */
    public void requireOverCreditApprovalForOrder(String orderId, String orderNo, Map<String, Object> req) {
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT so.customer AS customer, so.unpaid_amount AS unpaid_amount,
                       c.credit_limit AS credit_limit,
                       (SELECT COALESCE(SUM(a.unreceived_amount), 0) FROM fin_ar a
                          WHERE a.customer = so.customer) AS ar_outstanding
                FROM sales_order so
                LEFT JOIN base_customer c ON c.customer_name = so.customer
                WHERE so.order_id = ?
                """, orderId);
        if (rows.isEmpty()) return;
        Map<String, Object> row = rows.get(0);
        checkOverCredit(str(pick(row, "customer")), toBd(pick(row, "ar_outstanding")),
                toBd(pick(row, "unpaid_amount")), toBd(pick(row, "credit_limit")), orderNo, req);
    }

    /** 信用额度为空或不大于 0 表示不控制；恰好等于额度无需授权。 */
    private void checkOverCredit(String customer, BigDecimal outstanding, BigDecimal unpaid,
                                 BigDecimal creditLimit, String orderNo, Map<String, Object> req) {
        if (creditLimit.signum() <= 0) return;
        BigDecimal after = outstanding.add(unpaid);
        if (after.compareTo(creditLimit) <= 0) return;
        String reason = "客户「" + (customer.isBlank() ? "未指定" : customer) + "」本单计入后应收未收 "
                + plain(after) + " 超过信用额度 " + plain(creditLimit)
                + "（当前未收 " + plain(outstanding) + "＋本单 " + plain(unpaid) + "）";
        approvalService.requireApproval(ApprovalType.OVER_CREDIT, "sales.order", orderNo, reason,
                str(req.get("approverAccount")), str(req.get("approverPassword")));
    }

    /** 所有库存动作统一用基本单位；历史行 base_qty 缺失时按 qty × convert_qty 回退。 */
    public static BigDecimal baseQty(Map<String, Object> detail) {
        BigDecimal stored = toBd(first(detail, "baseQty", "base_qty", "BASE_QTY"));
        if (stored.signum() > 0) return stored;
        BigDecimal qty = toBd(first(detail, "qty", "QTY"));
        BigDecimal convert = toBd(first(detail, "convertQty", "convert_qty", "CONVERT_QTY"));
        return convert.signum() > 0 ? qty.multiply(convert) : qty;
    }

    private Map<String, BigDecimal> needOfPayload(List<Map<String, Object>> details) {
        Map<String, BigDecimal> need = new LinkedHashMap<>();
        for (Map<String, Object> d : details) {
            String code = str(d.get("goodsCode")).trim();
            if (!code.isEmpty()) need.merge(code, baseQty(d), BigDecimal::add);
        }
        return need;
    }

    private String checkStock(String warehouse, Map<String, BigDecimal> need, Map<String, String> names) {
        if (warehouse == null || warehouse.isBlank()) return null;
        for (Map.Entry<String, BigDecimal> entry : need.entrySet()) {
            BigDecimal want = entry.getValue();
            if (want.signum() <= 0) continue;
            BigDecimal available = inventoryCostService.getAvailableQty(entry.getKey(), warehouse);
            if (available.compareTo(want) < 0) {
                String name = str(names.get(entry.getKey()));
                return "商品【" + entry.getKey() + (name.isBlank() ? "" : " " + name) + "】库存不足：本单需基本单位 "
                        + plain(want) + "，" + warehouse + " 可用 " + plain(available);
            }
        }
        return null;
    }

    private Map<String, BigDecimal> lock(String warehouse, Map<String, BigDecimal> need) {
        Map<String, BigDecimal> locked = new LinkedHashMap<>();
        if (warehouse == null || warehouse.isBlank()) return locked;
        for (Map.Entry<String, BigDecimal> entry : need.entrySet()) {
            if (entry.getValue().signum() <= 0) continue;
            inventoryCostService.lockStock(entry.getKey(), warehouse, entry.getValue());
            locked.put(entry.getKey(), entry.getValue());
        }
        return locked;
    }

    private static Map<String, String> goodsNames(List<Map<String, Object>> details) {
        Map<String, String> names = new HashMap<>();
        for (Map<String, Object> d : details) {
            String code = str(d.get("goodsCode")).trim();
            if (!code.isEmpty()) names.putIfAbsent(code, str(d.get("goodsName")));
        }
        return names;
    }

    private String resolveSalesmanCode(String salesman) {
        if (salesman == null || salesman.isBlank()) return null;
        List<String> codes = jdbc.queryForList(
                "SELECT employee_code FROM base_employee WHERE employee_name = ? AND status = 'NORMAL'",
                String.class, salesman);
        if (codes.size() != 1) {
            throw new IllegalArgumentException(codes.isEmpty() ? "业务员未匹配有效人员档案，请重新选择"
                    : "业务员姓名在人员档案中不唯一，请先按工号核对人员档案");
        }
        return codes.get(0);
    }

    @SuppressWarnings("unchecked")
    private static List<Map<String, Object>> details(Map<String, Object> req) {
        return req.get("details") instanceof List<?> list
                ? (List<Map<String, Object>>) list : new ArrayList<>();
    }

    private static String currentCreator() {
        var principal = com.erp.common.security.CurrentUser.get();
        return principal != null && principal.displayName() != null && !principal.displayName().isBlank()
                ? principal.displayName() : "系统管理员";
    }

    private static String normalizeDeliveryType(Object value) {
        String type = str(value, "DELIVERY").trim().toUpperCase(Locale.ROOT);
        if (!"DELIVERY".equals(type) && !"SELF_PICKUP".equals(type)) {
            throw new IllegalArgumentException("配送方式仅支持 DELIVERY 或 SELF_PICKUP");
        }
        return type;
    }

    private static LocalDate parseDate(Object value) {
        String text = str(value);
        return text.isBlank() ? null : LocalDate.parse(text);
    }

    private static Object pick(Map<String, Object> row, String key) {
        if (row.containsKey(key)) return row.get(key);
        String upper = key.toUpperCase(Locale.ROOT);
        return row.get(upper);
    }

    private static int toInt(Object value, int fallback) {
        if (value == null || str(value).isBlank()) return fallback;
        return new BigDecimal(String.valueOf(value)).intValue();
    }

    private static Object first(Map<String, Object> row, String... keys) {
        for (String key : keys) {
            if (row.containsKey(key) && row.get(key) != null) return row.get(key);
        }
        return null;
    }

    private static BigDecimal toBd(Object value) {
        if (value == null || str(value).isBlank()) return BigDecimal.ZERO;
        if (value instanceof BigDecimal decimal) return decimal;
        return new BigDecimal(String.valueOf(value));
    }

    private static String plain(BigDecimal value) {
        return value.stripTrailingZeros().toPlainString();
    }

    private static String str(Object value) {
        return value == null ? "" : String.valueOf(value);
    }

    private static String str(Object value, String fallback) {
        String text = str(value);
        return text.isBlank() ? fallback : text;
    }

    public record CreateResult(String orderId, String orderNo, BigDecimal amount,
                               String effect, String error) {
        public boolean success() { return error == null; }

        public Map<String, Object> toMap() {
            Map<String, Object> out = new HashMap<>();
            out.put("orderId", orderId);
            out.put("orderNo", orderNo);
            out.put("amount", amount);
            out.put("effect", effect);
            out.put("success", success());
            return out;
        }
    }
}
