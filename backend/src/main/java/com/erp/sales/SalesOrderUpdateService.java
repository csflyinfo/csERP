package com.erp.sales;

import com.erp.base.GoodsImportSupport;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.inventory.service.InventoryCostService;
import com.erp.system.OperationLogService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.sql.Date;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;

/**
 * 销售订单「改单 / 关闭」共用事务逻辑：PC 与业务员 APP 走同一套状态机、库存口径、
 * 低价授权、日结守卫与操作日志，避免两端各写一份不一致的规则。
 *
 * <p>APP 调用方（{@code SalesAppOrderUpdateService}）先完成 JWT 身份核实与明细重新取价，
 * 再以 {@link AppOperator} + 标准化明细进入本服务；本服务在事务内复核订单归属、
 * 数据范围、状态机与库存，任何一项不满足即返回错误结果（PC 转 {@code ApiResponse.fail}，
 * APP 转 {@link IllegalArgumentException}）。
 *
 * <p>手工 new 出的本服务没有 Spring 事务代理，业务动作必须走容器代理或事务模板；
 * 测试一律使用真实事务管理器调用。
 */
@Service
public class SalesOrderUpdateService {

    private final JdbcTemplate jdbc;
    private final InventoryCostService inventoryCostService;
    private final OperationLogService opLog;
    private final GoodsImportSupport goodsImportSupport;
    private final BizDayCloseGuard dayCloseGuard;
    private final DataScopeService dataScope;
    private final SalesOrderCreateService salesOrderCreateService;

    public SalesOrderUpdateService(JdbcTemplate jdbc, InventoryCostService inventoryCostService,
                                   OperationLogService opLog, GoodsImportSupport goodsImportSupport,
                                   BizDayCloseGuard dayCloseGuard, DataScopeService dataScope,
                                   SalesOrderCreateService salesOrderCreateService) {
        this.jdbc = jdbc;
        this.inventoryCostService = inventoryCostService;
        this.opLog = opLog;
        this.goodsImportSupport = goodsImportSupport;
        this.dayCloseGuard = dayCloseGuard;
        this.dataScope = dataScope;
        this.salesOrderCreateService = salesOrderCreateService;
    }

    // ============ 改单 ============

