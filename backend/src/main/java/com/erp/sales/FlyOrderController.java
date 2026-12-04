package com.erp.sales;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.RequirePerm;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.purchase.PurchaseController;
import com.erp.purchase.PurchaseReceiptController;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.util.*;

/**
 * 飞单模块：供应商直送客户，飞单指定一个正常状态的虚拟仓作为账面对转仓库。
 * <p>审核时按正常采销流程一键生成并自动审核全链路：
 * 采购订单 → 采购入库单 → 采购收货单 → 应付(fin_ap)；
 * 销售订单 → 销售出库单 → 销售发货单(全部签收) → 应收(fin_ar)。
 * <p>六张采销单据 biz_type='FLY_DIRECT'（飞单直发），进入采销报表取数范围并可与正常单区分。
 * <p>虚拟仓内采购入库加库存、销售出库扣库存，批次/余额最终结存为 0，不经过实物仓。
 */
@RestController
public class FlyOrderController {

    /** 飞单导出为中文表头，脱敏需把中文列名映射回字段权限码（PRD-28 卡片6）。 */
    private static final Map<String, String> FLY_EXPORT_FIELDS = Map.of(
            "采购价", "VIEW_PURCHASE_PRICE",
            "销售价", "VIEW_SALE_PRICE",
            "采购金额", "VIEW_PURCHASE_AMOUNT",
            "销售金额", "VIEW_SALE_AMOUNT",
            "毛利", "VIEW_PROFIT");

    private final JdbcTemplate jdbcTemplate;
    private final BillNoGenerator billNoGen;
    private final com.erp.system.OperationLogService opLog;
    private final com.erp.common.security.datascope.DataScopeService dataScope;
    private final com.erp.common.security.FieldMasker fieldMasker;
    private final BizDayCloseGuard dayCloseGuard;
    private final com.erp.base.GoodsImportSupport goodsImportSupport;
    private final PurchaseController purchaseController;
    private final PurchaseReceiptController purchaseReceiptController;
    private final SalesOutboundController salesOutboundController;
    private final SalesReceiptController salesReceiptController;
    private final com.erp.report.dws.PurchaseDwsService purchaseDwsService;
    private final com.erp.report.dws.SalesDwsService salesDwsService;
    private final com.erp.report.dws.ReportDimGoodsService dimGoodsService;
    private final com.erp.finance.account.CustomerAccountService customerAccountService;

    public FlyOrderController(JdbcTemplate jdbcTemplate, BillNoGenerator billNoGen,
                              com.erp.system.OperationLogService opLog,
                              com.erp.common.security.datascope.DataScopeService dataScope,
                              com.erp.common.security.FieldMasker fieldMasker,
                              BizDayCloseGuard dayCloseGuard,
                              com.erp.base.GoodsImportSupport goodsImportSupport,
                              PurchaseController purchaseController,
                              PurchaseReceiptController purchaseReceiptController,
                              SalesOutboundController salesOutboundController,
                              SalesReceiptController salesReceiptController,
                              com.erp.report.dws.PurchaseDwsService purchaseDwsService,
                              com.erp.report.dws.SalesDwsService salesDwsService,
                              com.erp.report.dws.ReportDimGoodsService dimGoodsService,
                              com.erp.finance.account.CustomerAccountService customerAccountService) {
        this.jdbcTemplate = jdbcTemplate;
        this.billNoGen = billNoGen;
        this.opLog = opLog;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
        this.dayCloseGuard = dayCloseGuard;
        this.goodsImportSupport = goodsImportSupport;
        this.purchaseController = purchaseController;
        this.purchaseReceiptController = purchaseReceiptController;
        this.salesOutboundController = salesOutboundController;
        this.salesReceiptController = salesReceiptController;
        this.purchaseDwsService = purchaseDwsService;
        this.salesDwsService = salesDwsService;
        this.dimGoodsService = dimGoodsService;
        this.customerAccountService = customerAccountService;
    }

    /** 飞单保存（创建/编辑）时校验商品可销售，首个违规商品抛中文异常。 */
    private void assertSaleAllowed(List<Map<String, Object>> details) {
        goodsImportSupport.assertBizAllowed(
                details.stream().map(d -> str(d.get("goodsCode"))).filter(s -> !s.isBlank()).distinct().toList(),
                com.erp.base.GoodsImportSupport.Scene.SALE);
    }

    /**
     * 校验仓库编码对应「状态正常的虚拟仓」，返回仓库行（含 warehouse_name）。
     * 不存在/已停用/非虚拟仓均抛中文 IllegalArgumentException。
     */
    private Map<String, Object> assertNormalVirtualWarehouse(String warehouseCode) {
        if (warehouseCode.isBlank()) throw new IllegalArgumentException("请选择仓库");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList("""
                SELECT warehouse_code, warehouse_name, warehouse_type, status
                FROM base_warehouse
                WHERE warehouse_code = ? OR warehouse_id = ?
                """, warehouseCode, warehouseCode);
        if (rows.isEmpty()) throw new IllegalArgumentException("仓库不存在：" + warehouseCode);
        Map<String, Object> w = rows.get(0);
        if (!"NORMAL".equals(str(pickCS(w, "status")))) {
            throw new IllegalArgumentException("仓库 " + str(pickCS(w, "warehouse_name")) + " 已停用，无法选择");
        }
        if (!"虚拟仓".equals(str(pickCS(w, "warehouse_type")))) {
            throw new IllegalArgumentException("仓库仅可选择虚拟仓，" + str(pickCS(w, "warehouse_name")) + " 不是虚拟仓");
        }
        return w;
    }

    /**
     * 飞单数据范围目标：客户/供应商/业务员/建档人 + 商品分类/品牌按明细行。
     */
    private com.erp.common.security.datascope.DataScopeService.ScopeTarget flyScopeTarget() {
        return dataScope.target()
                .customer("f.customer_name").supplier("f.supplier_name")
                .salesman("f.salesman").creator("f.creator_name")
                .goodsLines("f.fly_id", "fly_order_detail", "fly_id");
    }

    // ====================== 创建飞单（草稿） ======================

