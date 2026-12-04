package com.erp.sales;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.GenericResult;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.RequirePerm;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.inventory.service.InventoryCostService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;

/**
 * 销售出库单 REST 端点（与采购入库对称）。
 *
 * <p>生命周期：
 * <ol>
 *   <li>{@code POST /sales/outbound/create} —— 从已审核销售订单生成 PENDING 出库单，接受拆行 payload。
 *       前端可指定 {@code batchNo} 从具体批次扣，也可省略走 FIFO（当前实现依赖 InventoryCostService 从
 *       {@code inv_batch_stock} 找指定批次；如需 FIFO 请把 batchNo 留空）。</li>
 *   <li>{@code POST /sales/outbound/audit} —— 扣减 {@code inv_batch_stock} + 更新 {@code inv_stock_balance}
 *       + 回写销售订单 {@code outbound_status}（未/部分/已出库）+ 自动生成
 *       {@code sales_receipt}（PENDING）。审核后不再直接生成 fin_ar（决策：改由收货单审核触发）。</li>
 * </ol>
 */
@RestController
@RequestMapping("/sales")
public class SalesOutboundController {

    private static final DateTimeFormatter YYYYMMDD = DateTimeFormatter.ofPattern("yyyyMMdd");

    private final JdbcTemplate jdbcTemplate;
    private final InventoryCostService inventoryCostService;
    private final SalesReceiptController receiptController;
    private final com.erp.common.util.BillNoGenerator billNoGen;
    private final com.erp.system.OperationLogService opLog;

    private final com.erp.finance.gl.GlHookService glHooks;
    private final com.erp.common.security.approval.ApprovalService approvalService;
    private final com.erp.common.security.datascope.DataScopeService dataScope;
    private final com.erp.common.security.FieldMasker fieldMasker;
    private final BizDayCloseGuard dayCloseGuard;

    public SalesOutboundController(JdbcTemplate jdbcTemplate,
                                    InventoryCostService inventoryCostService,
                                    SalesReceiptController receiptController,
                                    com.erp.common.util.BillNoGenerator billNoGen,
                                    com.erp.system.OperationLogService opLog,
                                    com.erp.finance.gl.GlHookService glHooks,
                                    com.erp.common.security.approval.ApprovalService approvalService,
                                    com.erp.common.security.datascope.DataScopeService dataScope,
                                    com.erp.common.security.FieldMasker fieldMasker,
                                    BizDayCloseGuard dayCloseGuard) {
        this.jdbcTemplate = jdbcTemplate;
        this.inventoryCostService = inventoryCostService;
        this.receiptController = receiptController;
        this.billNoGen = billNoGen;
        this.opLog = opLog;
        this.glHooks = glHooks;
        this.approvalService = approvalService;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
        this.dayCloseGuard = dayCloseGuard;
    }

    /** 销售出库单列表/详情共用数据范围目标：仓库/客户/业务员 + 商品分类/品牌按明细行（本表无建档人字段，不做 CREATOR 维度）。 */
    private com.erp.common.security.datascope.DataScopeService.ScopeTarget outboundScopeTarget() {
        return dataScope.target()
                .warehouse("h.warehouse").customer("h.customer").salesman("h.salesman", "h.salesman_code")
                .goodsLines("h.outbound_id", "sales_outbound_detail", "outbound_id");
    }

    // ============ 列表 & 详情 ============

