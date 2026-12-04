package com.erp.sales;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.RequirePerm;
import com.erp.finance.dayclose.BizDayCloseGuard;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.*;

/**
 * 销售订单与采购订单：V1.0 落地骨架（保存 + 分页查询 + 明细查询）。
 * <p>单据编号：{@code SO/PO + yyyyMMdd + 4 位当日流水}
 */
@RestController
public class OrderController {

    private final JdbcTemplate jdbcTemplate;
    private final com.erp.common.util.BillNoGenerator billNoGen;
    private final com.erp.inventory.service.InventoryCostService inventoryCostService;
    private final com.erp.wms.WmsInboundService wmsInboundService;
    private final com.erp.system.OperationLogService opLog;
    private final com.erp.common.security.datascope.DataScopeService dataScope;
    private final com.erp.common.security.FieldMasker fieldMasker;
    private final BizDayCloseGuard dayCloseGuard;
    private final com.erp.base.GoodsImportSupport goodsImportSupport;
    private final SalesOrderCreateService salesOrderCreateService;
    private final SalesOrderUpdateService salesOrderUpdateService;
    private final com.erp.sales.app.SalesAppNotificationService salesAppNotifications;

    public OrderController(JdbcTemplate jdbcTemplate,
                           com.erp.common.util.BillNoGenerator billNoGen,
                           com.erp.inventory.service.InventoryCostService inventoryCostService,
                           com.erp.wms.WmsInboundService wmsInboundService,
                           com.erp.system.OperationLogService opLog,
                           com.erp.common.security.datascope.DataScopeService dataScope,
                           com.erp.common.security.FieldMasker fieldMasker,
                           BizDayCloseGuard dayCloseGuard,
                           com.erp.base.GoodsImportSupport goodsImportSupport,
                           SalesOrderCreateService salesOrderCreateService,
                           SalesOrderUpdateService salesOrderUpdateService,
                           com.erp.sales.app.SalesAppNotificationService salesAppNotifications) {
        this.jdbcTemplate = jdbcTemplate;
        this.billNoGen = billNoGen;
        this.inventoryCostService = inventoryCostService;
        this.wmsInboundService = wmsInboundService;
        this.opLog = opLog;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
        this.dayCloseGuard = dayCloseGuard;
        this.goodsImportSupport = goodsImportSupport;
        this.salesOrderCreateService = salesOrderCreateService;
        this.salesOrderUpdateService = salesOrderUpdateService;
        this.salesAppNotifications = salesAppNotifications;
    }

    /** 商品类型采销准入：订单保存（创建/编辑）时统一拦截，首个违规商品抛中文异常。 */
    private void assertGoodsAllowed(List<Map<String, Object>> details, com.erp.base.GoodsImportSupport.Scene scene) {
        goodsImportSupport.assertBizAllowed(
                details.stream().map(d -> str(d.get("goodsCode"))).filter(s -> !s.isBlank()).distinct().toList(),
                scene);
    }

    /** 建档人：当前登录用户姓名（数据范围 OWNER/DEFAULT DENY 依赖），无登录上下文回落系统管理员。 */
    private static String currentCreator() {
        var p = com.erp.common.security.CurrentUser.get();
        if (p != null && p.displayName() != null && !p.displayName().isBlank()) return p.displayName();
        return "系统管理员";
    }

    // ============ 销售订单 ============

    /** 销售订单列表/详情共用数据范围目标：仓库/客户/业务员/建档人 + 商品分类/品牌按明细行。 */
    private com.erp.common.security.datascope.DataScopeService.ScopeTarget salesOrderScopeTarget() {
        return dataScope.target()
                .warehouse("so.warehouse").customer("so.customer").salesman("so.salesman", "so.salesman_code")
                .creator("so.creator_name")
                .goodsLines("so.order_id", "sales_order_detail", "order_id");
    }

    /** 采购订单列表/详情共用数据范围目标：仓库/供应商/采购员(buyer 复用业务员维度)/建档人 + 商品明细行。 */
    private com.erp.common.security.datascope.DataScopeService.ScopeTarget purchaseOrderScopeTarget() {
        return dataScope.target()
                .warehouse("po.warehouse").supplier("po.supplier_name").salesman("po.buyer")
                .creator("po.creator_name")
                .goodsLines("po.order_id", "purchase_order_detail", "order_id");
    }

    @RequirePerm(value = "sales.order.add", name = "新增")
    @PostMapping("/sales/order/create")
    @Transactional
    public ApiResponse<Map<String, Object>> createSales(@RequestBody Map<String, Object> req) {
        SalesOrderCreateService.CreateResult result = salesOrderCreateService.create(req);
        return result.success() ? ApiResponse.ok(result.toMap()) : ApiResponse.fail("400", result.error());
    }