    @RequirePerm(value = "sales.flying.add", name = "新增")
    @PostMapping("/sales/fly-order/create")
    @Transactional
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> req) {
        String flyId = "FD" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
        String flyNo = billNoGen.nextNo(BillNoGenerator.BillType.FLY_ORDER, "fly_order", "fly_no");
        String supplierCode = str(req.get("supplierCode"));
        String supplierName = str(req.get("supplierName"));
        String customerCode = str(req.get("customerCode"));
        String customerName = str(req.get("customerName"));
        String salesman = str(req.get("salesman"));
        String warehouseCode = str(req.get("warehouseCode"));
        LocalDate billDate = parseDate(req.get("billDate"));
        String remark = str(req.get("remark"));

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> details = req.get("details") instanceof List<?> l
                ? (List<Map<String, Object>>) l : new ArrayList<>();

        BigDecimal purchaseTotal = BigDecimal.ZERO;
        BigDecimal salesTotal = BigDecimal.ZERO;
        for (Map<String, Object> d : details) {
            purchaseTotal = purchaseTotal.add(toBd(d.get("purchaseAmount")));
            salesTotal = salesTotal.add(toBd(d.get("salesAmount")));
        }
        BigDecimal profit = salesTotal.subtract(purchaseTotal);

        // 仓库：仅允许状态正常的虚拟仓
        Map<String, Object> warehouse = assertNormalVirtualWarehouse(warehouseCode);
        String warehouseName = str(pickCS(warehouse, "warehouse_name"));

        // 采销准入：飞单是销售通道，设备辅材/包装物/兑换物不可销售
        assertSaleAllowed(details);

        jdbcTemplate.update("""
                INSERT INTO fly_order (fly_id, fly_no, supplier_code, supplier_name, customer_code, customer_name,
                    salesman, warehouse_code, warehouse_name, bill_date, purchase_amount, sales_amount, profit_amount,
                    status, remark, creator_name)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'DRAFT', ?, ?)
                """,
                flyId, flyNo, supplierCode, supplierName, customerCode, customerName,
                salesman, warehouseCode, warehouseName, billDate, purchaseTotal, salesTotal, profit,
                remark, "系统管理员");

        for (Map<String, Object> d : details) {
            String detailId = "FDD" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO fly_order_detail (detail_id, fly_id, goods_code, goods_name, spec, unit_name,
                        unit_level, convert_qty, qty, purchase_price, sales_price, purchase_amount, sales_amount,
                        tax_rate, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, flyId,
                    str(d.get("goodsCode")), str(d.get("goodsName")), str(d.get("spec")),
                    str(d.get("unitName")), toInt(d.get("unitLevel"), 1), toBd(d.get("convertQty")),
                    toBd(d.get("qty")), toBd(d.get("purchasePrice")), toBd(d.get("salesPrice")),
                    toBd(d.get("purchaseAmount")), toBd(d.get("salesAmount")),
                    str(d.get("taxRate")), str(d.get("remark")));
        }

        Map<String, Object> out = new HashMap<>();
        out.put("flyId", flyId);
        out.put("flyNo", flyNo);
        out.put("status", "DRAFT");
        out.put("success", true);
        flyLog(com.erp.system.OperationAction.CREATE, flyNo, "新增快速开单 " + flyNo);
        return ApiResponse.ok(out);
    }

    // ====================== 更新飞单（仅草稿） ======================

    @RequirePerm(value = "sales.flying.edit", name = "修改")
    @PostMapping("/sales/fly-order/update")
    @Transactional
    public ApiResponse<Map<String, Object>> update(@RequestBody Map<String, Object> req) {
        String flyId = str(req.get("flyId"));
        if (flyId.isBlank()) return ApiResponse.fail("400", "缺少 flyId");

        List<Map<String, Object>> exist = jdbcTemplate.queryForList(
                "SELECT status FROM fly_order WHERE fly_id = ?", flyId);
        if (exist.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        String status = str(pickCS(exist.get(0), "status"));
        if (!"DRAFT".equals(status)) return ApiResponse.fail("400", "只有待审核飞单可编辑");

        String supplierCode = str(req.get("supplierCode"));
        String supplierName = str(req.get("supplierName"));
        String customerCode = str(req.get("customerCode"));
        String customerName = str(req.get("customerName"));
        String salesman = str(req.get("salesman"));
        String warehouseCode = str(req.get("warehouseCode"));
        LocalDate billDate = parseDate(req.get("billDate"));
        String remark = str(req.get("remark"));

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> details = req.get("details") instanceof List<?> l
                ? (List<Map<String, Object>>) l : new ArrayList<>();

        BigDecimal purchaseTotal = BigDecimal.ZERO;
        BigDecimal salesTotal = BigDecimal.ZERO;
        for (Map<String, Object> d : details) {
            purchaseTotal = purchaseTotal.add(toBd(d.get("purchaseAmount")));
            salesTotal = salesTotal.add(toBd(d.get("salesAmount")));
        }
        BigDecimal profit = salesTotal.subtract(purchaseTotal);

        // 仓库：仅允许状态正常的虚拟仓
        Map<String, Object> warehouse = assertNormalVirtualWarehouse(warehouseCode);
        String warehouseName = str(pickCS(warehouse, "warehouse_name"));

        // 采销准入：改单明细同样必须满足可销售约束
        assertSaleAllowed(details);

        jdbcTemplate.update("""
                UPDATE fly_order SET supplier_code=?, supplier_name=?, customer_code=?, customer_name=?,
                    salesman=?, warehouse_code=?, warehouse_name=?, bill_date=?, purchase_amount=?, sales_amount=?,
                    profit_amount=?, remark=?
                WHERE fly_id=?
                """,
                supplierCode, supplierName, customerCode, customerName,
                salesman, warehouseCode, warehouseName, billDate, purchaseTotal, salesTotal, profit,
                remark, flyId);

        jdbcTemplate.update("DELETE FROM fly_order_detail WHERE fly_id = ?", flyId);
        for (Map<String, Object> d : details) {
            String detailId = "FDD" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO fly_order_detail (detail_id, fly_id, goods_code, goods_name, spec, unit_name,
                        unit_level, convert_qty, qty, purchase_price, sales_price, purchase_amount, sales_amount,
                        tax_rate, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, flyId,
                    str(d.get("goodsCode")), str(d.get("goodsName")), str(d.get("spec")),
                    str(d.get("unitName")), toInt(d.get("unitLevel"), 1), toBd(d.get("convertQty")),
                    toBd(d.get("qty")), toBd(d.get("purchasePrice")), toBd(d.get("salesPrice")),
                    toBd(d.get("purchaseAmount")), toBd(d.get("salesAmount")),
                    str(d.get("taxRate")), str(d.get("remark")));
        }

        Map<String, Object> out = new HashMap<>();
        out.put("flyId", flyId);
        out.put("success", true);
        flyLog(com.erp.system.OperationAction.UPDATE,
                String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))),
                "修改快速开单 " + String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))));
        return ApiResponse.ok(out);
    }

    // ====================== 分页查询（带筛选） ======================

    @RequirePerm(value = "sales.flying.view", name = "查看")
    @PostMapping("/sales/fly-order/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        Map<String, Object> filters = request.filters();
        LocalDate dateFrom = parseDate(filters != null ? filters.get("dateFrom") : null);
        LocalDate dateTo = parseDate(filters != null ? filters.get("dateTo") : null);
        String customerCode = filters != null ? str(filters.get("customerCode")) : "";
        String supplierCode = filters != null ? str(filters.get("supplierCode")) : "";
        String status = filters != null ? str(filters.get("status")).trim() : "";

        // 数据范围（PRD-28 §5.3）：按客户/供应商/业务员/建档人 + 商品明细行过滤
        var scope = flyScopeTarget().build();
        StringBuilder sql = new StringBuilder("""
                SELECT f.fly_id, f.fly_no, f.supplier_code, f.supplier_name, f.customer_code, f.customer_name,
                       f.salesman, f.warehouse_code, f.warehouse_name, f.bill_date, f.purchase_amount,
                       f.sales_amount, f.profit_amount, f.status,
                       f.purchase_order_no, f.sales_order_no, f.remark, f.creator_name, f.create_time,
                       f.audit_user, f.audit_time
                FROM fly_order f WHERE 1=1
                """);
        List<Object> params = new ArrayList<>();

        if (dateFrom != null) { sql.append(" AND f.bill_date >= ?"); params.add(dateFrom); }
        if (dateTo != null) { sql.append(" AND f.bill_date <= ?"); params.add(dateTo); }
        if (!customerCode.isBlank()) { sql.append(" AND f.customer_code = ?"); params.add(customerCode); }
        if (!supplierCode.isBlank()) { sql.append(" AND f.supplier_code = ?"); params.add(supplierCode); }
        if (!status.isBlank()) { sql.append(" AND f.status = ?"); params.add(status); }
        scope.appendTo(sql, params);

        sql.append(" ORDER BY f.create_time DESC, f.fly_no DESC");

        List<Map<String, Object>> rows = jdbcTemplate.queryForList(sql.toString(), params.toArray());
        List<Map<String, Object>> mapped = new ArrayList<>();
        for (Map<String, Object> r : rows) {
            Map<String, Object> row = camelize(r);
            // 列表「仓库」列按 warehouse 取值（EXACT_TITLE_MAP），补同名别名
            row.put("warehouse", row.get("warehouseName"));
            String st = String.valueOf(row.getOrDefault("status", ""));
            row.put("statusText", switch (st) {
                case "DRAFT" -> "待审核";
                case "APPROVED" -> "已审核";
                case "CANCELLED" -> "已作废";
                default -> st;
            });
            Object creator = row.getOrDefault("creatorName", "");
            Object createdAt = row.getOrDefault("createTime", "");
            row.put("creatorInfo", (creator == null ? "" : creator) + " " + (createdAt == null ? "" : createdAt));
            mapped.add(row);
        }
        // SQL 已处理筛选条件，PageResult 只做分页；避免 PageResult.of 的文本过滤将 dateFrom/dateTo 等作为子串误杀
        PageRequest paginationOnly = new PageRequest(request.pageNo(), request.pageSize(), request.sortField(), request.sortOrder(), java.util.Map.of());
        fieldMasker.mask(mapped, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(PageResult.of(mapped, paginationOnly));
    }

    // ====================== 查询明细 ======================

    @RequirePerm(value = "sales.flying.view", name = "查看")
    @GetMapping("/sales/fly-order/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestParam String flyId) {
        List<Map<String, Object>> heads = jdbcTemplate.queryForList(
                "SELECT * FROM fly_order WHERE fly_id = ? OR fly_no = ?", flyId, flyId);
        if (heads.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        Map<String, Object> head = camelize(heads.get(0));
        String realFlyId = String.valueOf(head.get("flyId"));
        // 数据范围行级校验：无权查看时与「不存在」同样回 404（PRD-28 §5.3）
        var scope = flyScopeTarget().build();
        StringBuilder cntSql = new StringBuilder("SELECT COUNT(*) FROM fly_order f WHERE f.fly_id = ?");
        List<Object> cntArgs = new ArrayList<>();
        cntArgs.add(realFlyId);
        scope.appendTo(cntSql, cntArgs);
        Integer inScope = jdbcTemplate.queryForObject(cntSql.toString(), Integer.class, cntArgs.toArray());
        if (inScope == null || inScope == 0) return ApiResponse.fail("404", "飞单不存在或无权查看");
        // 商品分类/品牌受限时，明细行只回可见商品
        StringBuilder dSql = new StringBuilder("SELECT * FROM fly_order_detail WHERE fly_id = ?");
        List<Object> dArgs = new ArrayList<>();
        dArgs.add(realFlyId);
        if (scope.isGoodsRestricted()) {
            dSql.append(" AND ");
            scope.appendGoodsCodeCondition("goods_code", dSql, dArgs);
        }
        dSql.append(" ORDER BY detail_id");
        List<Map<String, Object>> details = jdbcTemplate.queryForList(dSql.toString(), dArgs.toArray());
        head.put("details", details.stream().map(FlyOrderController::camelize).toList());
        fieldMasker.mask(head, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(head);
    }

    // ====================== 商品价格自动带出 ======================

    /**
     * 根据商品+供应商+客户+单位级别，自动带出采购价和销售价。
     * <p>采购价：unit_config JSON 中的 purchasePrice → 兜底 base_goods.latest_purchase_price
     * <p>销售价：客户价格组(base_price_group_item) → 客户最近售价 → 兜底 base_goods.suggested_retail_price / standard_price
     */
    @RequirePerm(value = "sales.flying.view", name = "查看")
    @GetMapping("/sales/fly-order/goods-price")
    public ApiResponse<Map<String, Object>> goodsPrice(
            @RequestParam String goodsCode,
            @RequestParam(required = false) String customerCode,
            @RequestParam(defaultValue = "1") int unitLevel) {

        Map<String, Object> out = new HashMap<>();
        out.put("goodsCode", goodsCode);
        out.put("unitLevel", unitLevel);

        // 查商品档案
        List<Map<String, Object>> goodsRows = jdbcTemplate.queryForList(
                "SELECT goods_code, goods_name, spec, base_unit, unit_config, latest_purchase_price, " +
                "suggested_retail_price, standard_price, tax_rate FROM base_goods WHERE goods_code = ? OR goods_id = ?",
                goodsCode, goodsCode);
        if (goodsRows.isEmpty()) {
            out.put("purchasePrice", BigDecimal.ZERO);
            out.put("salesPrice", BigDecimal.ZERO);
            out.put("taxRate", "");
            out.put("unitName", "");
            out.put("units", Collections.emptyList());
            return ApiResponse.ok(out);
        }
        Map<String, Object> g = goodsRows.get(0);
        String unitConfig = str(pickCS(g, "unit_config"));
        String taxRate = str(pickCS(g, "tax_rate"));

        // 解析 unit_config，提取单位列表和对应价格
        List<Map<String, Object>> units = parseUnitConfig(unitConfig);
        out.put("units", units);
        // 税率库存纯数字（V122），飞单明细口径带 %
        out.put("taxRate", taxRate.isBlank() ? "" : (taxRate.endsWith("%") ? taxRate : taxRate + "%"));

        // 选中的单位信息
        int idx = unitLevel - 1;
        String unitName = "";
        BigDecimal convertQty = BigDecimal.ONE;
        BigDecimal cfgPurchasePrice = BigDecimal.ZERO;
        BigDecimal cfgStandardPrice = BigDecimal.ZERO;
        if (idx >= 0 && idx < units.size()) {
            Map<String, Object> u = units.get(idx);
            unitName = str(u.get("unitName"));
            convertQty = toBd(u.get("convertQty"));
            cfgPurchasePrice = toBd(u.get("purchasePrice"));
            cfgStandardPrice = toBd(u.get("standardPrice"));
        }
        if (unitName.isEmpty()) unitName = str(pickCS(g, "base_unit"));
        out.put("unitName", unitName);
        out.put("convertQty", convertQty);

        // === 采购价 ===
        BigDecimal purchasePrice = cfgPurchasePrice;
        if (purchasePrice.signum() == 0) {
            // 兜底：latest_purchase_price × convertQty（大单位时乘换算率）
            BigDecimal basePurchase = toBd(pickCS(g, "latest_purchase_price"));
            purchasePrice = basePurchase.multiply(convertQty);
        }
        out.put("purchasePrice", purchasePrice);

        // === 销售价（按销售订单取价逻辑） ===
        BigDecimal salesPrice = BigDecimal.ZERO;

        // 1. 客户价格组
        if (customerCode != null && !customerCode.isBlank()) {
            try {
                List<Map<String, Object>> custRows = jdbcTemplate.queryForList(
                        "SELECT price_group_code FROM base_customer WHERE customer_code = ?", customerCode);
                if (!custRows.isEmpty()) {
                    String pgCode = str(pickCS(custRows.get(0), "price_group_code"));
                    if (!pgCode.isBlank()) {
                        List<Map<String, Object>> pgRows = jdbcTemplate.queryForList(
                                "SELECT price FROM base_price_group_item WHERE goods_code = ? AND price_group_code = ? AND unit_level = ? AND is_active = TRUE",
                                goodsCode, pgCode, unitLevel);
                        if (!pgRows.isEmpty()) {
                            salesPrice = toBd(pickCS(pgRows.get(0), "price"));
                        }
                    }
                }
            } catch (Exception ignored) {}
        }

        // 2. 客户最近售价
        if (salesPrice.signum() == 0 && customerCode != null && !customerCode.isBlank()) {
            try {
                List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                        "SELECT d.price FROM sales_order_detail d " +
                        "JOIN sales_order o ON o.order_id = d.order_id " +
                        "WHERE d.goods_code = ? AND o.customer_code = ? AND d.price > 0 " +
                        "ORDER BY o.create_time DESC LIMIT 1", goodsCode, customerCode);
                if (!rows.isEmpty()) {
                    salesPrice = toBd(pickCS(rows.get(0), "price"));
                }
            } catch (Exception ignored) {}
        }

        // 3. unit_config 中的 standardPrice
        if (salesPrice.signum() == 0) {
            salesPrice = cfgStandardPrice;
        }

        // 4. 兜底：商品建议零售价 / 标准售价 × convertQty
        if (salesPrice.signum() == 0) {
            BigDecimal suggested = toBd(pickCS(g, "suggested_retail_price"));
            if (suggested.signum() > 0) {
                salesPrice = suggested.multiply(convertQty);
            } else {
                BigDecimal std = toBd(pickCS(g, "standard_price"));
                salesPrice = std.multiply(convertQty);
            }
        }
        out.put("salesPrice", salesPrice);

        // PRD-28 卡片6：飞单选商品自动带价同属查看链路（含 units 内价格），按字段权限脱敏；
        // 无价格字段权的角色在飞单抽屉里价格列同样隐藏，行为一致
        fieldMasker.mask(out, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(out);
    }

    // ====================== 审核飞单（核心） ======================

    @RequirePerm(value = "sales.flying.audit", name = "审核")
    @PostMapping("/sales/fly-order/audit")
    @Transactional
    public ApiResponse<Map<String, Object>> audit(@RequestBody Map<String, Object> req) {
        String flyId = str(req.get("flyId"));
        if (flyId.isBlank()) flyId = str(req.get("flyNo"));
        if (flyId.isBlank()) return ApiResponse.fail("400", "缺少 flyId");

        // 查飞单
        List<Map<String, Object>> flyRows = jdbcTemplate.queryForList(
                "SELECT * FROM fly_order WHERE fly_id = ? OR fly_no = ?", flyId, flyId);
        if (flyRows.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        Map<String, Object> fly = flyRows.get(0);
        String realFlyId = str(pickCS(fly, "fly_id"));
        String status = str(pickCS(fly, "status"));
        if (!"DRAFT".equals(status)) return ApiResponse.fail("400", "只有待审核飞单可审核，当前状态：" + status);

        // 业务日结（PRD-33 §5.3）【回填】：飞单审核即生成已审核采销单与应收应付，生效日恒为当天。
        // 先校验当天是否已封单；头表 bill_date 与联动单据日期审核时统一回填为当天（见下方各处写入）
        LocalDate effectiveDate = LocalDate.now();
        dayCloseGuard.assertWritable(effectiveDate, "快速开单", str(pickCS(fly, "fly_no")));

        String supplierCode = str(pickCS(fly, "supplier_code"));
        String supplierName = str(pickCS(fly, "supplier_name"));
        String customerCode = str(pickCS(fly, "customer_code"));
        String customerName = str(pickCS(fly, "customer_name"));
        String salesman = str(pickCS(fly, "salesman"));
        String salesmanCode = resolveSalesmanCode(salesman);
        String warehouseCode = str(pickCS(fly, "warehouse_code"));
        String warehouseName = str(pickCS(fly, "warehouse_name"));
        if (warehouseCode.isBlank() || warehouseName.isBlank()) {
            throw new IllegalArgumentException("飞单未指定仓库，无法审核");
        }
        BigDecimal purchaseTotal = toBd(pickCS(fly, "purchase_amount"));
        BigDecimal salesTotal = toBd(pickCS(fly, "sales_amount"));

        // 查明细
        List<Map<String, Object>> details = jdbcTemplate.queryForList(
                "SELECT * FROM fly_order_detail WHERE fly_id = ? ORDER BY detail_id", realFlyId);

        // 同商品采购入库/销售出库使用同一批次：未指定批次时按审核日（当天）生成 YYYYMMDD
        String todayBatch = effectiveDate.format(java.time.format.DateTimeFormatter.ofPattern("yyyyMMdd"));

        // ============ 1. 生成采购订单 (purchase_order + pur_order) ============
        String poId = "PO" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
        String poNo = billNoGen.nextNo(BillNoGenerator.BillType.PURCHASE_ORDER, "purchase_order", "order_no");

        jdbcTemplate.update("""
                INSERT INTO purchase_order (order_id, order_no, supplier_code, supplier_name, buyer, warehouse,
                    bill_date, amount, paid_amount, unpaid_amount, inbound_status, payment_status,
                    status, creator_name, audit_info, remark, biz_type)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, '未入库', '未付款', 'APPROVED', ?, '飞单审核自动生成', ?, 'FLY_DIRECT')
                """,
                poId, poNo, supplierCode, supplierName, salesman, warehouseName, effectiveDate,
                purchaseTotal, purchaseTotal, "系统管理员",
                "飞单 " + str(pickCS(fly, "fly_no")) + " 自动生成");

        for (Map<String, Object> d : details) {
            String detailId = "POD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO purchase_order_detail (detail_id, order_id, goods_code, goods_name, spec, unit_name,
                        unit_level, convert_qty, qty, base_qty, price, amount, tax_rate, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, poId,
                    str(pickCS(d, "goods_code")), str(pickCS(d, "goods_name")), str(pickCS(d, "spec")),
                    str(pickCS(d, "unit_name")), toInt(pickCS(d, "unit_level"), 1), toBd(pickCS(d, "convert_qty")),
                    toBd(pickCS(d, "qty")), toBd(pickCS(d, "qty")).multiply(toBd(pickCS(d, "convert_qty"))),
                    toBd(pickCS(d, "purchase_price")), toBd(pickCS(d, "purchase_amount")),
                    str(pickCS(d, "tax_rate")), "飞单生成");
        }

        // 同步写入 pur_order（报表统计兼容）
        jdbcTemplate.update("""
                INSERT INTO pur_order (order_id, order_no, supplier, buyer, warehouse, bill_date, amount,
                    inbound_amount, payment_status, arrival_status, status, creator_info, cost_amount, audit_info)
                VALUES (?, ?, ?, ?, ?, ?, ?, 0, '未付款', '未入库', 'APPROVED', ?, ?, '飞单审核自动生成')
                """,
                poId, poNo, supplierName, salesman, warehouseName, effectiveDate, purchaseTotal,
                "系统管理员", purchaseTotal);

        for (Map<String, Object> d : details) {
            String detailId = "POD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO pur_order_detail (detail_id, order_id, line_type, goods_code, goods_name, unit_name,
                        qty, price, tax_rate, amount, cost_amount)
                    VALUES (?, ?, '正常', ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, poId,
                    str(pickCS(d, "goods_code")), str(pickCS(d, "goods_name")), str(pickCS(d, "unit_name")),
                    toBd(pickCS(d, "qty")), toBd(pickCS(d, "purchase_price")),
                    str(pickCS(d, "tax_rate")), toBd(pickCS(d, "purchase_amount")),
                    toBd(pickCS(d, "purchase_amount")));
        }

        // ============ 2. 采购订单 → 采购入库单（PENDING 后立即审核） ============
        List<Map<String, Object>> inboundDetails = new ArrayList<>();
        for (Map<String, Object> d : details) {
            Map<String, Object> line = new HashMap<>();
            line.put("goodsCode", str(pickCS(d, "goods_code")));
            line.put("goodsName", str(pickCS(d, "goods_name")));
            line.put("unitName", str(pickCS(d, "unit_name")));
            line.put("receivedQty", toBd(pickCS(d, "qty")));
            line.put("price", toBd(pickCS(d, "purchase_price")));
            line.put("batchNo", todayBatch);
            line.put("productionDate", effectiveDate.toString());
            inboundDetails.add(line);
        }
        Map<String, Object> inboundReq = new HashMap<>();
        inboundReq.put("sourceOrder", poNo);
        inboundReq.put("supplier", supplierName);
        inboundReq.put("warehouse", warehouseName);
        inboundReq.put("billDate", effectiveDate.toString());
        inboundReq.put("details", inboundDetails);
        Map<String, Object> inboundCreated = unwrap(
                purchaseController.createInbound(inboundReq), "生成采购入库单");
        String inboundId = str(inboundCreated.get("inboundId"));
        String inboundNo = str(inboundCreated.get("inboundNo"));
        jdbcTemplate.update("UPDATE pur_inbound SET biz_type = 'FLY_DIRECT' WHERE inbound_id = ?", inboundId);

        // ============ 3. 审核采购入库单（写虚拟仓库存，自动生成采购收货单） ============
        Map<String, Object> inboundAudited = unwrap(
                purchaseController.auditInbound(new PurchaseController.AuditRequest(inboundId, null)),
                "审核采购入库单");
        String cgshNo = str(inboundAudited.get("receiptNo"));
        if (cgshNo.isBlank()) {
            throw new IllegalArgumentException("采购入库单审核未返回收货单号：" + inboundNo);
        }
        List<Map<String, Object>> cgshHeads = jdbcTemplate.queryForList(
                "SELECT receipt_id FROM pur_receipt WHERE receipt_no = ?", cgshNo);
        if (cgshHeads.isEmpty()) throw new IllegalArgumentException("采购收货单不存在：" + cgshNo);
        String cgshId = str(pickCS(cgshHeads.get(0), "receipt_id"));
        jdbcTemplate.update("UPDATE pur_receipt SET biz_type = 'FLY_DIRECT' WHERE receipt_id = ?", cgshId);

        // ============ 4. 审核采购收货单 → 应付 fin_ap ============
        Map<String, Object> cgshAudited = unwrap(
                purchaseReceiptController.auditReceipt(new PurchaseReceiptController.AuditRequest(cgshId, null)),
                "审核采购收货单");
        String apNo = str(cgshAudited.get("apNo"));

        // ============ 5. 生成销售订单 (sales_order) ============
        String soId = "SO" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
        String soNo = billNoGen.nextNo(BillNoGenerator.BillType.SALES_ORDER, "sales_order", "order_no");

        jdbcTemplate.update("""
                INSERT INTO sales_order (order_id, order_no, customer, customer_code, salesman, salesman_code, warehouse,
                    bill_date, amount, paid_amount, unpaid_amount, outbound_status, status, cost_amount,
                    creator_name, audit_info, remark, biz_type)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, '待出库', 'APPROVED', ?, ?, '飞单审核自动生成', ?, 'FLY_DIRECT')
                """,
                soId, soNo, customerName, customerCode, salesman, salesmanCode, warehouseName, effectiveDate,
                salesTotal, salesTotal, purchaseTotal,
                "系统管理员", "飞单 " + str(pickCS(fly, "fly_no")) + " 自动生成");

        for (Map<String, Object> d : details) {
            String detailId = "SOD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO sales_order_detail (detail_id, order_id, goods_code, goods_name, unit_name,
                        unit_level, convert_qty, qty, base_qty, price, amount, tax_rate, line_type,
                        sales_attribute, remark, cost_price, cost_amount)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '正常', '正常', ?, ?, ?)
                    """,
                    detailId, soId,
                    str(pickCS(d, "goods_code")), str(pickCS(d, "goods_name")), str(pickCS(d, "unit_name")),
                    toInt(pickCS(d, "unit_level"), 1), toBd(pickCS(d, "convert_qty")),
                    toBd(pickCS(d, "qty")), toBd(pickCS(d, "qty")).multiply(toBd(pickCS(d, "convert_qty"))),
                    toBd(pickCS(d, "sales_price")), toBd(pickCS(d, "sales_amount")),
                    str(pickCS(d, "tax_rate")), "飞单生成",
                    toBd(pickCS(d, "purchase_price")), toBd(pickCS(d, "purchase_amount")));
        }

        // ============ 6. 销售订单 → 销售出库单 ============
        List<Map<String, Object>> outboundDetails = new ArrayList<>();
        for (Map<String, Object> d : details) {
            Map<String, Object> line = new HashMap<>();
            line.put("goodsCode", str(pickCS(d, "goods_code")));
            line.put("goodsName", str(pickCS(d, "goods_name")));
            line.put("unitName", str(pickCS(d, "unit_name")));
            line.put("qty", toBd(pickCS(d, "qty")));
            line.put("price", toBd(pickCS(d, "sales_price")));
            line.put("batchNo", todayBatch);
            line.put("productionDate", effectiveDate.toString());
            outboundDetails.add(line);
        }
        Map<String, Object> outboundReq = new HashMap<>();
        outboundReq.put("sourceOrder", soNo);
        outboundReq.put("customer", customerName);
        outboundReq.put("warehouse", warehouseName);
        outboundReq.put("salesman", salesman);
        outboundReq.put("billDate", effectiveDate.toString());
        outboundReq.put("details", outboundDetails);
        Map<String, Object> outboundCreated = unwrap(
                salesOutboundController.create(outboundReq), "生成销售出库单");
        String outboundId = str(outboundCreated.get("outboundId"));
        String outboundNo = str(outboundCreated.get("outboundNo"));
        jdbcTemplate.update("UPDATE sales_outbound SET biz_type = 'FLY_DIRECT' WHERE outbound_id = ?", outboundId);

        // ============ 7. 审核销售出库单（扣虚拟仓库存，自动生成销售发货单） ============
        Map<String, Object> outboundAudited = unwrap(
                salesOutboundController.audit(new SalesOutboundController.AuditRequest(outboundId, null, null, null)),
                "审核销售出库单");
        String xsfhNo = str(outboundAudited.get("receiptNo"));
        if (xsfhNo.isBlank()) throw new IllegalArgumentException("销售出库单审核未返回发货单号：" + outboundNo);
        List<Map<String, Object>> xsfhHeads = jdbcTemplate.queryForList(
                "SELECT receipt_id FROM sales_receipt WHERE receipt_no = ?", xsfhNo);
        if (xsfhHeads.isEmpty()) throw new IllegalArgumentException("销售发货单不存在：" + xsfhNo);
        String xsfhId = str(pickCS(xsfhHeads.get(0), "receipt_id"));
        jdbcTemplate.update("UPDATE sales_receipt SET biz_type = 'FLY_DIRECT' WHERE receipt_id = ?", xsfhId);

        // ============ 8. 销售发货单全部签收（自动审核生成应收 fin_ar） ============
        Map<String, Object> signed = unwrap(
                salesReceiptController.sign(Map.of("receiptId", xsfhId)), "销售发货单签收");
        String arNo = str(signed.get("arNo"));
        if (arNo.isBlank()) throw new IllegalArgumentException("发货单签收未生成应收单号：" + xsfhNo);

        // ============ 9. 更新飞单状态与全链路单据引用 ============
        // 业务日结【回填】：头表业务日期回填为审核生效日（当天）
        jdbcTemplate.update("""
                UPDATE fly_order SET status = 'APPROVED', bill_date = CURRENT_DATE,
                    purchase_order_id = ?, purchase_order_no = ?,
                    inbound_id = ?, inbound_no = ?, receipt_id = ?, receipt_no = ?,
                    sales_order_id = ?, sales_order_no = ?,
                    outbound_id = ?, outbound_no = ?, delivery_id = ?, delivery_no = ?,
                    audit_user = ?, audit_time = CURRENT_TIMESTAMP, audit_info = ?
                WHERE fly_id = ?
                """,
                poId, poNo, inboundId, inboundNo, cgshId, cgshNo,
                soId, soNo, outboundId, outboundNo, xsfhId, xsfhNo,
                "系统管理员",
                "审核通过：采购订单 " + poNo + " + 采购入库单 " + inboundNo + " + 采购收货单 " + cgshNo
                        + " + 应付 " + apNo + "；销售订单 " + soNo + " + 销售出库单 " + outboundNo
                        + " + 销售发货单 " + xsfhNo + " + 应收 " + arNo,
                realFlyId);

        // ============ 10. 刷新维度与当日采销 DWS，报表立即可见 ============
        dimGoodsService.refreshAll();
        purchaseDwsService.refreshRange(effectiveDate, effectiveDate);
        salesDwsService.refreshRange(effectiveDate, effectiveDate);

        Map<String, Object> out = new HashMap<>();
        out.put("flyId", realFlyId);
        out.put("status", "APPROVED");
        out.put("purchaseOrderNo", poNo);
        out.put("inboundNo", inboundNo);
        out.put("cgshNo", cgshNo);
        out.put("salesOrderNo", soNo);
        out.put("outboundNo", outboundNo);
        out.put("xsfhNo", xsfhNo);
        out.put("apNo", apNo);
        out.put("arNo", arNo);
        out.put("success", true);
        out.put("effect", "已生成采购订单(" + poNo + ")→采购入库单(" + inboundNo + ")→采购收货单(" + cgshNo
                + ")→应付(" + apNo + ")；销售订单(" + soNo + ")→销售出库单(" + outboundNo
                + ")→销售发货单(" + xsfhNo + ")→应收(" + arNo + ")");
        flyLog(com.erp.system.OperationAction.AUDIT,
                String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))),
                "审核快速开单 " + String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))));
        return ApiResponse.ok(out);
    }

    // ====================== 反审核 ======================

    @RequirePerm(value = "sales.flying.unaudit", name = "反审核")
    @PostMapping("/sales/fly-order/unaudit")
    @Transactional
    public ApiResponse<Map<String, Object>> unaudit(@RequestBody Map<String, Object> req) {
        String flyId = str(req.get("flyId"));
        if (flyId.isBlank()) flyId = str(req.get("flyNo"));
        if (flyId.isBlank()) return ApiResponse.fail("400", "缺少 flyId");

        List<Map<String, Object>> flyRows = jdbcTemplate.queryForList(
                "SELECT * FROM fly_order WHERE fly_id = ? OR fly_no = ?", flyId, flyId);
        if (flyRows.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        Map<String, Object> fly = flyRows.get(0);
        String realFlyId = str(pickCS(fly, "fly_id"));
        String status = str(pickCS(fly, "status"));
        if (!"APPROVED".equals(status)) return ApiResponse.fail("400", "只有已审核飞单可反审核");

        // 业务日结（PRD-33 §5.3）【守卫】：反审核会删除已生效采销单与应收应付，
        // 先按飞单存储的业务日期判封单（日期为审核时回填的生效日）
        dayCloseGuard.assertBillWritable("fly_order", "bill_date", "fly_id", realFlyId, "快速开单");

        String poNo = str(pickCS(fly, "purchase_order_no"));
        String inboundNo = str(pickCS(fly, "inbound_no"));
        String cgshNo = str(pickCS(fly, "receipt_no"));
        String soNo = str(pickCS(fly, "sales_order_no"));
        String outboundNo = str(pickCS(fly, "outbound_no"));
        String xsfhNo = str(pickCS(fly, "delivery_no"));
        String warehouseName = str(pickCS(fly, "warehouse_name"));

        // 付款守卫：应付来源采购收货单、应收来源销售发货单（新链路 AP/AR 的 source_bill 不再是订单号）
        if (!cgshNo.isBlank()) {
            List<Map<String, Object>> apRows = jdbcTemplate.queryForList(
                    "SELECT paid_amount FROM fin_ap WHERE source_bill = ?", cgshNo);
            for (Map<String, Object> ap : apRows) {
                if (toBd(pickCS(ap, "paid_amount")).signum() > 0) {
                    return ApiResponse.fail("400", "采购收货单 " + cgshNo + " 已有付款记录，无法反审核");
                }
            }
        }
        if (!xsfhNo.isBlank()) {
            List<Map<String, Object>> arRows = jdbcTemplate.queryForList(
                    "SELECT received_amount FROM fin_ar WHERE source_bill = ?", xsfhNo);
            for (Map<String, Object> ar : arRows) {
                if (toBd(pickCS(ar, "received_amount")).signum() > 0) {
                    return ApiResponse.fail("400", "销售发货单 " + xsfhNo + " 已有收款记录，无法反审核");
                }
            }
        }

        // 退货守卫：已对该出库单发起销售退货申请（含草稿）时拦截，避免删单后退货链路悬空
        if (!outboundNo.isBlank()) {
            Integer returnApplies = jdbcTemplate.queryForObject(
                    "SELECT COUNT(*) FROM sales_return_apply WHERE source_outbound_no = ?",
                    Integer.class, outboundNo);
            if (returnApplies != null && returnApplies > 0) {
                return ApiResponse.fail("400", "销售出库单 " + outboundNo + " 已存在销售退货申请，无法反审核");
            }
        }

        // 批次安全守卫：收集本单入库批次，批次结存必须为 0 且除本单入库/出库外无其他流水
        // （采购退货、调拨、其他飞单共用批次等都会以"其他来源流水"被识别）
        List<Map<String, Object>> batchRows = jdbcTemplate.queryForList("""
                SELECT DISTINCT batch_no AS bn FROM pur_inbound_detail
                WHERE inbound_id = (SELECT inbound_id FROM pur_inbound WHERE inbound_no = ?)
                """, inboundNo);
        List<String> goodsCodes = new ArrayList<>();
        for (Map<String, Object> br : batchRows) {
            String batchNo = str(pickCS(br, "bn"));
            List<Map<String, Object>> batchStocks = jdbcTemplate.queryForList("""
                    SELECT goods_code AS gc, COALESCE(qty,0) AS q, COALESCE(locked_qty,0) AS lq
                    FROM inv_batch_stock WHERE warehouse = ? AND batch_no = ?
                    """, warehouseName, batchNo);
            for (Map<String, Object> bs : batchStocks) {
                goodsCodes.add(str(pickCS(bs, "gc")));
                if (toBd(pickCS(bs, "q")).signum() != 0 || toBd(pickCS(bs, "lq")).signum() != 0) {
                    throw new IllegalArgumentException("批次 " + batchNo + " 结存不为 0，无法反审核");
                }
            }
            Integer otherLedgers = jdbcTemplate.queryForObject("""
                    SELECT COUNT(*) FROM inv_stock_ledger
                    WHERE warehouse = ? AND batch_no = ?
                      AND COALESCE(source_bill, '') NOT IN (?, ?)
                    """, Integer.class, warehouseName, batchNo, inboundNo, outboundNo);
            if (otherLedgers != null && otherLedgers > 0) {
                return ApiResponse.fail("400", "批次 " + batchNo + " 已被其他单据引用，无法反审核");
            }
        }

        // 1. 删应收形成流水 + 应收 + 销售发货单（飞单全签收本就不生成 JSRK）
        List<String> arNos = jdbcTemplate.queryForList(
                "SELECT ar_no FROM fin_ar WHERE source_bill = ?", String.class, xsfhNo);
        for (String arNo : arNos) {
            customerAccountService.deleteArForming(arNo);
        }
        jdbcTemplate.update("DELETE FROM fin_ar WHERE source_bill = ?", xsfhNo);
        jdbcTemplate.update(
                "DELETE FROM sales_receipt_detail WHERE receipt_id IN "
                        + "(SELECT receipt_id FROM sales_receipt WHERE receipt_no = ?)", xsfhNo);
        jdbcTemplate.update("DELETE FROM sales_receipt WHERE receipt_no = ?", xsfhNo);

        // 2. 删本单库存流水 + 批次库存 + 商品余额（结存已校验为 0）
        jdbcTemplate.update("""
                DELETE FROM inv_stock_ledger
                WHERE warehouse = ? AND source_bill IN (?, ?)
                """, warehouseName, inboundNo, outboundNo);
        for (Map<String, Object> br : batchRows) {
            jdbcTemplate.update("DELETE FROM inv_batch_stock WHERE warehouse = ? AND batch_no = ?",
                    warehouseName, str(pickCS(br, "bn")));
        }
        for (String goodsCode : new LinkedHashSet<>(goodsCodes)) {
            jdbcTemplate.update("""
                    DELETE FROM inv_stock_balance
                    WHERE warehouse = ? AND goods_code = ?
                      AND COALESCE(physical_qty,0) = 0 AND COALESCE(locked_qty,0) = 0
                    """, warehouseName, goodsCode);
        }

        // 3. 删销售出库单
        jdbcTemplate.update(
                "DELETE FROM sales_outbound_detail WHERE outbound_id IN "
                        + "(SELECT outbound_id FROM sales_outbound WHERE outbound_no = ?)", outboundNo);
        jdbcTemplate.update("DELETE FROM sales_outbound WHERE outbound_no = ?", outboundNo);

        // 4. 删应付 + 采购收货单
        jdbcTemplate.update("DELETE FROM fin_ap WHERE source_bill = ?", cgshNo);
        jdbcTemplate.update(
                "DELETE FROM pur_receipt_detail WHERE receipt_id IN "
                        + "(SELECT receipt_id FROM pur_receipt WHERE receipt_no = ?)", cgshNo);
        jdbcTemplate.update("DELETE FROM pur_receipt WHERE receipt_no = ?", cgshNo);

        // 5. 删采购入库单
        jdbcTemplate.update(
                "DELETE FROM pur_inbound_detail WHERE inbound_id IN "
                        + "(SELECT inbound_id FROM pur_inbound WHERE inbound_no = ?)", inboundNo);
        jdbcTemplate.update("DELETE FROM pur_inbound WHERE inbound_no = ?", inboundNo);

        // 6. 删 legacy pur_order + purchase_order
        jdbcTemplate.update("DELETE FROM pur_order_detail WHERE order_id IN (SELECT order_id FROM pur_order WHERE order_no = ?)", poNo);
        jdbcTemplate.update("DELETE FROM pur_order WHERE order_no = ?", poNo);
        jdbcTemplate.update("DELETE FROM purchase_order_detail WHERE order_id IN (SELECT order_id FROM purchase_order WHERE order_no = ?)", poNo);
        jdbcTemplate.update("DELETE FROM purchase_order WHERE order_no = ?", poNo);

        // 7. 删销售订单
        jdbcTemplate.update("DELETE FROM sales_order_detail WHERE order_id IN (SELECT order_id FROM sales_order WHERE order_no = ?)", soNo);
        jdbcTemplate.update("DELETE FROM sales_order WHERE order_no = ?", soNo);

        // 飞单回退到草稿，清空全链路引用
        jdbcTemplate.update("""
                UPDATE fly_order SET status = 'DRAFT', purchase_order_id = NULL, purchase_order_no = NULL,
                    inbound_id = NULL, inbound_no = NULL, receipt_id = NULL, receipt_no = NULL,
                    sales_order_id = NULL, sales_order_no = NULL,
                    outbound_id = NULL, outbound_no = NULL, delivery_id = NULL, delivery_no = NULL,
                    audit_user = NULL, audit_time = NULL, audit_info = NULL
                WHERE fly_id = ?
                """, realFlyId);

        // 刷新当日采销 DWS，反审核后报表不再含本单
        LocalDate billDate = parseDate(pickCS(fly, "bill_date"));
        purchaseDwsService.refreshRange(billDate, billDate);
        salesDwsService.refreshRange(billDate, billDate);

        flyLog(com.erp.system.OperationAction.UN_AUDIT,
                String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))),
                "反审核快速开单 " + String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))));
        return ApiResponse.ok(Map.of("flyId", realFlyId, "status", "DRAFT", "success", true,
                "effect", "已删除全链路采销单据（采购订单/入库单/收货单/应付、销售订单/出库单/发货单/应收）及对应库存流水"));
    }

    // ====================== 作废 ======================

    @RequirePerm(value = "sales.flying.close", name = "作废")
    @PostMapping("/sales/fly-order/cancel")
    @Transactional
    public ApiResponse<Map<String, Object>> cancel(@RequestBody Map<String, Object> req) {
        String flyId = str(req.get("flyId"));
        if (flyId.isBlank()) flyId = str(req.get("flyNo"));
        if (flyId.isBlank()) return ApiResponse.fail("400", "缺少 flyId");

        List<Map<String, Object>> flyRows = jdbcTemplate.queryForList(
                "SELECT fly_id, status FROM fly_order WHERE fly_id = ? OR fly_no = ?", flyId, flyId);
        if (flyRows.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        String status = str(pickCS(flyRows.get(0), "status"));
        if ("CANCELLED".equals(status)) return ApiResponse.fail("400", "飞单已作废");
        String realFlyId = str(pickCS(flyRows.get(0), "fly_id"));

        // 业务日结（PRD-33 §5.3）【守卫】：仅作废已生效（已审核）飞单时按单据业务日期判封单；
        // 草稿作废不拦截（草稿删除/修改本就不受日结约束）
        if ("APPROVED".equals(status)) {
            dayCloseGuard.assertBillWritable("fly_order", "bill_date", "fly_id", realFlyId, "快速开单");
        }

        jdbcTemplate.update("UPDATE fly_order SET status = 'CANCELLED' WHERE fly_id = ?", realFlyId);
        flyLog(com.erp.system.OperationAction.CANCEL,
                String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))),
                "作废快速开单 " + String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))));
        return ApiResponse.ok(Map.of("flyId", realFlyId, "status", "CANCELLED", "success", true));
    }

    // ====================== 删除（仅草稿） ======================

    @RequirePerm(value = "sales.flying.delete", name = "删除")
    @PostMapping("/sales/fly-order/delete")
    @Transactional
    public ApiResponse<Map<String, Object>> delete(@RequestBody Map<String, Object> req) {
        String flyId = str(req.get("flyId"));
        if (flyId.isBlank()) flyId = str(req.get("flyNo"));
        if (flyId.isBlank()) return ApiResponse.fail("400", "缺少 flyId");

        List<Map<String, Object>> flyRows = jdbcTemplate.queryForList(
                "SELECT fly_id, status FROM fly_order WHERE fly_id = ? OR fly_no = ?", flyId, flyId);
        if (flyRows.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        String status = str(pickCS(flyRows.get(0), "status"));
        if (!"DRAFT".equals(status)) return ApiResponse.fail("400", "只有待审核飞单可删除");
        String realFlyId = str(pickCS(flyRows.get(0), "fly_id"));

        jdbcTemplate.update("DELETE FROM fly_order_detail WHERE fly_id = ?", realFlyId);
        jdbcTemplate.update("DELETE FROM fly_order WHERE fly_id = ?", realFlyId);
        flyLog(com.erp.system.OperationAction.DELETE,
                String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))),
                "删除快速开单 " + String.valueOf(req.getOrDefault("flyNo", req.getOrDefault("flyId", ""))));
        return ApiResponse.ok(Map.of("flyId", realFlyId, "success", true));
    }

    // ====================== 批量审核 ======================

    @RequirePerm(value = "sales.flying.audit", name = "审核")
    @PostMapping("/sales/fly-order/batch-audit")
    @Transactional
    public ApiResponse<Map<String, Object>> batchAudit(@RequestBody Map<String, Object> req) {
        @SuppressWarnings("unchecked")
        List<String> ids = req.get("ids") instanceof List<?> l ? (List<String>) l : Collections.emptyList();
        if (ids.isEmpty()) return ApiResponse.fail("400", "请选择要审核的飞单");
        // 业务日结（PRD-33 §5.3）【回填】：批量审核生效日恒为当天，入口先统一拦一次；
        // 逐张的日期回填与守卫在 audit() 内完成
        dayCloseGuard.assertWritable(LocalDate.now(), "快速开单(批量)", null);
        int ok = 0, fail = 0;
        for (String id : ids) {
            try {
                Map<String, Object> r = audit(Map.of("flyId", id)).data();
                if (r != null && Boolean.TRUE.equals(r.get("success"))) ok++; else fail++;
            } catch (Exception e) { fail++; }
        }
        flyLog(com.erp.system.OperationAction.AUDIT, "", "批量审核快速开单 " + ids.size() + " 张");
        return ApiResponse.ok(Map.of("success", true, "ok", ok, "fail", fail, "message", "成功审核 " + ok + " 张" + (fail > 0 ? "，失败 " + fail + " 张" : "")));
    }

    // ====================== 批量取消审核 ======================

    @RequirePerm(value = "sales.flying.unaudit", name = "反审核")
    @PostMapping("/sales/fly-order/batch-unaudit")
    @Transactional
    public ApiResponse<Map<String, Object>> batchUnaudit(@RequestBody Map<String, Object> req) {
        @SuppressWarnings("unchecked")
        List<String> ids = req.get("ids") instanceof List<?> l ? (List<String>) l : Collections.emptyList();
        if (ids.isEmpty()) return ApiResponse.fail("400", "请选择要取消审核的飞单");
        int ok = 0, fail = 0;
        for (String id : ids) {
            try {
                // 业务日结（PRD-33 §5.3）【守卫】：逐张按单据存储的业务日期判封单
                //（不能按批量入口当天判，各单生效日可能不同）；unaudit() 内对已解析主键再守一道
                dayCloseGuard.assertBillWritable("fly_order", "bill_date", "fly_id", id, "快速开单(批量)");
                Map<String, Object> r = unaudit(Map.of("flyId", id)).data();
                if (r != null && Boolean.TRUE.equals(r.get("success"))) ok++; else fail++;
            } catch (Exception e) { fail++; }
        }
        flyLog(com.erp.system.OperationAction.UN_AUDIT, "", "批量反审核快速开单 " + ids.size() + " 张");
        return ApiResponse.ok(Map.of("success", true, "ok", ok, "fail", fail, "message", "成功取消审核 " + ok + " 张" + (fail > 0 ? "，失败 " + fail + " 张" : "")));
    }

    // ====================== 批量删除 ======================

    @RequirePerm(value = "sales.flying.delete", name = "删除")
    @PostMapping("/sales/fly-order/batch-delete")
    @Transactional
    public ApiResponse<Map<String, Object>> batchDelete(@RequestBody Map<String, Object> req) {
        @SuppressWarnings("unchecked")
        List<String> ids = req.get("ids") instanceof List<?> l ? (List<String>) l : Collections.emptyList();
        if (ids.isEmpty()) return ApiResponse.fail("400", "请选择要删除的飞单");
        int ok = 0, fail = 0;
        for (String id : ids) {
            try {
                Map<String, Object> r = delete(Map.of("flyId", id)).data();
                if (r != null && Boolean.TRUE.equals(r.get("success"))) ok++; else fail++;
            } catch (Exception e) { fail++; }
        }
        flyLog(com.erp.system.OperationAction.DELETE, "", "批量删除快速开单 " + ids.size() + " 张");
        return ApiResponse.ok(Map.of("success", true, "ok", ok, "fail", fail, "message", "成功删除 " + ok + " 张" + (fail > 0 ? "，失败 " + fail + " 张" : "")));
    }

    // ====================== 导出 ======================

    @RequirePerm(value = "sales.flying.export", name = "导出")
    @PostMapping("/sales/fly-order/export")
    public ApiResponse<List<Map<String, Object>>> exportAll(@RequestBody Map<String, Object> req) {
        // 导出与列表同一数据范围口径，防止绕过列表限制拉全部（PRD-28 §5.3）
        var scope = flyScopeTarget().build();
        StringBuilder sql = new StringBuilder("""
                SELECT fly_no AS 飞单号, warehouse_name AS 仓库, supplier_name AS 供应商, customer_name AS 客户,
                       salesman AS 业务员,
                       bill_date AS 单据日期, purchase_amount AS 采购金额, sales_amount AS 销售金额,
                       profit_amount AS 毛利, status AS 状态,
                       purchase_order_no AS 关联采购单, sales_order_no AS 关联销售单,
                       remark AS 备注, creator_name AS 制单人, create_time AS 制单时间,
                       audit_user AS 审核人, audit_time AS 审核时间
                FROM fly_order f WHERE 1=1
                """);
        List<Object> args = new ArrayList<>();
        scope.appendTo(sql, args);
        sql.append(" ORDER BY f.create_time DESC");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(sql.toString(), args.toArray());
        // 给状态加中文显示
        for (Map<String, Object> r : rows) {
            String st = String.valueOf(r.getOrDefault("STATUS", ""));
            r.put("状态", switch (st) {
                case "DRAFT" -> "待审核"; case "APPROVED" -> "已审核"; case "CANCELLED" -> "已作废"; default -> st;
            });
        }
        // GLOBAL-002：导出链路成本/毛利另需 global.data_export_sensitive（maskExport）
        fieldMasker.maskExport(rows, FLY_EXPORT_FIELDS);
        flyLog(com.erp.system.OperationAction.EXPORT, "", "导出快速开单");
        return ApiResponse.ok(rows);
    }

    @RequirePerm(value = "sales.flying.export", name = "导出")
    @GetMapping("/sales/fly-order/export-detail")
    public ApiResponse<List<Map<String, Object>>> exportDetail(@RequestParam String flyId) {
        List<Map<String, Object>> heads = jdbcTemplate.queryForList(
                "SELECT fly_id, fly_no FROM fly_order WHERE fly_id = ? OR fly_no = ?", flyId, flyId);
        if (heads.isEmpty()) return ApiResponse.fail("404", "飞单不存在");
        String realFlyId = String.valueOf(heads.get(0).get("fly_id"));
        String flyNo = String.valueOf(heads.get(0).get("fly_no"));
        // 行级数据范围校验，防止越权导出他人飞单
        var scope = flyScopeTarget().build();
        StringBuilder cntSql = new StringBuilder("SELECT COUNT(*) FROM fly_order f WHERE f.fly_id = ?");
        List<Object> cntArgs = new ArrayList<>();
        cntArgs.add(realFlyId);
        scope.appendTo(cntSql, cntArgs);
        Integer inScope = jdbcTemplate.queryForObject(cntSql.toString(), Integer.class, cntArgs.toArray());
        if (inScope == null || inScope == 0) return ApiResponse.fail("404", "飞单不存在或无权导出");
        // 商品分类/品牌受限只导出可见商品行
        StringBuilder dSql = new StringBuilder("""
                SELECT d.goods_code AS 商品编码, d.goods_name AS 商品名称, d.spec AS 规格,
                       d.unit_name AS 单位, d.qty AS 数量, d.purchase_price AS 采购价,
                       d.sales_price AS 销售价, d.purchase_amount AS 采购金额,
                       d.sales_amount AS 销售金额, d.tax_rate AS 税率, d.remark AS 备注
                FROM fly_order_detail d WHERE d.fly_id = ?
                """);
        List<Object> dArgs = new ArrayList<>();
        dArgs.add(realFlyId);
        if (scope.isGoodsRestricted()) {
            dSql.append(" AND ");
            scope.appendGoodsCodeCondition("d.goods_code", dSql, dArgs);
        }
        dSql.append(" ORDER BY d.detail_id");
        List<Map<String, Object>> details = jdbcTemplate.queryForList(dSql.toString(), dArgs.toArray());
        // 在前面插入飞单号标识行
        Map<String, Object> headerRow = new LinkedHashMap<>();
        headerRow.put("商品编码", "飞单号: " + flyNo);
        List<Map<String, Object>> result = new ArrayList<>();
        result.add(headerRow);
        result.addAll(details);
        // GLOBAL-002：导出明细的采购价/毛利同样受 global.data_export_sensitive 控制
        fieldMasker.maskExport(result, FLY_EXPORT_FIELDS);
        return ApiResponse.ok(result);
    }

    // ====================== 工具方法 ======================

    /** PRD-31 快速开单操作日志：统一走 OperationLogService。注意：日志文案不得包含采购价/利润等敏感数值。 */
    private void flyLog(String action, String flyNo, String detail) {
        opLog.log("sales.flyOrder", action, "fly_order", null, flyNo, detail);
    }

    /** 内部链路调用结果解包：非成功（或无数据）抛中文异常，由调用方事务统一回滚。 */
    private static Map<String, Object> unwrap(ApiResponse<Map<String, Object>> resp, String step) {
        if (resp == null || !"0".equals(resp.code()) || resp.data() == null) {
            throw new IllegalArgumentException(step + "失败：" + (resp == null ? "无响应" : resp.message()));
        }
        return resp.data();
    }

    private String resolveSalesmanCode(String salesman) {
        if (salesman == null || salesman.isBlank()) return null;
        List<String> codes = jdbcTemplate.queryForList(
                "SELECT employee_code FROM base_employee WHERE employee_name = ?", String.class, salesman);
        if (codes.size() != 1) {
            throw new IllegalArgumentException(codes.isEmpty()
                    ? "飞单业务员未匹配人员档案，请先核对人员档案"
                    : "飞单业务员姓名在人员档案中不唯一，请先按工号核对人员档案");
        }
        return codes.get(0);
    }

    private static String str(Object o) { return o == null ? "" : String.valueOf(o); }

    private static Object pickCS(Map<String, Object> row, String key) {
        Object v = row.get(key);
        if (v != null) return v;
        return row.get(key.toUpperCase(Locale.ROOT));
    }

    private static BigDecimal toBd(Object o) {
        if (o == null) return BigDecimal.ZERO;
        if (o instanceof Number n) return new BigDecimal(n.toString());
        try { return new BigDecimal(String.valueOf(o)); } catch (Exception e) { return BigDecimal.ZERO; }
    }

    private static int toInt(Object o, int dft) {
        if (o == null) return dft;
        if (o instanceof Number n) return n.intValue();
        try { return Integer.parseInt(String.valueOf(o).trim()); } catch (Exception e) { return dft; }
    }

    private static LocalDate parseDate(Object o) {
        if (o == null) return LocalDate.now();
        String s = String.valueOf(o).trim();
        if (s.isEmpty()) return null;
        try { return LocalDate.parse(s.length() >= 10 ? s.substring(0, 10) : s); }
        catch (Exception e) { return LocalDate.now(); }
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

    /** 解析 unit_config JSON，返回单位列表。 */
    @SuppressWarnings("unchecked")
    private List<Map<String, Object>> parseUnitConfig(String json) {
        if (json == null || json.isBlank() || !json.trim().startsWith("[")) return Collections.emptyList();
        try {
            return new com.fasterxml.jackson.databind.ObjectMapper().readValue(json, List.class);
        } catch (Exception e) {
            return Collections.emptyList();
        }
    }
}