    /**
     * 销售订单编辑（仅 PENDING 允许），全量替换明细。
     *
     * <p>PC 传 {@code operator = null}：信任请求体中的客户/业务员/仓库/价格（历史 PC 行为）。
     * APP 传 {@code operator}：仓库与业务员只认 JWT 派生身份，客户在 APP 层已按归属复核，
     * 明细价格已在 APP 层重新取价，本服务只做状态机/库存/授权复核。
     *
     * <p>库存校验口径：新数量 ≤ 可用 + 本单已占用（创建即占用，可用库存已扣掉自己），
     * 校验通过后先整体释放旧占用、再整体锁定新数量，保证锁得回来；换仓时旧占用按 0 算
     * （旧仓的锁在释放时整体归还）。
     */
    @Transactional
    public UpdateResult update(UpdateCommand cmd, AppOperator operator) {
        String orderKey = cmd.orderKey();
        if (orderKey.isBlank()) return UpdateResult.error("400", "缺少 orderId");
        List<Map<String, Object>> rows = loadOrder(orderKey, operator);
        if (rows.isEmpty()) {
            return UpdateResult.error(operator == null ? "404" : "400",
                    operator == null ? "订单不存在" : "订单不存在或不属于当前业务员");
        }
        Map<String, Object> row = rows.get(0);
        String status = str(pickCS(row, "status"));
        if (!"PENDING".equals(status)) return UpdateResult.error("400", "仅待审核销售订单允许编辑");
        String realOrderId = str(pickCS(row, "order_id"));
        String orderNo = str(pickCS(row, "order_no"));
        String oldWarehouse = str(pickCS(row, "warehouse"));
        if (operator != null) {
            String scopeError = appScopeError(realOrderId);
            if (scopeError != null) return UpdateResult.error("400", scopeError);
        }
        // 防御性保护：PENDING 单理论上不应有出库单；一旦出现（数据异常/并发），
        // 全量替换明细会破坏出库单对明细的引用，必须拦。
        Integer outboundCnt = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_outbound WHERE source_order = ?", Integer.class, orderNo);
        if (outboundCnt != null && outboundCnt > 0) {
            return UpdateResult.error("400", "订单已有出库单，不允许修改");
        }
        // 改前留痕：主表 + 明细行（在做任何 UPDATE/DELETE 之前取数）
        Map<String, Object> beforeMain = orderHeadForLog(realOrderId);
        List<Map<String, Object>> beforeLines = orderLinesForLog(realOrderId);

        List<Map<String, Object>> details = cmd.details();
        BigDecimal totalAmount = BigDecimal.ZERO;
        for (Map<String, Object> d : details) totalAmount = totalAmount.add(toBd(d.get("amount")));

        // 采销准入：改单后明细同样必须满足可销售约束
        goodsImportSupport.assertBizAllowed(details.stream()
                .map(d -> str(d.get("goodsCode"))).filter(s -> !s.isBlank()).distinct().toList(),
                GoodsImportSupport.Scene.SALE);

        // 库存校验：订单在创建时已占用库存，判断口径是「新数量 ≤ 可用 + 本单已占用」。
        String newWarehouse = operator == null ? str(cmd.warehouseId()) : operator.warehouseName();
        Map<String, BigDecimal> oldNeed = needOfOrder(realOrderId);
        Map<String, BigDecimal> newNeed = needOfPayload(details);
        String shortage = checkStockAllowingOwnLock(newWarehouse, newNeed,
                newWarehouse.equals(oldWarehouse) ? oldNeed : Map.of(), goodsNamesOfPayload(details));
        if (shortage != null) return UpdateResult.error("400", shortage);
        // 低价销售红线：改单后的明细单价低于最低售价同样需要授权（PRD-28 卡片6）。
        // APP 明细价格由服务端重新取价，仍不绕过；授权密码仅当次内存，不进请求摘要。
        salesOrderCreateService.requireLowPriceApproval(details, orderNo, cmd.approvalRequest());
        if (operator != null) {
            salesOrderCreateService.requireOverCreditApproval(cmd.customerCode(), cmd.customerName(),
                    orderNo, totalAmount, cmd.approvalRequest());
        }

        // 先整体释放旧占用，再整体锁定新数量。
        releaseLocks(oldWarehouse, oldNeed);
        lockOrderNeed(newWarehouse, newNeed);

        // 业务员与仓库：APP 只信 JWT 身份；PC 按请求体（历史行为，重名/缺档不猜测）。
        String salesman = cmd.salesman();
        String salesmanCode = cmd.salesmanCode();
        if (operator == null) salesmanCode = resolveSalesmanCode(salesman);
        String deliveryType = cmd.deliveryType().isBlank()
                ? normalizeDeliveryType(pickCS(row, "delivery_type"))
                : normalizeDeliveryType(cmd.deliveryType());
        LocalDate billDate = cmd.keepExistingBillDate()
                ? toLocalDate(pickCS(row, "bill_date"))
                : parseDate(cmd.billDate());
        LocalDate expectedDelivery = cmd.keepExistingExpectedDelivery()
                ? toLocalDate(pickCS(row, "expected_delivery_date"))
                : parseDate(cmd.expectedDeliveryDate());

        jdbc.update("""
                UPDATE sales_order SET customer = ?, customer_code = ?, salesman = ?, salesman_code = ?, warehouse = ?,
                    delivery_type = ?, bill_date = ?, expected_delivery_date = ?, price_group_code = ?,
                    amount = ?, unpaid_amount = ?, remark = ?, stock_check = ?
                WHERE order_id = ?
                """,
                cmd.customerName(), cmd.customerCode(), salesman, salesmanCode, newWarehouse,
                deliveryType, billDate, expectedDelivery, cmd.priceGroupCode(),
                totalAmount, totalAmount, cmd.remark(),
                newWarehouse.isBlank() ? null : "通过",
                realOrderId);

        jdbc.update("DELETE FROM sales_order_detail WHERE order_id = ?", realOrderId);
        for (Map<String, Object> d : details) {
            String detailId = "SOD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
            jdbc.update("""
                    INSERT INTO sales_order_detail (detail_id, order_id, goods_code, goods_name, unit_name,
                        unit_level, convert_qty, qty, base_qty, price, amount, tax_rate, line_type, sales_attribute, remark)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    detailId, realOrderId,
                    str(d.get("goodsCode")), str(d.get("goodsName")), str(d.get("unitId")),
                    toInt(d.get("unitLevel"), 1), toBd(d.get("convertQty")),
                    toBd(d.get("qty")), toBd(d.get("baseQty")),
                    toBd(d.get("price")), toBd(d.get("amount")),
                    str(d.get("taxRate")),
                    str(d.get("salesAttribute"), "正常"),
                    str(d.get("salesAttribute"), "正常"),
                    str(d.get("remark")));
        }
        // 改后留痕：UPDATE 与明细 DELETE+INSERT 已在本事务内执行，同一连接重查即「落库后的真实状态」。
        Map<String, Object> afterMain = orderHeadForLog(realOrderId);
        List<Map<String, Object>> afterLines = orderLinesForLog(realOrderId);
        opLog.logUpdate(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.KeyFields.BIZ_SALES_ORDER,
                realOrderId, orderNo, beforeMain, afterMain, beforeLines, afterLines);

        String effect = newWarehouse.isBlank()
                ? "已保存（未指定仓库，未占用库存）"
                : "已保存并按新数量占用库存";
        return new UpdateResult(realOrderId, orderNo, totalAmount, effect, null, null);
    }

    // ============ 关闭 ============

    /**
     * 销售订单关闭：APPROVED/PENDING → CLOSED，释放尚未出库部分的锁定库存。
     *
     * <p>沿用 PC 状态机（PENDING/APPROVED 可关，其余拒绝），并按履约闭环补强保护：
     * 只要本单已生成出库单（任意状态）或发货单，一律拒绝关闭——出库单已引用明细/批次
     * 锁定，不能靠关闭订单悬空处理，须先由内勤处理出库单。
     */
    @Transactional
    public CloseResult close(String key, AppOperator operator) {
        String orderKey = str(key);
        if (orderKey.isBlank()) return CloseResult.error("400", "缺少 orderId");
        List<Map<String, Object>> rows = loadOrder(orderKey, operator);
        if (rows.isEmpty()) {
            return CloseResult.error(operator == null ? "404" : "400",
                    operator == null ? "订单不存在" : "订单不存在或不属于当前业务员");
        }
        Map<String, Object> row = rows.get(0);
        String status = str(pickCS(row, "status"));
        if (!"PENDING".equals(status) && !"APPROVED".equals(status)) {
            return CloseResult.error("400", "订单状态不允许关闭");
        }
        String realOrderId = str(pickCS(row, "order_id"));
        String orderNo = str(pickCS(row, "order_no"));
        String warehouse = str(pickCS(row, "warehouse"));
        if (operator != null) {
            String scopeError = appScopeError(realOrderId);
            if (scopeError != null) return CloseResult.error("400", scopeError);
        }
        // 补强状态机保护：已有出库单/发货单说明履约已启动，不允许误关（不放宽 PC 原口径）。
        Integer outboundCnt = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_outbound WHERE source_order = ?", Integer.class, orderNo);
        if (outboundCnt != null && outboundCnt > 0) {
            return CloseResult.error("400", "订单已有出库单，不允许关闭；请先由内勤处理出库单");
        }
        Integer receiptCnt = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_receipt WHERE source_order_no = ?", Integer.class, orderNo);
        if (receiptCnt != null && receiptCnt > 0) {
            return CloseResult.error("400", "订单已有发货单，不允许关闭");
        }
        // 业务日结（PRD-33）：仅终止已生效（已审核）订单时按单据日期判封单；待审核订单终止不拦截
        if ("APPROVED".equals(status)) {
            dayCloseGuard.assertBillWritable("sales_order", "bill_date", "order_id", realOrderId, "销售订单");
        }
        // PENDING 与 APPROVED 都占着库存（创建即占用），关闭时释放尚未出库的部分
        releaseLocks(warehouse, remainingLockOf(realOrderId, orderNo));
        jdbc.update(
                "UPDATE sales_order SET status = 'CLOSED', stock_check = NULL WHERE order_id = ?", realOrderId);
        opLog.logUpdate(com.erp.system.OperationModule.SALES_ORDER, com.erp.system.OperationAction.CLOSE,
                com.erp.system.KeyFields.BIZ_SALES_ORDER, realOrderId, orderNo,
                Map.of("status", salesStatusText(status)), Map.of("status", "已关闭"), null, null);
        return new CloseResult(realOrderId, orderNo, "订单已关闭，未出库部分的库存占用已释放", null, null);
    }

    // ============ 订单加载与归属 ============

    /** 按 order_id / order_no 加载订单快照；APP 操作人额外强制当前仓 + 本人归属（不信任请求体）。 */
    private List<Map<String, Object>> loadOrder(String key, AppOperator operator) {
        StringBuilder sql = new StringBuilder(
                "SELECT so.order_id, so.order_no, so.status, so.warehouse, so.customer_code, "
                        + "so.bill_date, so.expected_delivery_date, so.delivery_type, so.salesman, so.salesman_code "
                        + "FROM sales_order so WHERE (so.order_id = ? OR so.order_no = ?)");
        List<Object> args = new ArrayList<>(List.of(key, key));
        if (operator != null) {
            sql.append(" AND so.warehouse = ?");
            args.add(operator.warehouseName());
            sql.append(" AND (so.salesman_code = ? OR ((so.salesman_code IS NULL OR so.salesman_code = '') "
                    + "AND so.salesman = ? AND NOT EXISTS (SELECT 1 FROM base_employee legacy_dup "
                    + "WHERE legacy_dup.employee_name = ? AND legacy_dup.employee_id <> ?)))");
            args.add(operator.salesmanCode());
            args.add(operator.salesmanName());
            args.add(operator.salesmanName());
            args.add(operator.employeeId());
        }
        return jdbc.queryForList(sql.toString(), args.toArray());
    }

    /** APP 写接口的数据范围复核：与查询端同一 ScopeTarget，越出范围与「不存在」同文案。 */
    private String appScopeError(String realOrderId) {
        var scope = dataScope.target().warehouse("so.warehouse").customer("so.customer")
                .salesman("so.salesman", "so.salesman_code").creator("so.creator_name")
                .goodsLines("so.order_id", "sales_order_detail", "order_id").build();
        if (scope.isDenyAll()) return "订单不存在或不属于当前业务员";
        StringBuilder sql = new StringBuilder("SELECT COUNT(*) FROM sales_order so WHERE so.order_id = ?");
        List<Object> args = new ArrayList<>();
        args.add(realOrderId);
        scope.appendTo(sql, args);
        Integer count = jdbc.queryForObject(sql.toString(), Integer.class, args.toArray());
        return count == null || count == 0 ? "订单不存在或不属于当前业务员" : null;
    }

    // ============ 库存校验与锁定辅助 ============

    /** 订单明细按商品汇总数量（同商品多行合并）。 */
    private Map<String, BigDecimal> needOfPayload(List<Map<String, Object>> details) {
        Map<String, BigDecimal> need = new LinkedHashMap<>();
        for (Map<String, Object> d : details) {
            String code = str(d.get("goodsCode")).trim();
            if (code.isEmpty()) continue;
            need.merge(code, SalesOrderCreateService.baseQty(d), BigDecimal::add);
        }
        return need;
    }

    /** 提交明细的商品编号 → 名称，仅用于拼提示文案。 */
    private Map<String, String> goodsNamesOfPayload(List<Map<String, Object>> details) {
        Map<String, String> names = new HashMap<>();
        for (Map<String, Object> d : details) {
            String code = str(d.get("goodsCode")).trim();
            if (code.isEmpty()) continue;
            names.putIfAbsent(code, str(d.get("goodsName")));
        }
        return names;
    }

    /** 订单明细按商品汇总数量（基本单位）。 */
    private Map<String, BigDecimal> needOfOrder(String realOrderId) {
        Map<String, BigDecimal> need = new LinkedHashMap<>();
        for (Map<String, Object> r : jdbc.queryForList(
                "SELECT goods_code, qty, base_qty, convert_qty FROM sales_order_detail WHERE order_id = ?", realOrderId)) {
            String code = str(pickCS(r, "goods_code")).trim();
            if (code.isEmpty()) continue;
            need.merge(code, SalesOrderCreateService.baseQty(r), BigDecimal::add);
        }
        return need;
    }

    /**
     * 编辑订单时的库存校验：{@code 新数量 ≤ 可用 + 本单已占用}。
     * 本单已占用取 {@code min(旧数量, 当前锁定量)}，与 {@code InventoryCostService.releaseLock}
     * 的向下夹取口径一致，保证「先整体释放旧占用、再整体锁定新数量」第二步一定锁得回来。
     */
    private String checkStockAllowingOwnLock(String warehouse, Map<String, BigDecimal> newNeed,
                                             Map<String, BigDecimal> oldNeed, Map<String, String> names) {
        if (warehouse == null || warehouse.isBlank() || newNeed.isEmpty()) return null;
        for (Map.Entry<String, BigDecimal> e : newNeed.entrySet()) {
            BigDecimal want = e.getValue();
            if (want == null || want.signum() <= 0) continue;
            String code = e.getKey();
            BigDecimal available = inventoryCostService.getAvailableQty(code, warehouse);
            BigDecimal own = oldNeed.getOrDefault(code, BigDecimal.ZERO)
                    .min(inventoryCostService.getLockedQty(code, warehouse));
            BigDecimal allowed = available.add(own);
            if (allowed.compareTo(want) < 0) {
                String nm = names == null ? "" : str(names.get(code));
                return "商品【" + code + (nm.isBlank() ? "" : " " + nm) + "】库存不足：本单需 "
                        + plain(want) + "，" + warehouse + " 可用 " + plain(allowed)
                        + "（含本单已占用 " + plain(own) + "）";
            }
        }
        return null;
    }

    /**
     * 尚未释放的锁定量 = 订单数量 − 已审核出库单数量（逐商品，负数夹到 0）。
     * 已审核出库时 {@code SalesOutboundController.audit} 已释放对应锁定，这里不能重复释放。
     */
    private Map<String, BigDecimal> remainingLockOf(String realOrderId, String orderNo) {
        Map<String, BigDecimal> remaining = needOfOrder(realOrderId);
        for (Map<String, Object> r : jdbc.queryForList("""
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

    /** 批量锁定库存；仓库为空时整体跳过。 */
    private Map<String, BigDecimal> lockOrderNeed(String warehouse, Map<String, BigDecimal> qtyByGoods) {
        Map<String, BigDecimal> locked = new LinkedHashMap<>();
        if (warehouse == null || warehouse.isBlank()) return locked;
        for (Map.Entry<String, BigDecimal> e : qtyByGoods.entrySet()) {
            if (e.getValue() == null || e.getValue().signum() <= 0) continue;
            inventoryCostService.lockStock(e.getKey(), warehouse, e.getValue());
            locked.put(e.getKey(), e.getValue());
        }
        return locked;
    }

    // ============ 操作日志：改前/改后快照（PRD-31） ============

    /** 订单主表改前快照（key 与 {@link com.erp.system.KeyFields} 主表字段对齐，snake_case）。 */
    private Map<String, Object> orderHeadForLog(String orderId) {
        Map<String, Object> snap = new LinkedHashMap<>();
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT order_no, customer, salesman, warehouse, bill_date, amount, paid_amount,
                       unpaid_amount, outbound_status, sign_status, status FROM sales_order WHERE order_id = ?
                """, orderId);
        if (rows.isEmpty()) return snap;
        Map<String, Object> r = rows.get(0);
        for (String c : new String[]{"order_no", "customer", "salesman", "warehouse", "bill_date", "amount",
                "paid_amount", "unpaid_amount", "outbound_status", "sign_status", "status"}) {
            snap.put(c, pickCS(r, c));
        }
        return snap;
    }

    /**
     * 订单明细改前快照。<b>不放 detail_id</b>——编辑会整单 DELETE+重建明细，detail_id 必变，
     * 放进去会导致每行都被识别成"删除旧行+新增新行"；改由日志服务按 goods_code 配对识别同一行。
     */
    private List<Map<String, Object>> orderLinesForLog(String orderId) {
        List<Map<String, Object>> out = new ArrayList<>();
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT goods_code, goods_name, unit_name, qty, price, tax_rate, amount FROM "
                        + "sales_order_detail WHERE order_id = ? ORDER BY detail_id", orderId);
        for (Map<String, Object> r : rows) {
            Map<String, Object> m = new LinkedHashMap<>();
            for (String c : new String[]{"goods_code", "goods_name", "unit_name", "qty", "price", "tax_rate", "amount"}) {
                m.put(c, pickCS(r, c));
            }
            out.add(m);
        }
        return out;
    }

    // ============ 工具 ============

    /** 新单业务员编号只按有效人员档案唯一匹配（PC 行为）；重名或缺档不猜测归属。 */
    private String resolveSalesmanCode(String salesman) {
        if (salesman == null || salesman.isBlank()) return null;
        List<String> codes = jdbc.queryForList(
                "SELECT employee_code FROM base_employee WHERE employee_name = ? AND status = 'NORMAL'",
                String.class, salesman);
        if (codes.size() != 1) {
            throw new IllegalArgumentException(codes.isEmpty()
                    ? "业务员未匹配有效人员档案，请重新选择"
                    : "业务员姓名在人员档案中不唯一，请先按工号核对人员档案");
        }
        return codes.get(0);
    }

    private static String normalizeDeliveryType(Object value) {
        String type = str(value, "DELIVERY").trim().toUpperCase(Locale.ROOT);
        if (!"DELIVERY".equals(type) && !"SELF_PICKUP".equals(type)) {
            throw new IllegalArgumentException("配送方式仅支持 DELIVERY 或 SELF_PICKUP");
        }
        return type;
    }

    /** PC 语义的日期解析：null/不可解析回落今天，空串回落 null（保留历史接口行为）。 */
    private static LocalDate parseDate(Object value) {
        if (value == null) return LocalDate.now();
        String s = String.valueOf(value).trim();
        if (s.isEmpty()) return null;
        try {
            return LocalDate.parse(s.length() >= 10 ? s.substring(0, 10) : s);
        } catch (Exception e) {
            return LocalDate.now();
        }
    }

    private static LocalDate toLocalDate(Object value) {
        if (value instanceof java.sql.Date date) return date.toLocalDate();
        if (value instanceof LocalDate date) return date;
        if (value == null) return null;
        return LocalDate.parse(String.valueOf(value).substring(0, 10));
    }

    private static String salesStatusText(String code) {
        return switch (code) {
            case "PENDING" -> "待审核";
            case "AUDITED", "APPROVED" -> "已审核";
            case "CLOSED" -> "已关闭";
            case "CANCELLED" -> "已作废";
            default -> code;
        };
    }

    /** 去掉 DECIMAL(18,2) 带来的多余小数尾巴，让提示文案里的数量好读。 */
    private static String plain(BigDecimal v) {
        if (v == null) return "0";
        return v.stripTrailingZeros().toPlainString();
    }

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

    // ============ 命令与结果 ============

    /** 改单命令：APP 由 JWT 身份 + 服务端重定价明细构造；PC 由请求体构造（信任前端价格）。 */
    public record UpdateCommand(
            String orderKey,
            String customerCode, String customerName,
            String salesman, String salesmanCode,
            String warehouseId,
            String deliveryType,       // 空白 → 保持原单
            LocalDate billDate,        // keepExistingBillDate=false 时按 PC parseDate 语义写入
            boolean keepExistingBillDate,
            LocalDate expectedDeliveryDate,
            boolean keepExistingExpectedDelivery,
            String priceGroupCode,
            String remark,
            List<Map<String, Object>> details,
            Map<String, Object> approvalRequest) {

        /** PC 入口：逐字段照抄请求体，保留历史行为（含空值照写、日期回落）。 */
        public static UpdateCommand pc(Map<String, Object> req) {
            @SuppressWarnings("unchecked")
            List<Map<String, Object>> details = req.get("details") instanceof List<?> l
                    ? (List<Map<String, Object>>) l : new ArrayList<>();
            return new UpdateCommand(
                    str(req.get("orderId")),
                    str(req.get("customerCode")), str(req.get("customerName")),
                    str(req.get("salesman")), "",
                    str(req.get("warehouseId")),
                    req.containsKey("deliveryType") ? str(req.get("deliveryType")) : "",
                    parseDate(req.get("billDate")), false,
                    parseDate(req.get("expectedDeliveryDate")), false,
                    str(req.get("priceGroupCode")), str(req.get("remark")),
                    details, req);
        }
    }

    /** APP 写接口的操作人：只从 JWT 对应人员档案派生，请求体不得覆盖。 */
    public record AppOperator(String employeeId, String salesmanCode,
                              String salesmanName, String warehouseName) {}

    public record UpdateResult(String orderId, String orderNo, BigDecimal amount, String effect,
                               String error, String errorCode) {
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

        static UpdateResult error(String code, String message) {
            return new UpdateResult(null, null, null, null, message, code);
        }
    }

    public record CloseResult(String orderId, String orderNo, String effect, String error, String errorCode) {
        public boolean success() { return error == null; }

        public Map<String, Object> toMap() {
            Map<String, Object> out = new HashMap<>();
            out.put("orderId", orderId);
            out.put("orderNo", orderNo);
            out.put("status", "CLOSED");
            out.put("effect", effect);
            out.put("success", success());
            return out;
        }

        static CloseResult error(String code, String message) {
            return new CloseResult(null, null, null, message, code);
        }
    }
}