    @RequirePerm(value = "sales.outbound.view", name = "查看")
    @PostMapping("/outbound/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        // 列表返回全部字段，前端根据 module-config 展示需要的列
        // 数据范围（PRD-28 §5.3）：仓库/客户/业务员 + 商品分类/品牌按明细行过滤
        var scope = outboundScopeTarget().build();
        StringBuilder sql = new StringBuilder("""
                SELECT h.outbound_id, h.outbound_no, h.source_order, h.customer, h.warehouse, h.bill_date,
                       h.qty, h.amount, h.cost_amount, h.status, h.stock_updated, h.receipt_generated, h.created_at,
                       h.salesman, h.salesman_code, h.delivery_type, h.territory, h.route_line, h.driver, h.remark,
                       -- 派生：出库商品数（SKU 种类）= COUNT(DISTINCT goods_code)；件数 = SUM(qty)
                       (SELECT COUNT(DISTINCT goods_code) FROM sales_outbound_detail d WHERE d.outbound_id = h.outbound_id) AS sku_count,
                       (SELECT COALESCE(SUM(qty), 0) FROM sales_outbound_detail d WHERE d.outbound_id = h.outbound_id) AS piece_count
                FROM sales_outbound h WHERE 1=1
                """);
        List<Object> params = new ArrayList<>();
        scope.appendTo(sql, params);
        sql.append(" ORDER BY h.created_at DESC, h.outbound_no DESC");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(sql.toString(), params.toArray());
        List<Map<String, Object>> mapped = new ArrayList<>();
        for (Map<String, Object> r : rows) {
            Map<String, Object> row = camelize(r);
            row.put("statusText", switch (str(row.get("status"))) {
                case "PENDING" -> "待审核";
                case "APPROVED" -> "已审核";
                case "CANCELLED" -> "已作废";
                default -> str(row.get("status"));
            });
            mapped.add(row);
        }
        fieldMasker.mask(mapped, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(PageResult.of(mapped, request));
    }

    @RequirePerm(value = "sales.outbound.view", name = "查看")
    @GetMapping("/outbound/detail")
    public ApiResponse<Map<String, Object>> detail(
            @RequestParam(required = false) String outboundId,
            @RequestParam(required = false) String id) {
        String key = outboundId != null && !outboundId.isBlank() ? outboundId : id;
        if (key == null || key.isBlank()) return ApiResponse.fail("400", "缺少 outboundId / id");
        List<Map<String, Object>> heads = jdbcTemplate.queryForList(
                "SELECT * FROM sales_outbound WHERE outbound_id = ? OR outbound_no = ?", key, key);
        if (heads.isEmpty()) return ApiResponse.fail("404", "出库单不存在");
        Map<String, Object> head = camelize(heads.get(0));
        String realOutboundId = String.valueOf(head.get("outboundId"));
        // 数据范围行级校验：无权查看时与「不存在」同样回 404，不泄露单据存在性（PRD-28 §5.3）
        var scope = outboundScopeTarget().build();
        StringBuilder cntSql = new StringBuilder("SELECT COUNT(*) FROM sales_outbound h WHERE h.outbound_id = ?");
        List<Object> cntArgs = new ArrayList<>();
        cntArgs.add(realOutboundId);
        scope.appendTo(cntSql, cntArgs);
        Integer inScope = jdbcTemplate.queryForObject(cntSql.toString(), Integer.class, cntArgs.toArray());
        if (inScope == null || inScope == 0) return ApiResponse.fail("404", "出库单不存在或无权查看");
        // 商品分类/品牌受限时，明细行只回可见商品（单据头金额另由字段权限脱敏）
        StringBuilder dSql = new StringBuilder("SELECT * FROM sales_outbound_detail WHERE outbound_id = ?");
        List<Object> dArgs = new ArrayList<>();
        dArgs.add(realOutboundId);
        if (scope.isGoodsRestricted()) {
            dSql.append(" AND ");
            scope.appendGoodsCodeCondition("goods_code", dSql, dArgs);
        }
        dSql.append(" ORDER BY detail_id");
        List<Map<String, Object>> details = jdbcTemplate.queryForList(dSql.toString(), dArgs.toArray());
        head.put("details", details.stream().map(SalesOutboundController::camelize).toList());
        fieldMasker.mask(head, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(head);
    }

    /**
     * 按订单预填出库明细（供前端「引入销售订单」使用）。
     * <p>返回：{@code customer / warehouse / details}，每条明细带 orderQty / outboundedQty / remainQty；
     * 前端可按需拆行、指定批次扣减。
     */
    @RequirePerm(value = "sales.outbound.view", name = "查看")
    @GetMapping("/outbound/from-order")
    public ApiResponse<Map<String, Object>> fromOrder(@RequestParam String orderNo) {
        List<Map<String, Object>> orderRows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, customer_code, customer, warehouse, status, amount, outbound_amount " +
                        "FROM sales_order WHERE order_no = ? OR order_id = ?",
                orderNo, orderNo);
        if (orderRows.isEmpty()) throw new IllegalArgumentException("销售订单不存在：" + orderNo);
        Map<String, Object> order = orderRows.get(0);
        String status = str(pick(order, "status"));
        if (!"APPROVED".equals(status)) throw new IllegalArgumentException("仅已审核的销售订单可生成出库单，当前状态：" + status);

        String orderId = str(pick(order, "order_id"));
        List<Map<String, Object>> details = jdbcTemplate.queryForList("""
                SELECT detail_id, goods_code, goods_name, unit_name, qty, base_qty, convert_qty,
                       price, amount, tax_rate
                FROM sales_order_detail WHERE order_id = ? ORDER BY detail_id
                """, orderId);

        // 已审核出库统一按基本单位汇总；历史 small_unit_qty 缺失时才回退 qty。
        Map<String, BigDecimal> outboundedByGoods = new HashMap<>();
        for (Map<String, Object> r : jdbcTemplate.queryForList("""
                SELECT d.goods_code AS gc,
                       COALESCE(SUM(CASE WHEN COALESCE(d.small_unit_qty, 0) > 0
                                         THEN d.small_unit_qty ELSE d.qty END), 0) AS q
                FROM sales_outbound_detail d
                JOIN sales_outbound h ON d.outbound_id = h.outbound_id
                WHERE h.source_order = ? AND h.status = 'APPROVED'
                GROUP BY d.goods_code
                """, str(pick(order, "order_no")))) {
            outboundedByGoods.put(str(pick(r, "gc")), toBd(pick(r, "q")));
        }

        List<Map<String, Object>> lines = new ArrayList<>();
        for (Map<String, Object> d : details) {
            String goodsCode = str(pick(d, "goods_code"));
            BigDecimal orderQty = toBd(pick(d, "qty"));
            BigDecimal orderBaseQty = SalesOrderCreateService.baseQty(d);
            BigDecimal outboundedPool = outboundedByGoods.getOrDefault(goodsCode, BigDecimal.ZERO);
            BigDecimal outboundedBaseQty = orderBaseQty.min(outboundedPool.max(BigDecimal.ZERO));
            outboundedByGoods.put(goodsCode, outboundedPool.subtract(outboundedBaseQty));
            BigDecimal remainBaseQty = orderBaseQty.subtract(outboundedBaseQty).max(BigDecimal.ZERO);
            BigDecimal convert = orderQty.signum() > 0
                    ? orderBaseQty.divide(orderQty, 8, RoundingMode.HALF_UP) : BigDecimal.ONE;
            if (convert.signum() <= 0) convert = BigDecimal.ONE;
            BigDecimal outboundedQty = outboundedBaseQty.divide(convert, 4, RoundingMode.HALF_UP);
            BigDecimal remainQty = remainBaseQty.divide(convert, 4, RoundingMode.HALF_UP);

            Map<String, Object> line = new HashMap<>();
            line.put("goodsCode", goodsCode);
            line.put("goodsName", str(pick(d, "goods_name")));
            line.put("unitName", str(pick(d, "unit_name")));
            line.put("orderQty", orderQty);
            line.put("outboundedQty", outboundedQty);
            line.put("remainQty", remainQty);
            line.put("orderBaseQty", orderBaseQty);
            line.put("outboundedBaseQty", outboundedBaseQty);
            line.put("remainBaseQty", remainBaseQty);
            line.put("price", toBd(pick(d, "price")));       // 只读
            line.put("taxRate", str(pick(d, "tax_rate")));
            lines.add(line);
        }

        Map<String, Object> result = new HashMap<>();
        result.put("orderNo", str(pick(order, "order_no")));
        result.put("orderId", orderId);
        result.put("customerCode", str(pick(order, "customer_code")));
        result.put("customer", str(pick(order, "customer")));
        result.put("warehouse", str(pick(order, "warehouse")));
        result.put("orderAmount", toBd(pick(order, "amount")));
        result.put("outboundedAmount", toBd(pick(order, "outbound_amount")));
        result.put("details", lines);
        // PRD-28 卡片6：选单预填同属查看链路，价格/金额按字段权限脱敏，防止列表脱敏被此接口绕过
        fieldMasker.mask(result, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(result);
    }

    /**
     * 可选批次列表（供前端「拆行指定批次」下拉）。
     * 返回给定 goods_code / warehouse 下所有 qty > 0 的批次。
     * <p>{@code availableQty = qty − locked_qty}：其他未审核出库单已锁定的批次量不可再选，
     * 前端下拉与行内校验都应看 availableQty，否则会在保存时才被后端的批次锁校验挡下。
     */
    @RequirePerm(value = "sales.outbound.view", name = "查看")
    @GetMapping("/outbound/available-batches")
    public ApiResponse<List<Map<String, Object>>> availableBatches(
            @RequestParam String goodsCode, @RequestParam String warehouse) {
        List<Map<String, Object>> rows = jdbcTemplate.queryForList("""
                SELECT batch_no, qty, COALESCE(locked_qty, 0) AS locked_qty,
                       qty - COALESCE(locked_qty, 0) AS available_qty,
                       cost_price, production_date, expiry_date
                FROM inv_batch_stock
                WHERE goods_code = ? AND warehouse = ? AND qty > 0
                ORDER BY production_date ASC, batch_no ASC
                """, goodsCode, warehouse);
        // PRD-28 卡片6：批次下拉返回的成本价/可用量按字段权限脱敏（注册表全局 key 命中）
        List<Map<String, Object>> batches = rows.stream()
                .map(SalesOutboundController::camelize).toList();
        fieldMasker.mask(batches);
        return ApiResponse.ok(batches);
    }

    // ============ 创建 / 审核 ============

    /**
     * 创建销售出库单。
     *
     * <p>Payload：
     * <pre>
     * {
     *   "sourceOrder": "SO...",
     *   "customer": "...", "warehouse": "...",
     *   "billDate": "...",
     *   "details": [
     *     { "goodsCode": "...", "goodsName": "...", "unitName": "...",
     *       "qty": 100, "price": 35,
     *       "batchNo": "..."  // 可选：指定批次；不填则出库审核走 FIFO（当前 InventoryCostService 未实现 FIFO，
     *                         //        故实际必须填 batchNo 才能扣到批次层。审核时若为空只扣 stock_balance）
     *     }
     *   ]
     * }
     * </pre>
     */
    @RequirePerm(value = "sales.outbound.add", name = "新增")
    @PostMapping("/outbound/create")
    @Transactional
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> request) {
        String sourceOrder = str(request.get("sourceOrder"));
        if (sourceOrder.isBlank()) sourceOrder = str(request.get("bizId"));

        Map<String, Object> order = null;
        if (!sourceOrder.isBlank()) {
            List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                    "SELECT order_id, order_no, customer, customer_code, salesman, salesman_code, delivery_type, warehouse, remark, status " +
                            "FROM sales_order WHERE order_no = ? OR order_id = ?",
                    sourceOrder, sourceOrder);
            if (!rows.isEmpty()) order = rows.get(0);
        }
        if (order != null && !"APPROVED".equals(str(pick(order, "status")))) {
            throw new IllegalArgumentException("销售订单未审核，无法生成出库单");
        }
        // 一张销售订单只允许生成一张出库单（前端【生成出库单】按钮也按此收敛），
        // 避免同一张订单被重复生成出库单、重复占用批次库存
        if (order != null) {
            List<Map<String, Object>> exists = jdbcTemplate.queryForList(
                    "SELECT outbound_no, status FROM sales_outbound WHERE source_order = ?",
                    str(pick(order, "order_no")));
            if (!exists.isEmpty()) {
                List<String> nos = new ArrayList<>();
                for (Map<String, Object> e : exists) nos.add(str(pick(e, "outbound_no")));
                throw new IllegalArgumentException("该销售订单已生成出库单 " + String.join("、", nos)
                        + "，不能重复生成；如需重做请先反审核订单（会删除未审核的出库单）");
            }
        }

        String orderNo = order != null ? str(pick(order, "order_no")) : sourceOrder;
        String customer = strOrDefault(request.get("customer"),
                order != null ? str(pick(order, "customer")) : "");
        String warehouse = strOrDefault(request.get("warehouse"),
                order != null ? str(pick(order, "warehouse")) : "总仓");
        LocalDate billDate = parseDate(request.get("billDate"), LocalDate.now());
        // 主表备注：请求携带 > 订单 > 空
        String remark = strOrDefault(request.get("remark"),
                order != null ? str(pick(order, "remark")) : "");
        // 来源订单的归属快照不可被出库请求覆盖，避免姓名与编号拼成不同业务员。
        String salesman = order != null
                ? str(pick(order, "salesman"))
                : str(request.get("salesman"));
        String salesmanCode = order != null ? str(pick(order, "salesman_code")) : "";
        if (salesman.isBlank() && !salesmanCode.isBlank()) salesman = resolveSalesmanName(salesmanCode);
        // 来源订单是配送方式的唯一事实源，不能用出库请求把自提单改回配送单。
        String deliveryType = normalizeDeliveryType(order != null
                ? pick(order, "delivery_type") : request.get("deliveryType"));
        String territory = str(request.get("territory"));
        String routeLine = str(request.get("routeLine"));
        if (territory.isBlank() || routeLine.isBlank() || salesman.isBlank()) {
            String customerCode = order != null ? str(pick(order, "customer_code")) : "";
            if (!customerCode.isBlank()) {
                List<Map<String, Object>> cust = jdbcTemplate.queryForList(
                        "SELECT salesman AS s, territory AS t, route_line AS r FROM base_customer WHERE customer_code = ? LIMIT 1",
                        customerCode);
                if (!cust.isEmpty()) {
                    if (salesman.isBlank()) salesman = str(pick(cust.get(0), "s"));
                    if (territory.isBlank()) territory = str(pick(cust.get(0), "t"));
                    if (routeLine.isBlank()) routeLine = str(pick(cust.get(0), "r"));
                }
            }
        }
        if (salesmanCode.isBlank()) salesmanCode = resolveSalesmanCode(salesman);

        // driver：优先请求填的实际司机 > 线路上配置的默认司机。发货单/拒收入库单都从这里快照。
        String driver = str(request.get("driver"));
        if (driver.isBlank() && !routeLine.isBlank()) {
            List<String> lineDrivers = jdbcTemplate.queryForList(
                    "SELECT driver FROM base_route_line WHERE route_line_name = ? OR route_line_code = ? LIMIT 1",
                    String.class, routeLine, routeLine);
            if (!lineDrivers.isEmpty()) driver = str(lineDrivers.get(0));
        }

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> reqDetails = request.get("details") instanceof List<?> l
                ? (List<Map<String, Object>>) l : new ArrayList<>();

        // 明细为空时按订单预填一商品一行
        if (reqDetails.isEmpty() && order != null) {
            String orderId = str(pick(order, "order_id"));
            for (Map<String, Object> od : jdbcTemplate.queryForList("""
                    SELECT goods_code, goods_name, unit_name, qty, price
                    FROM sales_order_detail WHERE order_id = ? ORDER BY detail_id
                    """, orderId)) {
                Map<String, Object> line = new HashMap<>();
                line.put("goodsCode", str(pick(od, "goods_code")));
                line.put("goodsName", str(pick(od, "goods_name")));
                line.put("unitName", str(pick(od, "unit_name")));
                line.put("qty", toBd(pick(od, "qty")));
                line.put("price", toBd(pick(od, "price")));
                reqDetails.add(line);
            }
        }
        if (reqDetails.isEmpty()) throw new IllegalArgumentException("出库明细不能为空");

        // 一次性反查明细里所有商品的 base_goods 扩展字段（spec / barcode / base_unit / unit_config）
        java.util.Set<String> codes = new java.util.HashSet<>();
        for (Map<String, Object> line : reqDetails) codes.add(str(line.get("goodsCode")));
        Map<String, Map<String, Object>> goodsInfo = new HashMap<>();
        if (!codes.isEmpty()) {
            String inClause = String.join(",", java.util.Collections.nCopies(codes.size(), "?"));
            List<Map<String, Object>> gRows = jdbcTemplate.queryForList(
                    "SELECT goods_code, spec, barcode, base_unit, unit_config FROM base_goods WHERE goods_code IN (" + inClause + ")",
                    codes.toArray());
            for (Map<String, Object> g : gRows) goodsInfo.put(str(pick(g, "goods_code")), g);
        }

        // 校验与库存动作都按基本单位：箱装订单不能再拿箱数直接和瓶库存比较。
        Map<String, BigDecimal> orderConverts = order != null
                ? orderLineConverts(str(pick(order, "order_id"))) : Map.of();
        if (order != null) {
            String orderId = str(pick(order, "order_id"));
            Map<String, BigDecimal> orderQtyByGoods = new HashMap<>();
            for (Map<String, Object> od : jdbcTemplate.queryForList(
                    "SELECT goods_code, qty, base_qty, convert_qty FROM sales_order_detail WHERE order_id = ?", orderId)) {
                orderQtyByGoods.merge(str(pick(od, "goods_code")),
                        SalesOrderCreateService.baseQty(od), BigDecimal::add);
            }
            Map<String, BigDecimal> outboundedByGoods = approvedOutboundBaseQty(orderNo, null);
            Map<String, BigDecimal> thisTimeByGoods = new HashMap<>();
            for (Map<String, Object> line : reqDetails) {
                String code = str(line.get("goodsCode"));
                thisTimeByGoods.merge(code, requestBaseQty(line, goodsInfo.get(code), orderConverts), BigDecimal::add);
            }
            for (Map.Entry<String, BigDecimal> e : thisTimeByGoods.entrySet()) {
                BigDecimal orderQ = orderQtyByGoods.getOrDefault(e.getKey(), BigDecimal.ZERO);
                BigDecimal outbounded = outboundedByGoods.getOrDefault(e.getKey(), BigDecimal.ZERO);
                BigDecimal remain = orderQ.subtract(outbounded);
                if (e.getValue().compareTo(remain) > 0) {
                    throw new IllegalArgumentException("商品 " + e.getKey() + " 本次出库基本单位 "
                            + e.getValue().toPlainString() + " 超过订单剩余基本单位 " + remain.toPlainString());
                }
            }
        }

        BigDecimal totalQty = BigDecimal.ZERO;
        BigDecimal totalAmount = BigDecimal.ZERO;
        BigDecimal totalCostAmount = BigDecimal.ZERO;
        for (Map<String, Object> line : reqDetails) {
            BigDecimal q = toBd(line.get("qty"));
            BigDecimal p = toBd(line.get("price"));
            BigDecimal a = q.multiply(p).setScale(2, RoundingMode.HALF_UP);
            BigDecimal cp = toBd(line.get("costPrice"));
            if (cp.signum() == 0) {
                cp = inventoryCostService.getCurrentCostPrice(str(line.get("goodsCode")), warehouse);
                if (cp == null) cp = BigDecimal.ZERO;
            }
            BigDecimal smallUnitQty = requestBaseQty(line,
                    goodsInfo.get(str(line.get("goodsCode"))), orderConverts);
            BigDecimal ca = smallUnitQty.multiply(cp).setScale(2, RoundingMode.HALF_UP);
            line.put("_smallUnitQty", smallUnitQty);
            line.put("_amount", a);
            line.put("_costPrice", cp);
            line.put("_costAmount", ca);
            totalQty = totalQty.add(q);
            totalAmount = totalAmount.add(a);
            totalCostAmount = totalCostAmount.add(ca);
        }

        String id = "SOU" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
        String no = billNoGen.nextNo(
                com.erp.common.util.BillNoGenerator.BillType.SALES_OUTBOUND, "sales_outbound", "outbound_no");

        jdbcTemplate.update("""
                INSERT INTO sales_outbound (outbound_id, outbound_no, source_order, customer, warehouse,
                    bill_date, qty, amount, cost_amount, status, stock_updated, receipt_generated,
                    salesman, salesman_code, delivery_type, territory, route_line, driver, remark)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', FALSE, FALSE, ?, ?, ?, ?, ?, ?, ?)
                """, id, no, orderNo, customer, warehouse, billDate, totalQty, totalAmount, totalCostAmount,
                salesman, salesmanCode, deliveryType, territory, routeLine, emptyToNull(driver), remark);

        for (Map<String, Object> line : reqDetails) {
            BigDecimal q = toBd(line.get("qty"));
            BigDecimal p = toBd(line.get("price"));
            BigDecimal a = (BigDecimal) line.get("_amount");
            BigDecimal cp = (BigDecimal) line.get("_costPrice");
            BigDecimal ca = (BigDecimal) line.get("_costAmount");
            String batchNo = str(line.get("batchNo"));
            LocalDate productionDate = parseDate(line.get("productionDate"), null);
            String detailRemark = str(line.get("remark"));

            String code = str(line.get("goodsCode"));
            Map<String, Object> g = goodsInfo.get(code);
            String spec = g != null ? str(pick(g, "spec")) : str(line.get("spec"));
            String barcode = g != null ? str(pick(g, "barcode")) : str(line.get("barcode"));
            String smallUnitName = g != null ? str(pick(g, "base_unit")) : str(line.get("smallUnitName"));
            BigDecimal smallUnitQty = (BigDecimal) line.get("_smallUnitQty");

            String detailId = "SOUD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO sales_outbound_detail (detail_id, outbound_id, goods_code, goods_name,
                        warehouse, unit_name, qty, batch_no, price, amount, cost_price, cost_amount,
                        spec, barcode, production_date, small_unit_name, small_unit_qty, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, id, code, str(line.get("goodsName")),
                    warehouse, str(line.get("unitName")), q, batchNo, p, a, cp, ca,
                    spec, barcode, productionDate, smallUnitName, smallUnitQty, detailRemark);

            // 出库单占用批次库存：锁定所选批次。
            // 不联动 inv_stock_balance —— 这批量已被来源销售订单锁在 balance 层，联动就是双重占用。
            inventoryCostService.lockBatch(code, warehouse, batchNo, smallUnitQty);
        }