    @RequirePerm(value = "sales.order.view", name = "查看")
    @PostMapping("/sales/order/page")
    public ApiResponse<PageResult<Map<String, Object>>> salesPage(@RequestBody PageRequest request) {
        // 走 snake_case AS snake_case，让 camelize 正确转成驼峰
        // outbound_count / outbound_audited_count：供前端收敛行内按钮
        //   已生成出库单 → 不显示【生成出库单】；已有已审核出库单（已出库）→ 不显示【反审核】
        // 数据范围（PRD-28 §5.3）：仓库/客户/业务员/建档人 + 商品分类/品牌按明细行过滤
        var scope = salesOrderScopeTarget().build();
        List<Object> whereArgs = new ArrayList<>();
        StringBuilder scopeSql = new StringBuilder();
        scope.appendTo(scopeSql, whereArgs);
        // SELECT 列里的可见行金额子查询参数必须排在 WHERE 参数前（JDBC 按出现顺序绑定）
        List<Object> selectArgs = new ArrayList<>();
        StringBuilder q = new StringBuilder("""
                SELECT so.order_id, so.order_no, so.customer, so.customer_code,
                       so.salesman, so.salesman_code, so.delivery_type, so.warehouse, so.bill_date, so.expected_delivery_date,
                       so.price_group_code, so.amount, so.paid_amount, so.unpaid_amount,
                       so.outbound_status, so.outbound_amount,
                       so.credit_check, so.stock_check,
                       so.status, so.creator_name, so.create_time, so.audit_time, so.audit_user, so.remark,
                       (SELECT COUNT(*) FROM sales_outbound o WHERE o.source_order = so.order_no)
                           AS outbound_count,
                       (SELECT COUNT(*) FROM sales_outbound o WHERE o.source_order = so.order_no AND o.status = 'APPROVED')
                           AS outbound_audited_count
                """);
        // 商品范围受限时，主单金额按可见明细行汇总（方案 §5.3.1）
        if (scope.isGoodsRestricted()) {
            q.append(", (SELECT COALESCE(SUM(d.amount),0) FROM sales_order_detail d WHERE d.order_id = so.order_id AND ");
            List<Object> goodsArgs = new ArrayList<>();
            scope.appendGoodsCodeCondition("d.goods_code", q, goodsArgs);
            q.append(") AS scoped_amount");
            selectArgs.addAll(goodsArgs);
        }
        q.append(" FROM sales_order so WHERE 1=1").append(scopeSql)
                .append(" ORDER BY so.create_time DESC, so.order_no DESC");
        List<Object> queryArgs = new ArrayList<>(selectArgs);
        queryArgs.addAll(whereArgs);
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(q.toString(), queryArgs.toArray());
        List<Map<String, Object>> mapped = new ArrayList<>();
        for (Map<String, Object> r : rows) {
            Map<String, Object> row = camelize(r);
            if (scope.isGoodsRestricted() && row.get("scopedAmount") != null) {
                row.put("amount", row.get("scopedAmount"));
            }
            row.remove("scopedAmount");
            String st = String.valueOf(row.getOrDefault("status", ""));
            row.put("statusText", switch (st) {
                case "PENDING" -> "待审核";
                case "AUDITED", "APPROVED" -> "已审核";
                case "CLOSED" -> "已关闭";
                case "CANCELLED" -> "已作废";
                default -> st;
            });
            // 前端 EXACT_TITLE_MAP 期望的兼容字段
            row.put("customerName", row.get("customer"));   // sales_order.customer 存的是名称
            row.put("createdAt", row.get("createTime"));
            Object creator = row.getOrDefault("creatorName", "");
            Object createdAt = row.getOrDefault("createTime", "");
            row.put("creatorInfo", (creator == null ? "" : creator) + " " + (createdAt == null ? "" : createdAt));
            mapped.add(row);
        }
        fieldMasker.mask(mapped, com.erp.common.security.MaskProfiles.SALES_BILL);
        return ApiResponse.ok(PageResult.of(mapped, request));
    }