        log("sales.outbound", "CREATE", no, "创建销售出库单（来源订单：" + orderNo + "）并锁定所选批次");
        return ApiResponse.ok(GenericResult.row(
                "outboundId", id, "outboundNo", no,
                "sourceOrder", orderNo, "status", "PENDING"));
    }

    /**
     * PENDING 出库单编辑 —— 允许改主表 remark / 明细 qty / batch_no / production_date / remark。
     * 明细整表替换（跟采购入库编辑一致的策略）。
     */
    @RequirePerm(value = "sales.outbound.edit", name = "修改")
    @PostMapping("/outbound/update")
    @Transactional
    public ApiResponse<Map<String, Object>> update(@RequestBody Map<String, Object> request) {
        String key = str(request.get("outboundId"));
        if (key.isBlank()) key = str(request.get("bizId"));
        if (key.isBlank()) return ApiResponse.fail("400", "缺少 outboundId");

        List<Map<String, Object>> heads = jdbcTemplate.queryForList(
                "SELECT outbound_id, outbound_no, source_order, status FROM sales_outbound WHERE outbound_id = ? OR outbound_no = ?",
                key, key);
        if (heads.isEmpty()) return ApiResponse.fail("404", "出库单不存在");
        String status = str(pick(heads.get(0), "status"));
        if (!"PENDING".equals(status)) return ApiResponse.fail("400", "仅待审核出库单可编辑，当前状态：" + status);
        String outboundId = str(pick(heads.get(0), "outbound_id"));
        String outboundNo = str(pick(heads.get(0), "outbound_no"));
        String sourceOrderNo = str(pick(heads.get(0), "source_order"));

        // 编辑：先删旧明细，再复用 create 的明细写入逻辑（简化：调用一次内部辅助方法）
        // 校验：Σ本次出库 ≤ 商品订单剩余（排除当前出库单）
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> reqDetails = request.get("details") instanceof List<?> l
                ? (List<Map<String, Object>>) l : new ArrayList<>();
        if (reqDetails.isEmpty()) return ApiResponse.fail("400", "出库明细不能为空");

        // 反查 base_goods 补 spec / barcode / smallUnit / unit_config
        java.util.Set<String> codes = new java.util.HashSet<>();
        for (Map<String, Object> line : reqDetails) codes.add(str(line.get("goodsCode")));
        Map<String, Map<String, Object>> goodsInfo = new HashMap<>();
        if (!codes.isEmpty()) {
            String inClause = String.join(",", java.util.Collections.nCopies(codes.size(), "?"));
            List<Map<String, Object>> gRows = jdbcTemplate.queryForList(
                    "SELECT goods_code, spec, barcode, base_unit, unit_config FROM base_goods WHERE goods_code IN (" + inClause + ")",
                    codes.toArray());
            for (Map<String, Object> g : gRows) goodsInfo.put(str(pick(g, "goods_code")), g);
        }

        Map<String, BigDecimal> orderConverts = sourceOrderNo.isBlank()
                ? Map.of() : orderLineConverts(sourceOrderNo);
        if (!sourceOrderNo.isBlank()) {
            List<Map<String, Object>> orderRows = jdbcTemplate.queryForList(
                    "SELECT order_id FROM sales_order WHERE order_no = ?", sourceOrderNo);
            if (!orderRows.isEmpty()) {
                String orderId = str(pick(orderRows.get(0), "order_id"));
                Map<String, BigDecimal> orderQtyByGoods = new HashMap<>();
                for (Map<String, Object> od : jdbcTemplate.queryForList(
                        "SELECT goods_code, qty, base_qty, convert_qty FROM sales_order_detail WHERE order_id = ?", orderId)) {
                    orderQtyByGoods.merge(str(pick(od, "goods_code")),
                            SalesOrderCreateService.baseQty(od), BigDecimal::add);
                }
                Map<String, BigDecimal> outboundedByGoods = approvedOutboundBaseQty(sourceOrderNo, outboundId);
                Map<String, BigDecimal> thisTimeByGoods = new HashMap<>();
                for (Map<String, Object> line : reqDetails) {
                    String code = str(line.get("goodsCode"));
                    thisTimeByGoods.merge(code, requestBaseQty(line, goodsInfo.get(code), orderConverts), BigDecimal::add);
                }
                for (Map.Entry<String, BigDecimal> e : thisTimeByGoods.entrySet()) {
                    BigDecimal orderQ = orderQtyByGoods.getOrDefault(e.getKey(), BigDecimal.ZERO);
                    BigDecimal outbounded = outboundedByGoods.getOrDefault(e.getKey(), BigDecimal.ZERO);
                    BigDecimal remain = orderQ.subtract(outbounded);
                    if (e.getValue().compareTo(remain) > 0) {
                        throw new IllegalArgumentException("商品 " + e.getKey() + " 本次出库基本单位 "
                                + e.getValue().toPlainString() + " 超过订单剩余基本单位 " + remain.toPlainString());
                    }
                }
            }
        }

        // 从当前主表拿 warehouse（明细写入需要）
        List<Map<String, Object>> full = jdbcTemplate.queryForList(
                "SELECT warehouse FROM sales_outbound WHERE outbound_id = ?", outboundId);
        String warehouse = full.isEmpty() ? "总仓" : str(pick(full.get(0), "warehouse"));

        BigDecimal totalQty = BigDecimal.ZERO;
        BigDecimal totalAmount = BigDecimal.ZERO;
        BigDecimal totalCostAmount = BigDecimal.ZERO;
        for (Map<String, Object> line : reqDetails) {
            BigDecimal q = toBd(line.get("qty"));
            BigDecimal p = toBd(line.get("price"));
            BigDecimal a = q.multiply(p).setScale(2, RoundingMode.HALF_UP);
            BigDecimal cp = toBd(line.get("costPrice"));
            if (cp.signum() == 0) {
                cp = inventoryCostService.getCurrentCostPrice(str(line.get("goodsCode")), warehouse);
                if (cp == null) cp = BigDecimal.ZERO;
            }
            BigDecimal smallUnitQty = requestBaseQty(line,
                    goodsInfo.get(str(line.get("goodsCode"))), orderConverts);
            BigDecimal ca = smallUnitQty.multiply(cp).setScale(2, RoundingMode.HALF_UP);
            line.put("_smallUnitQty", smallUnitQty);
            line.put("_amount", a);
            line.put("_costPrice", cp);
            line.put("_costAmount", ca);
            totalQty = totalQty.add(q);
            totalAmount = totalAmount.add(a);
            totalCostAmount = totalCostAmount.add(ca);
        }

        // 主表更新（driver 未传时保持原值，避免编辑时把已指派的司机清掉）
        jdbcTemplate.update("""
                UPDATE sales_outbound SET qty = ?, amount = ?, cost_amount = ?, remark = ?,
                    driver = COALESCE(?, driver)
                WHERE outbound_id = ?
                """, totalQty, totalAmount, totalCostAmount, str(request.get("remark")),
                emptyToNull(str(request.get("driver"))), outboundId);

        // 删旧明细（先释放旧明细占用的批次锁，否则改批次/改数量后旧锁会残留）
        releaseBatchLocksOf(outboundId);
        jdbcTemplate.update("DELETE FROM sales_outbound_detail WHERE outbound_id = ?", outboundId);

        // 写新明细
        for (Map<String, Object> line : reqDetails) {
            BigDecimal q = toBd(line.get("qty"));
            BigDecimal p = toBd(line.get("price"));
            BigDecimal a = (BigDecimal) line.get("_amount");
            BigDecimal cp = (BigDecimal) line.get("_costPrice");
            BigDecimal ca = (BigDecimal) line.get("_costAmount");
            String batchNo = str(line.get("batchNo"));
            LocalDate productionDate = parseDate(line.get("productionDate"), null);
            String detailRemark = str(line.get("remark"));

            String code = str(line.get("goodsCode"));
            Map<String, Object> g = goodsInfo.get(code);
            String spec = g != null ? str(pick(g, "spec")) : str(line.get("spec"));
            String barcode = g != null ? str(pick(g, "barcode")) : str(line.get("barcode"));
            String smallUnitName = g != null ? str(pick(g, "base_unit")) : str(line.get("smallUnitName"));
            BigDecimal smallUnitQty = (BigDecimal) line.get("_smallUnitQty");

            String detailId = "SOUD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO sales_outbound_detail (detail_id, outbound_id, goods_code, goods_name,
                        warehouse, unit_name, qty, batch_no, price, amount, cost_price, cost_amount,
                        spec, barcode, production_date, small_unit_name, small_unit_qty, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, outboundId, code, str(line.get("goodsName")),
                    warehouse, str(line.get("unitName")), q, batchNo, p, a, cp, ca,
                    spec, barcode, productionDate, smallUnitName, smallUnitQty, detailRemark);

            // 按新明细重新锁定批次
            inventoryCostService.lockBatch(code, warehouse, batchNo, smallUnitQty);
        }

        log("sales.outbound", "UPDATE", outboundNo, "销售出库单编辑，已按新明细重锁批次");
        return ApiResponse.ok(Map.of("outboundId", outboundId, "success", true));
    }

    /** 释放某张出库单当前明细占用的批次锁定（编辑重锁前 / 审核扣批次实物前调用）。 */
    private void releaseBatchLocksOf(String outboundId) {
        for (Map<String, Object> d : jdbcTemplate.queryForList(
                "SELECT goods_code, warehouse, batch_no, small_unit_qty, qty " +
                        "FROM sales_outbound_detail WHERE outbound_id = ?", outboundId)) {
            inventoryCostService.releaseBatchLock(
                    str(pick(d, "goods_code")),
                    str(pick(d, "warehouse")),
                    str(pick(d, "batch_no")),
                    outboundBaseQty(d));
        }
    }

    /** 来源订单的换算率快照；商品档案后续改单位配置不得改变旧订单的锁库/出库数量。 */
    private Map<String, BigDecimal> orderLineConverts(String orderKey) {
        Map<String, BigDecimal> result = new HashMap<>();
        for (Map<String, Object> detail : jdbcTemplate.queryForList(
                "SELECT d.goods_code, d.unit_name, d.qty, d.base_qty, d.convert_qty "
                        + "FROM sales_order_detail d JOIN sales_order o ON o.order_id=d.order_id "
                        + "WHERE o.order_id=? OR o.order_no=?", orderKey, orderKey)) {
            result.put(orderLineKey(str(pick(detail, "goods_code")), str(pick(detail, "unit_name"))),
                    orderConvertQty(detail));
        }
        return result;
    }

    private static BigDecimal requestBaseQty(Map<String, Object> line, Map<String, Object> goods,
                                             Map<String, BigDecimal> orderConverts) {
        BigDecimal convert = orderConverts.get(orderLineKey(
                str(line.get("goodsCode")), str(line.get("unitName"))));
        BigDecimal qty = toBd(line.get("qty"));
        return convert != null && convert.signum() > 0
                ? qty.multiply(convert) : smallUnitQty(goods, str(line.get("unitName")), qty);
    }

    private static String orderLineKey(String goodsCode, String unitName) {
        return goodsCode + "\u0000" + unitName;
    }

    /** 原订单销售单位到基本单位的换算率，兼容历史 base_qty/convert_qty 缺失。 */
    private static BigDecimal orderConvertQty(Map<String, Object> orderDetail) {
        BigDecimal convert = toBd(pick(orderDetail, "convert_qty"));
        if (convert.signum() <= 0) {
            BigDecimal qty = toBd(pick(orderDetail, "qty"));
            BigDecimal baseQty = toBd(pick(orderDetail, "base_qty"));
            if (qty.signum() > 0 && baseQty.signum() > 0) {
                convert = baseQty.divide(qty, 8, RoundingMode.HALF_UP);
            }
        }
        return convert.signum() > 0 ? convert : BigDecimal.ONE;
    }

    /**
     * 从 unit_config JSON 中查找指定单位对应的换算率（→ 小单位数量）。
     * unit_config 形如：[{"unitType":"小单位","unitName":"瓶","convertQty":1}, {"unitType":"大单位","unitName":"箱","convertQty":24}]
     * 传入 unitName（如"箱"），返回其 convertQty（如 24）。若是小单位或找不到返回 1。
     */
    private static BigDecimal smallUnitQty(Map<String, Object> goods, String unitName, BigDecimal qty) {
        if (goods == null) return qty;
        Object unitConfig = pick(goods, "unit_config");
        if (unitConfig == null) return qty;
        try {
            BigDecimal convert = extractSmallUnitConvertQty(String.valueOf(unitConfig), unitName);
            return convert != null && convert.signum() > 0 ? qty.multiply(convert) : qty;
        } catch (Exception ignored) {
            return qty;
        }
    }

    /** 已审核出库按基本单位汇总；编辑时可排除当前单，历史空小单位量兼容回退 qty。 */
    private Map<String, BigDecimal> approvedOutboundBaseQty(String orderNo, String excludedOutboundId) {
        StringBuilder sql = new StringBuilder("""
                SELECT d.goods_code AS goods_code,
                       COALESCE(SUM(CASE WHEN COALESCE(d.small_unit_qty, 0) > 0
                                         THEN d.small_unit_qty ELSE d.qty END), 0) AS base_qty
                FROM sales_outbound_detail d
                JOIN sales_outbound h ON d.outbound_id = h.outbound_id
                WHERE h.source_order = ? AND h.status = 'APPROVED'
                """);
        List<Object> args = new ArrayList<>();
        args.add(orderNo);
        if (excludedOutboundId != null && !excludedOutboundId.isBlank()) {
            sql.append(" AND h.outbound_id <> ?");
            args.add(excludedOutboundId);
        }
        sql.append(" GROUP BY d.goods_code");
        Map<String, BigDecimal> result = new HashMap<>();
        for (Map<String, Object> row : jdbcTemplate.queryForList(sql.toString(), args.toArray())) {
            result.put(str(pick(row, "goods_code")), toBd(pick(row, "base_qty")));
        }
        return result;
    }

    /** 已保存出库明细的库存数量；历史行没有 small_unit_qty 时兼容回退 qty。 */
    private static BigDecimal outboundBaseQty(Map<String, Object> detail) {
        BigDecimal smallQty = toBd(pick(detail, "small_unit_qty"));
        return smallQty.signum() > 0 ? smallQty : toBd(pick(detail, "qty"));
    }

    private static BigDecimal extractSmallUnitConvertQty(String unitConfigJson, String unitName) {
        if (unitConfigJson == null || unitConfigJson.isBlank() || unitName == null || unitName.isBlank())
            return BigDecimal.ONE;
        try {
            com.fasterxml.jackson.databind.ObjectMapper om = new com.fasterxml.jackson.databind.ObjectMapper();
            com.fasterxml.jackson.databind.JsonNode arr = om.readTree(unitConfigJson);
            if (arr.isArray()) {
                for (com.fasterxml.jackson.databind.JsonNode node : arr) {
                    if (unitName.equals(node.path("unitName").asText())) {
                        return new BigDecimal(node.path("convertQty").asText("1"));
                    }
                }
            }
        } catch (Exception ignore) { /* fall through */ }
        return BigDecimal.ONE;
    }

    @RequirePerm(value = "sales.outbound.audit", name = "审核")
    @PostMapping("/outbound/audit")
    @Transactional
    public ApiResponse<Map<String, Object>> audit(@Valid @RequestBody AuditRequest request) {
        // 业务日结守卫【回填】：审核以当天为生效日，结账日后禁止写入。bizId 可能是主键，先回查单号。
        List<Map<String, Object>> dayCloseHeads = jdbcTemplate.queryForList(
                "SELECT outbound_no FROM sales_outbound WHERE outbound_id = ? OR outbound_no = ?",
                request.bizId(), request.bizId());
        if (!dayCloseHeads.isEmpty()) {
            dayCloseGuard.assertWritable(LocalDate.now(), "销售出库单",
                    str(pick(dayCloseHeads.get(0), "outbound_no")));
        }
        // 原子抢占：先把 PENDING 行条件翻转为 AUDITING（仅本事务能命中 WHERE status='PENDING'），
        // 杜绝两个并发审核同时读到 PENDING 后双扣库存。AUDITING 为瞬时态，事务提交时被 auditOutbound 改为 APPROVED。
        int claimed = jdbcTemplate.update("""
                UPDATE sales_outbound SET status = 'AUDITING'
                WHERE (outbound_id = ? OR outbound_no = ?) AND status = 'PENDING'
                """, request.bizId(), request.bizId());
        if (claimed == 0) {
            // 不存在或已被审核/正在审核 —— 若已 APPROVED 则幂等返回已有发货单号
            List<Map<String, Object>> done = jdbcTemplate.queryForList("""
                    SELECT outbound_id, outbound_no, status FROM sales_outbound
                    WHERE outbound_id = ? OR outbound_no = ?
                    """, request.bizId(), request.bizId());
            if (!done.isEmpty() && "APPROVED".equals(str(pick(done.get(0), "status")))) {
                String existNo = str(pick(done.get(0), "outbound_no"));
                String receiptNo = jdbcTemplate.queryForObject(
                        "SELECT receipt_no FROM sales_receipt WHERE source_outbound_no = ? ORDER BY create_time DESC LIMIT 1",
                        String.class, existNo);
                return ApiResponse.ok(Map.of(
                        "outboundId", str(pick(done.get(0), "outbound_id")),
                        "status", "APPROVED",
                        "receiptNo", receiptNo == null ? "" : receiptNo,
                        "effect", "出库单已审核（幂等返回）"));
            }
            throw new IllegalArgumentException("出库单不存在或已审核");
        }
        // bizId 可能是出库单号而非主键，回查真实 outbound_id
        List<Map<String, Object>> claimedRows = jdbcTemplate.queryForList("""
                SELECT outbound_id FROM sales_outbound
                WHERE outbound_id = ? OR outbound_no = ?
                """, request.bizId(), request.bizId());
        String outboundId = str(pick(claimedRows.get(0), "outbound_id"));
        // 负库存红线：按本单明细预测扣减后是否会出现库存/批次实物不足，命中则需「负库存授权」（PRD-28 卡片6）
        NegStock neg = probeNegativeStock(outboundId);
        boolean allowNegative = false;
        if (neg != null) {
            approvalService.requireApproval(
                    com.erp.common.security.approval.ApprovalType.NEGATIVE_STOCK,
                    "sales.outbound", neg.outboundNo(), neg.reason(),
                    request.approverAccount(), request.approverPassword());
            allowNegative = true;
        }
        String receiptNo = auditOutbound(outboundId, "销售出库审核", allowNegative);
        return ApiResponse.ok(Map.of(
                "outboundId", outboundId,
                "status", "APPROVED",
                "receiptNo", receiptNo,
                "effect", "已扣减库存并生成销售发货单 " + receiptNo));
    }

    /**
     * 出库审核核心（包级可见，供 WMS 波次拣货完成/复核通过复用）。
     *
     * <p>扣减口径：释放批次锁与来源订单的余额锁 → 调 {@link InventoryCostService#salesOutbound}
     * 扣实物/写流水 → 回写订单出库状态 → 自动生成销售发货单。WMS 不自行碰金额/成本。
     *
     * @return 生成的销售发货单号
     */
    @Transactional
    String auditOutbound(String outboundId, String logDetail) {
        // WMS 波次等自动链路严格模式：不允许负库存
        return auditOutbound(outboundId, logDetail, false);
    }

    /**
     * 出库审核核心（包级可见）。{@code allowNegative=true} 仅用于经「负库存授权」后的人工销售出库，
     * 透传给 {@link InventoryCostService#salesOutbound} 去掉库存守卫，允许结存为负。
     */
    @Transactional
    String auditOutbound(String outboundId, String logDetail, boolean allowNegative) {
        List<Map<String, Object>> heads = jdbcTemplate.queryForList(
                "SELECT outbound_id, outbound_no, source_order FROM sales_outbound WHERE outbound_id = ?",
                outboundId);
        if (heads.isEmpty()) throw new IllegalArgumentException("出库单不存在：" + outboundId);
        Map<String, Object> outbound = heads.get(0);
        String outboundNo = str(pick(outbound, "outbound_no"));
        String sourceOrderNo = str(pick(outbound, "source_order"));

        List<Map<String, Object>> details = jdbcTemplate.queryForList(
                "SELECT * FROM sales_outbound_detail WHERE outbound_id = ?", outboundId);

        // 扣减库存：按批次或按 goods_code 合计
        // 出库 = 两层锁定同时兑现：
        //   · batch 层：本出库单创建时锁定了所选批次，扣批次实物前必须先释放，否则锁会残留在批次上
        //   · balance 层：来源订单从创建起就锁着这批量，不先释放，salesOutbound 的
        //     「可用库存 = 实物 − 锁定 − 冻结」校验会被自己的锁定挡下
        for (Map<String, Object> d : details) {
            BigDecimal baseQty = outboundBaseQty(d);
            inventoryCostService.releaseBatchLock(
                    str(pick(d, "goods_code")),
                    str(pick(d, "warehouse")),
                    str(pick(d, "batch_no")), baseQty);
            if (!sourceOrderNo.isBlank()) {
                inventoryCostService.releaseLock(
                        str(pick(d, "goods_code")),
                        str(pick(d, "warehouse")), baseQty);
            }
            inventoryCostService.salesOutbound(
                    str(pick(d, "goods_code")),
                    str(pick(d, "goods_name")),
                    str(pick(d, "warehouse")),
                    str(pick(d, "batch_no")),  // 可空 → 只扣 stock_balance 不扣批次层
                    baseQty,
                    outboundNo,
                    allowNegative
            );
        }

        // 通用单据规则：审核翻转状态时回填单据日期为当天（业务日结生效日口径）
        jdbcTemplate.update(
                "UPDATE sales_outbound SET status = 'APPROVED', stock_updated = TRUE, bill_date = CURRENT_DATE "
                        + "WHERE outbound_id = ?",
                outboundId);

        // 回写销售订单 outbound_amount / outbound_status
        if (!sourceOrderNo.isBlank()) {
            List<Map<String, Object>> orderRows = jdbcTemplate.queryForList(
                    "SELECT order_id, amount FROM sales_order WHERE order_no = ?", sourceOrderNo);
            if (!orderRows.isEmpty()) {
                BigDecimal orderAmount = toBd(pick(orderRows.get(0), "amount"));
                BigDecimal cumulativeAmount = toBd(jdbcTemplate.queryForObject("""
                        SELECT COALESCE(SUM(amount), 0)
                        FROM sales_outbound
                        WHERE source_order = ? AND status = 'APPROVED'
                        """, BigDecimal.class, sourceOrderNo));
                String outboundStatus;
                if (cumulativeAmount.signum() <= 0) outboundStatus = "未出库";
                else if (orderAmount.signum() > 0 && cumulativeAmount.compareTo(orderAmount) >= 0) outboundStatus = "已出库";
                else outboundStatus = "部分出库";
                jdbcTemplate.update("""
                        UPDATE sales_order
                        SET outbound_amount = ?, outbound_status = ?
                        WHERE order_no = ?
                        """, cumulativeAmount, outboundStatus, sourceOrderNo);
            }
        }

        log("sales.outbound", "AUDIT", outboundNo, logDetail);

        // 总账钩子：销售出库结转成本事件（成本取库存流水移动加权平均价；事务提交后落事件池）
        glHooks.onSalesOutboundAudited(outboundNo);

        // 自动生成销售发货单（幂等）
        String receiptNo = receiptController.generateFromOutbound(outboundId);
        jdbcTemplate.update(
                "UPDATE sales_outbound SET receipt_generated = TRUE WHERE outbound_id = ?",
                outboundId);
        return receiptNo;
    }

    /** 负库存探针结果：出库单号 + 人话原因；库存充足时 {@link #probeNegativeStock} 返回 null。 */
    private record NegStock(String outboundNo, String reason) {}

    /**
     * 预测本次出库扣减后是否会出现库存/批次实物不足。口径与 {@code auditOutbound → salesOutbound}
     * 严格模式守卫完全一致：
     * <ul>
     *   <li>余额层：扣实物前先释放本单锁定（仅来源订单非空），实际释放 min(qty, locked)，
     *       故守卫时刻可用 = 当前 available + min(qty, locked)；</li>
     *   <li>批次层：守卫比的是批次实物 {@code qty}（与批次锁无关，批次锁在扣减前已释放）。</li>
     * </ul>
     */
    private NegStock probeNegativeStock(String outboundId) {
        List<Map<String, Object>> heads = jdbcTemplate.queryForList(
                "SELECT outbound_no, source_order FROM sales_outbound WHERE outbound_id = ?", outboundId);
        if (heads.isEmpty()) return null;
        String outboundNo = str(pick(heads.get(0), "outbound_no"));
        boolean hasSource = !str(pick(heads.get(0), "source_order")).isBlank();
        List<Map<String, Object>> details = jdbcTemplate.queryForList(
                "SELECT goods_code, goods_name, warehouse, batch_no, small_unit_qty, qty "
                        + "FROM sales_outbound_detail WHERE outbound_id = ?", outboundId);
        List<String> breaches = new ArrayList<>();
        for (Map<String, Object> d : details) {
            String goods = str(pick(d, "goods_code"));
            String goodsName = str(pick(d, "goods_name"));
            String wh = str(pick(d, "warehouse"));
            String batch = str(pick(d, "batch_no"));
            BigDecimal qty = outboundBaseQty(d);
            String label = (goodsName.isBlank() ? goods : goodsName) + "（" + wh + "）";

            // 余额层
            List<Map<String, Object>> bal = jdbcTemplate.queryForList(
                    "SELECT COALESCE(available_qty, 0) AS avail, COALESCE(locked_qty, 0) AS locked "
                            + "FROM inv_stock_balance WHERE goods_code = ? AND warehouse = ?",
                    goods, wh);
            if (bal.isEmpty()) {
                breaches.add(label + " 无库存记录");
            } else {
                BigDecimal avail = toBd(pick(bal.get(0), "avail"));
                BigDecimal locked = toBd(pick(bal.get(0), "locked"));
                BigDecimal released = hasSource ? locked.min(qty) : BigDecimal.ZERO;
                BigDecimal guardAvail = avail.add(released);
                if (guardAvail.compareTo(qty) < 0) {
                    breaches.add(label + " 可用库存不足：需 " + qty.toPlainString()
                            + "，可用 " + guardAvail.toPlainString()
                            + "（缺口 " + qty.subtract(guardAvail).toPlainString() + "）");
                }
            }

            // 批次层：守卫比批次实物 qty
            if (!batch.isBlank()) {
                List<Map<String, Object>> b = jdbcTemplate.queryForList(
                        "SELECT COALESCE(qty, 0) AS bqty FROM inv_batch_stock "
                                + "WHERE goods_code = ? AND warehouse = ? AND batch_no = ?",
                        goods, wh, batch);
                if (b.isEmpty()) {
                    breaches.add(label + " 批次 " + batch + " 不存在");
                } else {
                    BigDecimal bqty = toBd(pick(b.get(0), "bqty"));
                    if (bqty.compareTo(qty) < 0) {
                        breaches.add(label + " 批次 " + batch + " 实物不足：需 " + qty.toPlainString()
                                + "，批次库存 " + bqty.toPlainString()
                                + "（缺口 " + qty.subtract(bqty).toPlainString() + "）");
                    }
                }
            }
        }
        if (breaches.isEmpty()) return null;
        return new NegStock(outboundNo, "本次出库将导致负库存：" + String.join("；", breaches));
    }

    /**
     * WMS 波次完成时：按已分配批次生成并审核一张销售出库单，扣库存并生成发货单。
     *
     * <p>与人工 {@code /sales/outbound/create} 的区别：批次锁在波次<b>下放</b>时已由
     * {@code InventoryCostService.lockBatch} 预先占好，这里写明细时<b>不再重复加锁</b>，
     * 直接进入审核兑现。{@code lines} 每项为 {@code {goodsCode, qty, batchNo}}，其中 qty 为已拣基本单位数量。
     *
     * @return 生成的销售发货单号
     */
    @Transactional
    public String createAndAuditForWms(String sourceOrderNo, String warehouse,
                                       List<Map<String, Object>> lines, String logDetail) {
        if (sourceOrderNo == null || sourceOrderNo.isBlank()) {
            throw new IllegalArgumentException("缺少来源销售订单号");
        }
        List<Map<String, Object>> orderRows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, customer, customer_code, salesman, salesman_code, " +
                        "delivery_type, warehouse, remark, status, amount " +
                        "FROM sales_order WHERE order_no = ? OR order_id = ?",
                sourceOrderNo, sourceOrderNo);
        if (orderRows.isEmpty()) throw new IllegalArgumentException("销售订单不存在：" + sourceOrderNo);
        Map<String, Object> order = orderRows.get(0);
        if (!"APPROVED".equals(str(pick(order, "status")))) {
            throw new IllegalArgumentException("销售订单未审核，无法出库：" + sourceOrderNo);
        }
        String orderNo = str(pick(order, "order_no"));
        // 一单一出库：重复出库保护
        List<Map<String, Object>> exists = jdbcTemplate.queryForList(
                "SELECT outbound_no FROM sales_outbound WHERE source_order = ?", orderNo);
        if (!exists.isEmpty()) {
            throw new IllegalArgumentException("订单 " + orderNo + " 已生成出库单 " + str(pick(exists.get(0), "outbound_no")));
        }

        String customer = str(pick(order, "customer"));
        String wh = (warehouse == null || warehouse.isBlank()) ? str(pick(order, "warehouse")) : warehouse;
        // 业务员/片区/线路/司机：从 base_customer 反查（与 create 同口径）
        String salesman = str(pick(order, "salesman"));
        String salesmanCode = str(pick(order, "salesman_code"));
        if (salesman.isBlank() && !salesmanCode.isBlank()) salesman = resolveSalesmanName(salesmanCode);
        String deliveryType = normalizeDeliveryType(pick(order, "delivery_type"));
        String territory = "", routeLine = "", driver = "";
        String customerCode = str(pick(order, "customer_code"));
        if (!customerCode.isBlank()) {
            List<Map<String, Object>> cust = jdbcTemplate.queryForList(
                    "SELECT salesman AS s, territory AS t, route_line AS r FROM base_customer WHERE customer_code = ? LIMIT 1",
                    customerCode);
            if (!cust.isEmpty()) {
                if (salesman.isBlank()) salesman = str(pick(cust.get(0), "s"));
                territory = str(pick(cust.get(0), "t"));
                routeLine = str(pick(cust.get(0), "r"));
            }
        }
        if (salesmanCode.isBlank()) salesmanCode = resolveSalesmanCode(salesman);
        if (driver.isBlank() && !routeLine.isBlank()) {
            List<String> ld = jdbcTemplate.queryForList(
                    "SELECT driver FROM base_route_line WHERE route_line_name = ? OR route_line_code = ? LIMIT 1",
                    String.class, routeLine, routeLine);
            if (!ld.isEmpty()) driver = str(ld.get(0));
        }

        // 从订单明细取单价/商品名/单位
        Map<String, Map<String, Object>> orderDetailByGoods = new HashMap<>();
        for (Map<String, Object> od : jdbcTemplate.queryForList(
                "SELECT goods_code, goods_name, unit_name, qty, base_qty, convert_qty, price "
                        + "FROM sales_order_detail WHERE order_id = ?",
                str(pick(order, "order_id")))) {
            orderDetailByGoods.put(str(pick(od, "goods_code")), od);
        }
        // 反查 base_goods 补规格/条码/小单位
        java.util.Set<String> codes = new java.util.HashSet<>();
        for (Map<String, Object> line : lines) codes.add(str(line.get("goodsCode")));
        Map<String, Map<String, Object>> goodsInfo = new HashMap<>();
        if (!codes.isEmpty()) {
            String inClause = String.join(",", java.util.Collections.nCopies(codes.size(), "?"));
            for (Map<String, Object> g : jdbcTemplate.queryForList(
                    "SELECT goods_code, spec, barcode, base_unit, unit_config FROM base_goods WHERE goods_code IN (" + inClause + ")",
                    codes.toArray())) {
                goodsInfo.put(str(pick(g, "goods_code")), g);
            }
        }

        BigDecimal totalQty = BigDecimal.ZERO, totalAmount = BigDecimal.ZERO, totalCost = BigDecimal.ZERO;
        List<Map<String, Object>> normalized = new ArrayList<>();
        for (Map<String, Object> line : lines) {
            String code = str(line.get("goodsCode"));
            BigDecimal baseQty = toBd(line.get("qty"));
            if (baseQty.signum() <= 0) continue;
            Map<String, Object> od = orderDetailByGoods.getOrDefault(code, Map.of());
            BigDecimal convert = orderConvertQty(od);
            BigDecimal q = baseQty.divide(convert, 4, RoundingMode.HALF_UP);
            BigDecimal p = toBd(pick(od, "price"));
            // WMS 传入基本单位实拣量；金额按原销售单位单价折算，成本直接按基本单位计算。
            BigDecimal a = baseQty.multiply(p).divide(convert, 2, RoundingMode.HALF_UP);
            BigDecimal cp = inventoryCostService.getCurrentCostPrice(code, wh);
            if (cp == null) cp = BigDecimal.ZERO;
            BigDecimal ca = baseQty.multiply(cp).setScale(2, RoundingMode.HALF_UP);
            String batchNo = str(line.get("batchNo"));
            totalQty = totalQty.add(q);
            totalAmount = totalAmount.add(a);
            totalCost = totalCost.add(ca);

            Map<String, Object> g = goodsInfo.get(code);
            String spec = g != null ? str(pick(g, "spec")) : "";
            String barcode = g != null ? str(pick(g, "barcode")) : "";
            String smallUnit = g != null ? str(pick(g, "base_unit")) : str(pick(od, "unit_name"));
            Map<String, Object> n = new HashMap<>();
            n.put("code", code);
            n.put("goodsName", str(pick(od, "goods_name")));
            n.put("unitName", str(pick(od, "unit_name")));
            n.put("qty", q); n.put("price", p); n.put("amount", a);
            n.put("costPrice", cp); n.put("costAmount", ca); n.put("batchNo", batchNo);
            n.put("spec", spec); n.put("barcode", barcode);
            n.put("smallUnit", smallUnit); n.put("smallQty", baseQty);
            normalized.add(n);
        }
        if (normalized.isEmpty()) throw new IllegalArgumentException("WMS 出库明细为空");

        String id = "SOU" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
        String no = billNoGen.nextNo(com.erp.common.util.BillNoGenerator.BillType.SALES_OUTBOUND, "sales_outbound", "outbound_no");
        // 业务日结守卫【回填】：WMS 桥接调用绕过 HTTP 拦截器，必须在服务层守住，且位于任何写库（含后续 auditOutbound 扣库存）之前
        dayCloseGuard.assertWritable(LocalDate.now(), "销售出库单(WMS)", no);
        try {
            jdbcTemplate.update("""
                    INSERT INTO sales_outbound (outbound_id, outbound_no, source_order, customer, warehouse,
                        bill_date, qty, amount, cost_amount, status, stock_updated, receipt_generated,
                        salesman, salesman_code, delivery_type, territory, route_line, driver, remark)
                    VALUES (?, ?, ?, ?, ?, CURRENT_DATE, ?, ?, ?, 'PENDING', FALSE, FALSE, ?, ?, ?, ?, ?, ?, ?)
                    """, id, no, orderNo, customer, wh, totalQty, totalAmount, totalCost,
                    salesman, salesmanCode, deliveryType, territory, routeLine, emptyToNull(driver),
                    "WMS波次自动出库");
        } catch (org.springframework.dao.DuplicateKeyException dup) {
            // 并发/重放复核：另一事务已为该订单建了出库单（uk_sales_outbound_source_order）。
            // 回查已存在的出库单：若已审核则幂等返回其发货单号，否则报错让用户重试，绝不重复扣账。
            List<Map<String, Object>> existing = jdbcTemplate.queryForList(
                    "SELECT outbound_id, outbound_no, status FROM sales_outbound WHERE source_order = ?", orderNo);
            if (!existing.isEmpty() && "APPROVED".equals(str(pick(existing.get(0), "status")))) {
                String existNo = str(pick(existing.get(0), "outbound_no"));
                String receiptNo = jdbcTemplate.queryForObject(
                        "SELECT receipt_no FROM sales_receipt WHERE source_outbound_no = ? ORDER BY create_time DESC LIMIT 1",
                        String.class, existNo);
                log("sales.outbound", "WMS_IDEMPOTENT", existNo, "并发/重放复核命中已审核出库单，幂等返回");
                return receiptNo == null ? "" : receiptNo;
            }
            throw new IllegalArgumentException("订单 " + orderNo + " 的出库单正在生成中，请稍后重试");
        }

        // 注意：不在此调用 lockBatch —— 批次锁已在波次下放时由 WMS 预占，auditOutbound 会先释放再扣。
        for (Map<String, Object> n : normalized) {
            String detailId = "SOUD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO sales_outbound_detail (detail_id, outbound_id, goods_code, goods_name,
                        warehouse, unit_name, qty, batch_no, price, amount, cost_price, cost_amount,
                        spec, barcode, production_date, small_unit_name, small_unit_qty, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, 'WMS')
                    """,
                    detailId, id, str(n.get("code")), str(n.get("goodsName")), wh, str(n.get("unitName")),
                    n.get("qty"), str(n.get("batchNo")), n.get("price"), n.get("amount"),
                    n.get("costPrice"), n.get("costAmount"), str(n.get("spec")), str(n.get("barcode")),
                    str(n.get("smallUnit")), n.get("smallQty"));
        }

        log("sales.outbound", "WMS_CREATE", no, "WMS波次生成出库单（来源订单：" + orderNo + "）");
        return auditOutbound(id, logDetail == null || logDetail.isBlank()
                ? "WMS波次完成自动出库审核" : logDetail);
    }

    // ============ 工具方法 ============

    private void log(String moduleCode, String action, String bizNo, String detail) {
        // PRD-31 操作日志统一走 OperationLogService（真实操作人/IP/耗时/中文名/单据时间线）
        opLog.log(moduleCode, action, com.erp.system.KeyFields.BIZ_SALES_OUTBOUND, null, bizNo, detail);
    }

    private String resolveSalesmanCode(String salesman) {
        if (salesman == null || salesman.isBlank()) return null;
        List<String> codes = jdbcTemplate.queryForList(
                "SELECT employee_code FROM base_employee WHERE employee_name = ?", String.class, salesman);
        if (codes.size() != 1) {
            throw new IllegalArgumentException(codes.isEmpty()
                    ? "业务员未匹配人员档案，请先核对来源订单"
                    : "业务员姓名在人员档案中不唯一，请先按工号核对人员档案");
        }
        return codes.get(0);
    }

    private String resolveSalesmanName(String salesmanCode) {
        if (salesmanCode == null || salesmanCode.isBlank()) return null;
        List<String> names = jdbcTemplate.queryForList(
                "SELECT employee_name FROM base_employee WHERE employee_code = ?", String.class, salesmanCode);
        if (names.size() != 1) {
            throw new IllegalArgumentException("业务员编号未唯一匹配人员档案，请先核对来源订单");
        }
        return names.get(0);
    }

    private static String normalizeDeliveryType(Object value) {
        String deliveryType = strOrDefault(value, "DELIVERY").trim().toUpperCase(Locale.ROOT);
        if (!"DELIVERY".equals(deliveryType) && !"SELF_PICKUP".equals(deliveryType)) {
            throw new IllegalArgumentException("配送方式仅支持 DELIVERY 或 SELF_PICKUP");
        }
        return deliveryType;
    }

    private static String str(Object o) { return o == null ? "" : String.valueOf(o); }
    private static String strOrDefault(Object o, String dft) {
        if (o == null) return dft;
        String s = String.valueOf(o);
        return s.isBlank() ? dft : s;
    }
    private static String emptyToNull(String s) { return (s == null || s.isBlank()) ? null : s; }
    private static BigDecimal toBd(Object o) {
        if (o == null) return BigDecimal.ZERO;
        if (o instanceof Number n) return new BigDecimal(n.toString());
        try { return new BigDecimal(String.valueOf(o)); } catch (Exception e) { return BigDecimal.ZERO; }
    }
    private static LocalDate parseDate(Object o, LocalDate dft) {
        if (o == null) return dft;
        if (o instanceof LocalDate ld) return ld;
        if (o instanceof java.sql.Date sd) return sd.toLocalDate();
        if (o instanceof java.util.Date d) return new java.sql.Date(d.getTime()).toLocalDate();
        String s = String.valueOf(o).trim();
        if (s.isEmpty()) return dft;
        try { return LocalDate.parse(s.length() >= 10 ? s.substring(0, 10) : s); }
        catch (Exception e) { return dft; }
    }
    private static Object pick(Map<String, Object> row, String key) {
        Object v = row.get(key);
        if (v != null) return v;
        return row.get(key.toUpperCase(Locale.ROOT));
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

    public record AuditRequest(@NotBlank String bizId, String remark,
                               String approverAccount, String approverPassword) {}
}