    @RequirePerm(value = "sales.order.view", name = "查看")
    @GetMapping("/sales/order/detail")
    public ApiResponse<Map<String, Object>> salesDetail(
            @RequestParam(required = false) String orderId,
            @RequestParam(required = false) String id) {
        String key = orderId != null && !orderId.isBlank() ? orderId : id;
        if (key == null || key.isBlank()) return ApiResponse.fail("400", "缺少 orderId / id");
        // 同时匹配 order_id / order_no，让前端可以传单号
        List<Map<String, Object>> heads = jdbcTemplate.queryForList("""
                SELECT * FROM sales_order WHERE order_id = ? OR order_no = ?
                """, key, key);
        if (heads.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        Map<String, Object> head = camelize(heads.get(0));
        String realOrderId = String.valueOf(head.get("orderId"));
        // 数据范围行级校验：无权查看时与「不存在」同样回 404，不泄露单据存在性（PRD-28 §5.3）
        var scope = salesOrderScopeTarget().build();
        StringBuilder cntSql = new StringBuilder("SELECT COUNT(*) FROM sales_order so WHERE so.order_id = ?");
        List<Object> cntArgs = new ArrayList<>();
        cntArgs.add(realOrderId);
        scope.appendTo(cntSql, cntArgs);
        Integer inScope = jdbcTemplate.queryForObject(cntSql.toString(), Integer.class, cntArgs.toArray());
        if (inScope == null || inScope == 0) return ApiResponse.fail("404", "订单不存在或无权查看");
        // 商品分类/品牌受限时，明细行只回可见商品（单据头金额另由字段权限脱敏）
        StringBuilder dSql = new StringBuilder("SELECT * FROM sales_order_detail WHERE order_id = ?");
        List<Object> dArgs = new ArrayList<>();
        dArgs.add(realOrderId);
        if (scope.isGoodsRestricted()) {
            dSql.append(" AND ");
            scope.appendGoodsCodeCondition("goods_code", dSql, dArgs);
        }
        dSql.append(" ORDER BY detail_id");
        List<Map<String, Object>> details = jdbcTemplate.queryForList(dSql.toString(), dArgs.toArray());
        head.put("details", details.stream().map(OrderController::camelize).toList());
        fieldMasker.mask(head, com.erp.common.security.MaskProfiles.SALES_BILL);
        // 查看单据详情留痕（受 OP_LOG_ENABLE_DETAIL_VIEW 开关控制；销售订单非敏感模块）
        opLog.logView(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.KeyFields.BIZ_SALES_ORDER,
                realOrderId, str(head.get("orderNo")), false);
        return ApiResponse.ok(head);
    }

    /**
     * 销售订单编辑（仅 PENDING 允许），全量替换明细。
     * <p>状态机、库存口径（可用 + 本单已占用）、低价授权、日结守卫与操作日志统一在
     * {@link SalesOrderUpdateService}（PC 与 APP 同一套规则），这里只做委托与应答包装。
     */
    @RequirePerm(value = "sales.order.edit", name = "修改")
    @PostMapping("/sales/order/update")
    @Transactional
    public ApiResponse<Map<String, Object>> updateSales(@RequestBody Map<String, Object> req) {
        SalesOrderUpdateService.UpdateResult result = salesOrderUpdateService.update(
                SalesOrderUpdateService.UpdateCommand.pc(req), null);
        return result.success() ? ApiResponse.ok(result.toMap()) : ApiResponse.fail(result.errorCode(), result.error());
    }

    /**
     * 销售订单审核：PENDING → APPROVED，写审核时间，outbound_status='待出库'。
     *
     * <p><b>不再锁定库存</b> —— 库存在订单创建时就已经占用（{@code createSales} → {@code lockStock}），
     * 审核只是状态流转，重复锁定会把同一批货占用两次。
     *
     * <p>同理也不能再拿「可用库存 ≥ 本单数量」校验：本单的量已在 {@code locked_qty} 里，
     * 可用库存已被自己扣掉，这么比必然自己挡自己。这里改为兜底校验
     * <b>实物库存 ≥ 本单数量</b>——实物可能被盘亏、其他出库、调拨抽走，那种情况必须拦。
     */
    @RequirePerm(value = "sales.order.audit", name = "审核")
    @PostMapping("/sales/order/audit")
    @Transactional
    public ApiResponse<Map<String, Object>> auditSales(@RequestBody Map<String, Object> req) {
        String orderId = str(req.get("orderId"));
        if (orderId.isBlank()) orderId = str(req.get("bizId"));
        if (orderId.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, warehouse, status FROM sales_order WHERE order_id = ? OR order_no = ?",
                orderId, orderId);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if (!"PENDING".equals(status)) return ApiResponse.fail("400", "只有待审核订单可审核，当前状态：" + status);
        String realOrderId = str(pickCS(rows.get(0), "order_id"));
        String orderNo = str(pickCS(rows.get(0), "order_no"));
        String warehouse = str(pickCS(rows.get(0), "warehouse"));

        Map<String, BigDecimal> need = needOfOrder(realOrderId);
        String shortage = checkPhysicalByNeed(warehouse, need, goodsNamesOfOrder(realOrderId));
        if (shortage != null) return ApiResponse.fail("400", shortage);
        // 超信用红线：本单审核后客户应收未收将超过信用额度时，需「超信用授权」（PRD-28 卡片6）
        requireOverCreditApproval(realOrderId, orderNo, req);

        // 业务日结（PRD-33）：审核即生效，生效日为当天，落库前先过封单守卫
        dayCloseGuard.assertWritable(LocalDate.now(), "销售订单", orderNo);
        int audited = jdbcTemplate.update("""
                UPDATE sales_order
                SET status = 'APPROVED', audit_time = CURRENT_TIMESTAMP, audit_user = ?,
                    outbound_status = '待出库', stock_check = '通过', bill_date = CURRENT_DATE
                WHERE order_id = ? AND status = 'PENDING'
                """, "系统管理员", realOrderId);
        if (audited != 1) return ApiResponse.fail("400", "订单状态已变化，请刷新后重试");
        opLog.logUpdate(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.AUDIT,
                com.erp.system.KeyFields.BIZ_SALES_ORDER, realOrderId, orderNo,
                Map.of("status", "待审核"), Map.of("status", "已审核"), null, null);
        notifyOrderApproved(realOrderId, orderNo);
        Map<String, Object> out = new HashMap<>();
        out.put("orderId", realOrderId);
        out.put("orderNo", orderNo);
        out.put("status", "APPROVED");
        out.put("effect", warehouse.isBlank()
                ? "已审核（未指定仓库，未占用库存）"
                : "已审核，库存自创建时起持续占用");
        out.put("success", true);
        return ApiResponse.ok(out);
    }

    /**
     * 销售订单反审核：APPROVED → PENDING。
     * <p>已生成的销售出库单若全部还是 PENDING（未审核、未动实物库存、未生成发货单），
     * 则连带删除后放行；只要有一张已审核，就拒绝反审核。
     *
     * <p><b>订单占用的库存不释放</b> —— 库存从创建就占用，反审核只是回到待审核，
     * 单子还在、还要出货，占用必须延续到出库或关闭。
     * 被删掉的出库单占用的是<b>批次库存</b>，那一层要跟着单子一起释放。
     */
    @RequirePerm(value = "sales.order.unaudit", name = "反审核")
    @PostMapping("/sales/order/reverse-audit")
    @Transactional
    public ApiResponse<Map<String, Object>> reverseAuditSales(@RequestBody Map<String, Object> req) {
        String orderId = str(req.get("orderId"));
        if (orderId.isBlank()) orderId = str(req.get("bizId"));
        if (orderId.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, warehouse, status FROM sales_order WHERE order_id = ? OR order_no = ?",
                orderId, orderId);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if (!"APPROVED".equals(status)) return ApiResponse.fail("400", "只有已审核订单可反审核");
        String realOrderId = str(pickCS(rows.get(0), "order_id"));
        String orderNo = str(pickCS(rows.get(0), "order_no"));

        // 业务日结（PRD-33）：反审核使已生效单据失效，按单据日期判封单；本方法仅对已审核单放行，无需再判状态
        dayCloseGuard.assertBillWritable("sales_order", "bill_date", "order_id", realOrderId, "销售订单");
        // ① 已审核的出库单一律拦截：实物库存已扣减、发货单已生成，不能靠删单回退
        List<Map<String, Object>> outbounds = jdbcTemplate.queryForList(
                "SELECT outbound_id, outbound_no, status FROM sales_outbound WHERE source_order = ?", orderNo);
        List<String> blocked = new ArrayList<>();
        for (Map<String, Object> o : outbounds) {
            if (!"PENDING".equals(str(pickCS(o, "status")))) {
                blocked.add(str(pickCS(o, "outbound_no")) + "(" + str(pickCS(o, "status")) + ")");
            }
        }
        if (!blocked.isEmpty()) {
            return ApiResponse.fail("400", "出库单 " + String.join("、", blocked) + " 已审核，无法反审核；请先处理出库单");
        }
        // ② 防御性检查：PENDING 出库单理论上不会有发货单，被引用则不删
        for (Map<String, Object> o : outbounds) {
            String no = str(pickCS(o, "outbound_no"));
            Integer refCnt = jdbcTemplate.queryForObject(
                    "SELECT COUNT(*) FROM sales_receipt WHERE source_outbound_no = ?", Integer.class, no);
            if (refCnt != null && refCnt > 0) {
                return ApiResponse.fail("400", "出库单 " + no + " 已被发货单引用，无法反审核");
            }
        }
        // ③ 释放批次锁定 + 删除未审核出库单（明细 → 主表）
        List<String> deleted = new ArrayList<>();
        for (Map<String, Object> o : outbounds) {
            String oid = str(pickCS(o, "outbound_id"));
            releaseBatchLocksOfOutbound(oid);
            jdbcTemplate.update("DELETE FROM sales_outbound_detail WHERE outbound_id = ?", oid);
            jdbcTemplate.update("DELETE FROM sales_outbound WHERE outbound_id = ?", oid);
            deleted.add(str(pickCS(o, "outbound_no")));
        }
        // ④ 回退订单状态。stock_check 保持「通过」：库存仍被本单占用，不是没校验过
        jdbcTemplate.update("""
                UPDATE sales_order
                SET status = 'PENDING', audit_time = NULL, audit_user = NULL,
                    outbound_status = NULL, outbound_amount = 0
                WHERE order_id = ?
                """, realOrderId);
        // ⑤ 写操作日志（状态流转 + 出库单处理说明）
        Map<String, Object> raBefore = new LinkedHashMap<>();
        raBefore.put("status", "已审核");
        raBefore.put("outbound_status", "待出库");
        Map<String, Object> raAfter = new LinkedHashMap<>();
        raAfter.put("status", "待审核");
        raAfter.put("outbound_status", "");
        opLog.logUpdate(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.UN_AUDIT,
                com.erp.system.KeyFields.BIZ_SALES_ORDER, realOrderId, orderNo, raBefore, raAfter, null, null);
        if (!deleted.isEmpty()) {
            opLog.log(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.DELETE,
                    com.erp.system.KeyFields.BIZ_SALES_ORDER, null, orderNo,
                    "反审核连带删除未审核出库单 " + String.join("、", deleted));
        }

        Map<String, Object> out = new HashMap<>();
        out.put("orderId", realOrderId);
        out.put("orderNo", orderNo);
        out.put("status", "PENDING");
        out.put("deletedOutbounds", deleted);
        out.put("effect", deleted.isEmpty()
                ? "已反审核，订单仍占用库存"
                : "已反审核，删除未审核出库单 " + String.join("、", deleted)
                        + " 并释放其批次锁定；订单仍占用库存");
        out.put("success", true);
        return ApiResponse.ok(out);
    }

    /**
     * 销售订单关闭：APPROVED/PENDING → CLOSED，释放尚未出库部分的锁定库存。
     * <p>统一在 {@link SalesOrderUpdateService}；较原逻辑补强：已有出库单/发货单的订单
     * 不允许关闭（履约已启动，不能靠关单悬空出库单），PC 与 APP 同口径。
     */
    @RequirePerm(value = "sales.order.close", name = "关闭")
    @PostMapping("/sales/order/close")
    @Transactional
    public ApiResponse<Map<String, Object>> closeSales(@RequestBody Map<String, Object> req) {
        String orderId = str(req.get("orderId"));
        if (orderId.isBlank()) orderId = str(req.get("bizId"));
        SalesOrderUpdateService.CloseResult result = salesOrderUpdateService.close(orderId, null);
        return result.success() ? ApiResponse.ok(result.toMap()) : ApiResponse.fail(result.errorCode(), result.error());
    }

    /** 销售订单删除：仅 PENDING 可删；删除前释放本单占用的库存。 */
    @RequirePerm(value = "sales.order.delete", name = "删除")
    @PostMapping("/sales/order/delete")
    @Transactional
    public ApiResponse<Map<String, Object>> deleteSales(@RequestBody Map<String, Object> req) {
        String orderId = str(req.get("orderId"));
        if (orderId.isBlank()) orderId = str(req.get("bizId"));
        if (orderId.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_no, warehouse, status FROM sales_order WHERE order_id = ?", orderId);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if (!"PENDING".equals(status)) return ApiResponse.fail("400", "只有待审核订单可删除");
        String orderNo = str(pickCS(rows.get(0), "order_no"));
        String warehouse = str(pickCS(rows.get(0), "warehouse"));
        // 创建即占用，删除必须把占用还回去
        releaseLocks(warehouse, remainingLockOf(orderId, orderNo));
        jdbcTemplate.update("DELETE FROM sales_order_detail WHERE order_id = ?", orderId);
        jdbcTemplate.update("DELETE FROM sales_order WHERE order_id = ?", orderId);
        opLog.log(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.DELETE,
                com.erp.system.KeyFields.BIZ_SALES_ORDER, orderId, orderNo, "删除销售订单，已释放本单占用的库存");
        return ApiResponse.ok(Map.of("orderId", orderId, "effect", "订单已删除，库存占用已释放", "success", true));
    }

    /**
     * 销售快速开单 = 创建订单 + 立即审核。
     * 走 JdbcTemplate 复用 createSales / auditSales 逻辑，避免依赖已删除的老 SalesController helper。
     * <p>库存已由 {@code createSales} 占用，这里<b>不再重复锁定</b>。
     */
    @RequirePerm(value = "sales.quick.add", name = "快速开单")
    @PostMapping("/sales/quick-order/create-and-audit")
    @Transactional
    public ApiResponse<Map<String, Object>> quickOrderCreateAndAudit(@RequestBody Map<String, Object> req) {
        var createResult = createSales(req);
        // createSales 可能因库存不足返回 fail（data 为 null），必须先判成败再取值
        if (!"0".equals(createResult.code()) || createResult.data() == null) return createResult;
        Map<String, Object> data = createResult.data();
        String orderId = String.valueOf(data.get("orderId"));
        String warehouse = str(req.get("warehouseId"));
        // 快速开单同样受超信用红线约束（低价红线已在 createSales 内校验，授权字段随 req 透传）
        requireOverCreditApproval(orderId, String.valueOf(data.get("orderNo")), req);
        // 业务日结（PRD-33）：创建即审核，审核生效日为当天，落库前过封单守卫
        dayCloseGuard.assertWritable(LocalDate.now(), "销售订单", String.valueOf(data.get("orderNo")));
        // 内联审核，避免 Spring 代理自调用绕过事务；审核日覆盖单据日期
        int audited = jdbcTemplate.update("""
                UPDATE sales_order
                SET status = 'APPROVED', audit_time = CURRENT_TIMESTAMP, audit_user = ?,
                    outbound_status = '待出库', stock_check = '通过', bill_date = CURRENT_DATE
                WHERE order_id = ? AND status = 'PENDING'
                """, "系统管理员（快速开单）", orderId);
        if (audited != 1) return ApiResponse.fail("400", "订单状态已变化，请刷新后重试");
        opLog.logUpdate(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.AUDIT,
                com.erp.system.KeyFields.BIZ_SALES_ORDER, orderId, String.valueOf(data.get("orderNo")),
                Map.of("status", "待审核"), Map.of("status", "已审核"), null, null);
        notifyOrderApproved(orderId, String.valueOf(data.get("orderNo")));
        Map<String, Object> out = new HashMap<>();
        out.put("orderNo", data.get("orderNo"));
        out.put("orderId", orderId);
        out.put("status", "APPROVED");
        out.put("amount", data.get("amount"));
        out.put("effect", warehouse.isBlank() ? "快速开单已审核（未指定仓库，未占用库存）" : "快速开单已审核并占用库存");
        return ApiResponse.ok(out);
    }

    /** 审核提交后通知订单所属业务员；无有效员工档案时不影响订单审核。 */
    private void notifyOrderApproved(String orderId, String orderNo) {
        List<String> employeeIds = jdbcTemplate.queryForList("""
                SELECT e.employee_id
                FROM sales_order so
                JOIN base_employee e ON e.employee_code = so.salesman_code AND e.status = 'NORMAL'
                WHERE so.order_id = ?
                """, String.class, orderId);
        if (employeeIds.isEmpty()) return;
        salesAppNotifications.notifyAfterCommit(employeeIds.get(0), "ORDER", "订单审核通过",
                "订单 " + orderNo + " 已审核通过", "ORDER", orderId);
    }

    // ============ 销售订单 · 审批红线（PRD-28 卡片6）============
    // 低价红线统一在 SalesOrderUpdateService/SalesOrderCreateService（PC 与 APP 共用），
    // 控制器只保留审核阶段的超信用红线。

    /**
     * 超信用红线：审核时按客户汇总当前应收未收（{@code fin_ar.unreceived_amount}，
     * 红冲/拒收为负数自然轧差）再加本单未收金额，超过客户信用额度
     * {@code base_customer.credit_limit}（为空或 ≤0 表示不做授信管控）即需「超信用授权」。
     * 订单审核本身不生成应收，故本单未收金额必须计入审核后的额度占用。
     */
    private void requireOverCreditApproval(String orderId, String orderNo, Map<String, Object> req) {
        salesOrderCreateService.requireOverCreditApprovalForOrder(orderId, orderNo, req);
    }

    // ============ 销售订单 · 库存校验与锁定辅助 ============

    // 前端提交明细的可用库存校验（checkStockOfPayload / checkStockByNeed / needOfPayload /
    // goodsNamesOfPayload / checkStockAllowingOwnLock / lockOrderNeed）已随改单逻辑迁入
    // SalesOrderUpdateService（PC 与 APP 共用），这里只保留审核/删除/反审核仍需要的辅助。

    /** 订单明细按商品汇总数量（业务单位）。 */
    private Map<String, BigDecimal> needOfOrder(String realOrderId) {
        Map<String, BigDecimal> need = new LinkedHashMap<>();
        for (Map<String, Object> r : jdbcTemplate.queryForList(
                "SELECT goods_code, qty, base_qty, convert_qty FROM sales_order_detail WHERE order_id = ?", realOrderId)) {
            String code = str(pickCS(r, "goods_code")).trim();
            if (code.isEmpty()) continue;
            need.merge(code, SalesOrderCreateService.baseQty(r), BigDecimal::add);
        }
        return need;
    }

    /**
     * 审核时的兜底校验：{@code 实物库存 ≥ 本单数量}。
     *
     * <p>本单的量在创建时已锁进 {@code locked_qty}，拿可用库存比对必然自己挡自己。
     * 实物库存才是有意义的下限：盘亏、其他出库、调拨都可能把实物抽走，
     * 那种情况下这张单已经出不了货，必须在审核环节就拦住。
     */
    private String checkPhysicalByNeed(String warehouse, Map<String, BigDecimal> need, Map<String, String> names) {
        if (warehouse == null || warehouse.isBlank() || need.isEmpty()) return null;
        for (Map.Entry<String, BigDecimal> e : need.entrySet()) {
            BigDecimal want = e.getValue();
            if (want == null || want.signum() <= 0) continue;
            BigDecimal physical = inventoryCostService.getPhysicalQty(e.getKey(), warehouse);
            if (physical.compareTo(want) < 0) {
                String nm = names == null ? "" : str(names.get(e.getKey()));
                return "商品【" + e.getKey() + (nm.isBlank() ? "" : " " + nm) + "】实物库存不足：本单需 "
                        + plain(want) + "，" + warehouse + " 实物 " + plain(physical) + "，无法审核";
            }
        }
        return null;
    }

    /** 订单明细的商品编号 → 名称，仅用于拼提示文案。 */
    private Map<String, String> goodsNamesOfOrder(String realOrderId) {
        Map<String, String> names = new HashMap<>();
        for (Map<String, Object> r : jdbcTemplate.queryForList(
                "SELECT goods_code, goods_name FROM sales_order_detail WHERE order_id = ?", realOrderId)) {
            names.putIfAbsent(str(pickCS(r, "goods_code")).trim(), str(pickCS(r, "goods_name")));
        }
        return names;
    }

    /**
     * 尚未释放的锁定量 = 订单数量 − 已审核出库单数量（逐商品，负数夹到 0）。
     * <p>已审核出库时 {@code SalesOutboundController.audit} 已释放对应锁定，这里不能重复释放。
     */
    private Map<String, BigDecimal> remainingLockOf(String realOrderId, String orderNo) {
        Map<String, BigDecimal> remaining = needOfOrder(realOrderId);
        for (Map<String, Object> r : jdbcTemplate.queryForList("""
                SELECT d.goods_code AS goods_code,
                       COALESCE(SUM(CASE WHEN COALESCE(d.small_unit_qty, 0) > 0
                                         THEN d.small_unit_qty ELSE d.qty END), 0) AS out_qty
                FROM sales_outbound_detail d
                JOIN sales_outbound o ON o.outbound_id = d.outbound_id
                WHERE o.source_order = ? AND o.status = 'APPROVED'
                GROUP BY d.goods_code
                """, orderNo)) {
            String code = str(pickCS(r, "goods_code")).trim();
            BigDecimal already = toBd(pickCS(r, "out_qty"));
            BigDecimal left = remaining.getOrDefault(code, BigDecimal.ZERO).subtract(already);
            remaining.put(code, left.signum() < 0 ? BigDecimal.ZERO : left);
        }
        return remaining;
    }

    /** 批量释放锁定库存；仓库为空或数量非正时跳过。 */
    private void releaseLocks(String warehouse, Map<String, BigDecimal> qtyByGoods) {
        if (warehouse == null || warehouse.isBlank()) return;
        for (Map.Entry<String, BigDecimal> e : qtyByGoods.entrySet()) {
            if (e.getValue() == null || e.getValue().signum() <= 0) continue;
            inventoryCostService.releaseLock(e.getKey(), warehouse, e.getValue());
        }
    }

    /**
     * 释放一张销售出库单占用的批次库存（订单反审核连带删除出库单时调用）。
     * <p>批次仓库取出库单明细自己的 warehouse —— 出库单可能与订单不同仓。
     */
    private void releaseBatchLocksOfOutbound(String outboundId) {
        for (Map<String, Object> d : jdbcTemplate.queryForList(
                "SELECT goods_code, warehouse, batch_no, " +
                        "CASE WHEN COALESCE(small_unit_qty, 0) > 0 THEN small_unit_qty ELSE qty END AS lock_qty " +
                        "FROM sales_outbound_detail WHERE outbound_id = ?",
                outboundId)) {
            inventoryCostService.releaseBatchLock(
                    str(pickCS(d, "goods_code")),
                    str(pickCS(d, "warehouse")),
                    str(pickCS(d, "batch_no")),
                    toBd(pickCS(d, "lock_qty")));
        }
    }

    // ============ 操作日志（PRD-31） ============
    // 改单/关单的改前改后快照（orderHeadForLog / orderLinesForLog / salesStatusText）已迁入
    // SalesOrderUpdateService；控制器保留的日志写入见各状态流转方法内的 opLog 调用。

    /** 去掉 DECIMAL(18,2) 带来的多余小数尾巴，让提示文案里的数量好读。 */
    private static String plain(BigDecimal v) {
        if (v == null) return "0";
        return v.stripTrailingZeros().toPlainString();
    }

    // ============ 采购订单 ============

    @RequirePerm(value = "purchase.order.add", name = "新增")
    @PostMapping("/purchase/order/create")
    @Transactional
    public ApiResponse<Map<String, Object>> createPurchase(@RequestBody Map<String, Object> req) {
        String orderId = "PO" + UUID.randomUUID().toString().replace("-", "").substring(0, 10).toUpperCase();
        String orderNo = billNoGen.nextNo(
                com.erp.common.util.BillNoGenerator.BillType.PURCHASE_ORDER, "purchase_order", "order_no");
        String supplierCode = str(req.get("supplierCode"));
        String supplierName = str(req.get("supplierName"));
        String buyer = str(req.get("buyer"));
        String warehouse = str(req.get("warehouseId"));
        LocalDate billDate = parseDate(req.get("billDate"));
        String remark = str(req.get("remark"));
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> details = req.get("details") instanceof List<?> l
                ? (List<Map<String, Object>>) l : new ArrayList<>();
        BigDecimal totalAmount = BigDecimal.ZERO;
        for (Map<String, Object> d : details) {
            totalAmount = totalAmount.add(toBd(d.get("amount")));
        }
        // 采销准入：兑换物不可采购（在任何 INSERT 之前拦）
        assertGoodsAllowed(details, com.erp.base.GoodsImportSupport.Scene.PURCHASE);
        jdbcTemplate.update("""
                INSERT INTO purchase_order (order_id, order_no, supplier_code, supplier_name, buyer, warehouse,
                    bill_date, amount, unpaid_amount, status, creator_name, remark)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', ?, ?)
                """,
                orderId, orderNo, supplierCode, supplierName, buyer, warehouse,
                billDate, totalAmount, totalAmount, currentCreator(), remark);
        for (Map<String, Object> d : details) {
            String detailId = "POD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbcTemplate.update("""
                    INSERT INTO purchase_order_detail (detail_id, order_id, goods_code, goods_name, spec, unit_name,
                        unit_level, convert_qty, qty, base_qty, price, amount, tax_rate, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, orderId,
                    str(d.get("goodsCode")), str(d.get("goodsName")), str(d.get("spec")),
                    str(d.get("unitId")), toInt(d.get("unitLevel"), 1), toBd(d.get("convertQty")),
                    toBd(d.get("qty")), toBd(d.get("baseQty")),
                    toBd(d.get("price")), toBd(d.get("amount")),
                    str(d.get("taxRate")), str(d.get("remark")));
        }
        opLog.log(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.OperationAction.CREATE,
                com.erp.system.KeyFields.BIZ_PURCHASE_ORDER, orderId, orderNo,
                "创建采购订单，金额 " + plain(totalAmount) + "，供应商：" + supplierName);
        Map<String, Object> out = new HashMap<>();
        out.put("orderId", orderId);
        out.put("orderNo", orderNo);
        out.put("amount", totalAmount);
        out.put("success", true);
        return ApiResponse.ok(out);
    }

    @RequirePerm(value = "purchase.order.view", name = "查看")
    @PostMapping("/purchase/order/page")
    public ApiResponse<PageResult<Map<String, Object>>> purchasePage(@RequestBody PageRequest request) {
        // 走 snake_case AS snake_case，让 camelize 正确转成驼峰
        // （H2 会把不带引号的 alias 拉成大写，破坏驼峰 → 用统一 snake_case 兜底）
        // 数据范围（PRD-28 §5.3）：仓库/供应商/采购员(buyer)/建档人 + 商品分类/品牌按明细行过滤
        var scope = purchaseOrderScopeTarget().build();
        List<Object> whereArgs = new ArrayList<>();
        StringBuilder scopeSql = new StringBuilder();
        scope.appendTo(scopeSql, whereArgs);
        List<Object> selectArgs = new ArrayList<>();
        StringBuilder q = new StringBuilder("""
                SELECT po.order_id, po.order_no, po.supplier_name, po.supplier_code,
                       po.buyer, po.warehouse, po.bill_date, po.amount, po.paid_amount, po.unpaid_amount, po.inbound_amount,
                       po.inbound_status, po.payment_status,
                       po.status, po.creator_name, po.create_time, po.audit_time, po.audit_user, po.remark
                """);
        // 商品范围受限时，主单金额按可见明细行汇总（方案 §5.3.1）；SELECT 列参数须排在 WHERE 参数前
        if (scope.isGoodsRestricted()) {
            q.append(", (SELECT COALESCE(SUM(d.amount),0) FROM purchase_order_detail d WHERE d.order_id = po.order_id AND ");
            List<Object> goodsArgs = new ArrayList<>();
            scope.appendGoodsCodeCondition("d.goods_code", q, goodsArgs);
            q.append(") AS scoped_amount");
            selectArgs.addAll(goodsArgs);
        }
        q.append(" FROM purchase_order po WHERE 1=1").append(scopeSql)
                .append(" ORDER BY po.create_time DESC, po.order_no DESC");
        List<Object> queryArgs = new ArrayList<>(selectArgs);
        queryArgs.addAll(whereArgs);
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(q.toString(), queryArgs.toArray());
        List<Map<String, Object>> mapped = new ArrayList<>();
        for (Map<String, Object> r : rows) {
            Map<String, Object> row = camelize(r);
            if (scope.isGoodsRestricted() && row.get("scopedAmount") != null) {
                row.put("amount", row.get("scopedAmount"));
            }
            row.remove("scopedAmount");
            String st = String.valueOf(row.getOrDefault("status", ""));
            row.put("statusText", switch (st) {
                case "PENDING" -> "待审核";
                case "AUDITED", "APPROVED" -> "已审核";
                case "CLOSED" -> "已关闭";
                case "CANCELLED" -> "已作废";
                default -> st;
            });
            // 前端 EXACT_TITLE_MAP 期望的兼容字段
            row.put("createdAt", row.get("createTime"));
            // 「创建人/时间」列合并展示
            Object creator = row.getOrDefault("creatorName", "");
            Object createdAt = row.getOrDefault("createTime", "");
            row.put("creatorInfo", (creator == null ? "" : creator) + " " + (createdAt == null ? "" : createdAt));
            // 「到货状态」按 inbound_status 反显
            row.put("arrivalStatus", row.getOrDefault("inboundStatus", ""));
            mapped.add(row);
        }
        fieldMasker.mask(mapped, com.erp.common.security.MaskProfiles.PURCHASE_BILL);
        return ApiResponse.ok(PageResult.of(mapped, request));
    }

    @RequirePerm(value = "purchase.order.view", name = "查看")
    @GetMapping("/purchase/order/detail")
    public ApiResponse<Map<String, Object>> purchaseDetail(
            @RequestParam(required = false) String orderId,
            @RequestParam(required = false) String id) {
        String key = orderId != null && !orderId.isBlank() ? orderId : id;
        if (key == null || key.isBlank()) return ApiResponse.fail("400", "缺少 orderId / id");
        List<Map<String, Object>> heads = jdbcTemplate.queryForList("""
                SELECT * FROM purchase_order WHERE order_id = ? OR order_no = ?
                """, key, key);
        if (heads.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        Map<String, Object> head = camelize(heads.get(0));
        String realOrderId = String.valueOf(head.get("orderId"));
        // 数据范围行级校验：无权查看时与「不存在」同样回 404（PRD-28 §5.3）
        var scope = purchaseOrderScopeTarget().build();
        StringBuilder cntSql = new StringBuilder("SELECT COUNT(*) FROM purchase_order po WHERE po.order_id = ?");
        List<Object> cntArgs = new ArrayList<>();
        cntArgs.add(realOrderId);
        scope.appendTo(cntSql, cntArgs);
        Integer inScope = jdbcTemplate.queryForObject(cntSql.toString(), Integer.class, cntArgs.toArray());
        if (inScope == null || inScope == 0) return ApiResponse.fail("404", "订单不存在或无权查看");
        // 商品分类/品牌受限时，明细行只回可见商品
        StringBuilder dSql = new StringBuilder("SELECT * FROM purchase_order_detail WHERE order_id = ?");
        List<Object> dArgs = new ArrayList<>();
        dArgs.add(realOrderId);
        if (scope.isGoodsRestricted()) {
            dSql.append(" AND ");
            scope.appendGoodsCodeCondition("goods_code", dSql, dArgs);
        }
        dSql.append(" ORDER BY detail_id");
        List<Map<String, Object>> details = jdbcTemplate.queryForList(dSql.toString(), dArgs.toArray());
        head.put("details", details.stream().map(OrderController::camelize).toList());
        fieldMasker.mask(head, com.erp.common.security.MaskProfiles.PURCHASE_BILL);
        // 查看单据详情留痕（受 OP_LOG_ENABLE_DETAIL_VIEW 开关控制；采购订单非敏感模块）
        opLog.logView(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.KeyFields.BIZ_PURCHASE_ORDER,
                realOrderId, str(head.get("orderNo")), false);
        return ApiResponse.ok(head);
    }

    /** 采购订单审核：PENDING → APPROVED，写审核时间，inbound_status=待入库。
     *  注意：本方法不加 @Transactional —— 内部要调用 WmsInboundService.createFromPurchase()
     *  （该方法有自己的事务），若外层包事务，createFromPurchase 抛"已有进行中任务"时
     *  即使被 catch 也会把外层事务标成 rollback-only，导致审核 UPDATE 回滚。
     *  审核本身只一条 UPDATE，单语句天然原子，无需显式事务。 */
    @RequirePerm(value = "purchase.order.audit", name = "审核")
    @PostMapping("/purchase/order/audit")
    public ApiResponse<Map<String, Object>> auditPurchase(@RequestBody Map<String, Object> req) {
        String key = str(req.get("orderId"));
        if (key.isBlank()) key = str(req.get("bizId"));
        if (key.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        // 同时匹配 order_id / order_no —— 前端列表首列传的是 order_no
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, status FROM purchase_order WHERE order_id = ? OR order_no = ?", key, key);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if (!"PENDING".equals(status)) return ApiResponse.fail("400", "只有待审核订单可审核，当前状态：" + status);
        String realOrderId = str(pickCS(rows.get(0), "order_id"));
        String orderNo = str(pickCS(rows.get(0), "order_no"));
        // 业务日结（PRD-33）：审核即生效，生效日为当天，落库前先过封单守卫
        dayCloseGuard.assertWritable(LocalDate.now(), "采购订单", orderNo);
        jdbcTemplate.update("""
                UPDATE purchase_order
                SET status = 'APPROVED', audit_time = CURRENT_TIMESTAMP, audit_user = ?,
                    inbound_status = '待入库', bill_date = CURRENT_DATE
                WHERE order_id = ?
                """, "系统管理员", realOrderId);
        // 审核通过后自动在 WMS 侧建收货任务，PDA 端"收货作业"才看得到。
        // 幂等：重复审核 / 已有进行中任务会抛 IllegalStateException，吞掉不影响审核结果。
        String wmsWarning = null;
        try {
            Map<String, Object> created = wmsInboundService.createFromPurchase(orderNo, "系统管理员");
            if (created != null && created.get("taskNo") != null) {
                wmsWarning = "已自动生成收货任务：" + created.get("taskNo");
            }
        } catch (IllegalStateException already) {
            // 已有进行中的任务，正常
            wmsWarning = already.getMessage();
        } catch (Exception wmsErr) {
            // WMS 任务生成失败不应阻断审核主流程，提示后人工补建
            wmsWarning = "WMS 收货任务自动生成失败：" + wmsErr.getMessage()
                    + "（可稍后在 PDA 端手工拉取/在 WMS 模块补建）";
        }
        Map<String, Object> audOut = new LinkedHashMap<>();
        audOut.put("status", "待审核");
        opLog.logUpdate(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.OperationAction.AUDIT,
                com.erp.system.KeyFields.BIZ_PURCHASE_ORDER, realOrderId, orderNo,
                audOut, Map.of("status", "已审核"), null, null);
        if (wmsWarning != null && wmsWarning.startsWith("已自动生成收货任务")) {
            opLog.log(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.OperationAction.SUBMIT,
                    com.erp.system.KeyFields.BIZ_PURCHASE_ORDER, realOrderId, orderNo, wmsWarning);
        }
        Map<String, Object> out = new HashMap<>();
        out.put("orderId", realOrderId);
        out.put("orderNo", orderNo);
        out.put("status", "APPROVED");
        out.put("success", true);
        if (wmsWarning != null) out.put("wmsWarning", wmsWarning);
        return ApiResponse.ok(out);
    }

    /** 采购订单反审核：APPROVED → PENDING；已生成入库单则拒绝 */
    @RequirePerm(value = "purchase.order.unaudit", name = "反审核")
    @PostMapping("/purchase/order/reverse-audit")
    @Transactional
    public ApiResponse<Map<String, Object>> reverseAuditPurchase(@RequestBody Map<String, Object> req) {
        String key = str(req.get("orderId"));
        if (key.isBlank()) key = str(req.get("bizId"));
        if (key.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, status FROM purchase_order WHERE order_id = ? OR order_no = ?", key, key);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if (!"APPROVED".equals(status)) return ApiResponse.fail("400", "只有已审核订单可反审核");
        String orderNo = str(pickCS(rows.get(0), "order_no"));
        String realOrderId = str(pickCS(rows.get(0), "order_id"));
        // 业务日结（PRD-33）：反审核使已生效单据失效，按单据日期判封单；本方法仅对已审核单放行，无需再判状态
        dayCloseGuard.assertBillWritable("purchase_order", "bill_date", "order_id", realOrderId, "采购订单");
        // 检查是否已生成入库单
        Integer inboundCnt = jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM pur_inbound WHERE source_order = ?", Integer.class, orderNo);
        if (inboundCnt != null && inboundCnt > 0) {
            return ApiResponse.fail("400", "已生成入库单，无法反审核");
        }
        jdbcTemplate.update("""
                UPDATE purchase_order
                SET status = 'PENDING', audit_time = NULL, audit_user = NULL, inbound_status = '未入库'
                WHERE order_id = ?
                """, realOrderId);
        opLog.logUpdate(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.OperationAction.UN_AUDIT,
                com.erp.system.KeyFields.BIZ_PURCHASE_ORDER, realOrderId, orderNo,
                Map.of("status", "已审核"), Map.of("status", "待审核"), null, null);
        Map<String, Object> out = new HashMap<>();
        out.put("orderId", realOrderId);
        out.put("orderNo", orderNo);
        out.put("status", "PENDING");
        out.put("success", true);
        return ApiResponse.ok(out);
    }

    /** 采购订单终止：APPROVED/PENDING → CLOSED（不再允许生成入库单）。已入库的部分保留。 */
    @RequirePerm(value = "purchase.order.close", name = "关闭")
    @PostMapping("/purchase/order/close")
    @Transactional
    public ApiResponse<Map<String, Object>> closePurchase(@RequestBody Map<String, Object> req) {
        String key = str(req.get("orderId"));
        if (key.isBlank()) key = str(req.get("bizId"));
        if (key.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        // 先查状态：仅终止已生效（已审核）订单时按单据日期做日结封单校验；待审核订单终止不拦截
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_id, status FROM purchase_order WHERE order_id = ? OR order_no = ?", key, key);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if ("APPROVED".equals(status)) {
            dayCloseGuard.assertBillWritable("purchase_order", "bill_date", "order_id",
                    str(pickCS(rows.get(0), "order_id")), "采购订单");
        }
        int updated = jdbcTemplate.update("""
                UPDATE purchase_order
                SET status = 'CLOSED', inbound_status = '已终止'
                WHERE (order_id = ? OR order_no = ?) AND status IN ('PENDING','APPROVED')
                """, key, key);
        if (updated == 0) return ApiResponse.fail("400", "订单状态不允许终止");
        opLog.log(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.OperationAction.CLOSE,
                com.erp.system.KeyFields.BIZ_PURCHASE_ORDER, null, key, "终止采购订单，不再允许生成入库单");
        return ApiResponse.ok(Map.of("orderId", key, "status", "CLOSED", "effect", "订单已终止，不再允许生成入库单", "success", true));
    }

    /** 采购订单删除：仅 PENDING 可删；同时删明细 */
    @RequirePerm(value = "purchase.order.delete", name = "删除")
    @PostMapping("/purchase/order/delete")
    @Transactional
    public ApiResponse<Map<String, Object>> deletePurchase(@RequestBody Map<String, Object> req) {
        String key = str(req.get("orderId"));
        if (key.isBlank()) key = str(req.get("bizId"));
        if (key.isBlank()) return ApiResponse.fail("400", "缺少 orderId");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT order_id, order_no, status FROM purchase_order WHERE order_id = ? OR order_no = ?", key, key);
        if (rows.isEmpty()) return ApiResponse.fail("404", "订单不存在");
        String status = str(pickCS(rows.get(0), "status"));
        if (!"PENDING".equals(status)) return ApiResponse.fail("400", "只有待审核订单可删除");
        String realOrderId = str(pickCS(rows.get(0), "order_id"));
        String delOrderNo = str(pickCS(rows.get(0), "order_no"));
        jdbcTemplate.update("DELETE FROM purchase_order_detail WHERE order_id = ?", realOrderId);
        jdbcTemplate.update("DELETE FROM purchase_order WHERE order_id = ?", realOrderId);
        opLog.log(com.erp.system.OperationModule.PURCHASE_ORDER, com.erp.system.OperationAction.DELETE,
                com.erp.system.KeyFields.BIZ_PURCHASE_ORDER, realOrderId, delOrderNo, "删除采购订单");
        return ApiResponse.ok(Map.of("orderId", realOrderId, "success", true));
    }

    // ============ 工具 ============

    /** 生成单据号已迁移到 {@link com.erp.common.util.BillNoGenerator}。 */

    private static String str(Object o) { return o == null ? "" : String.valueOf(o); }
    private static String str(Object o, String dft) {
        if (o == null) return dft;
        String s = String.valueOf(o);
        return s.isBlank() ? dft : s;
    }

    /** H2 返回的字段名可能是大写也可能是小写，兼容取值。 */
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

    /** 下划线 key → 驼峰；H2 大写也一并处理。 */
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
