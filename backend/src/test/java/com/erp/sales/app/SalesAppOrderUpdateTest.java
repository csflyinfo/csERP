package com.erp.sales.app;

import com.erp.base.GoodsImportSupport;
import com.erp.common.api.ApiResponse;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.approval.ApprovalService;
import com.erp.common.security.approval.ApprovalType;
import com.erp.common.security.approval.NeedApprovalException;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.inventory.service.InventoryCostService;
import com.erp.sales.OrderController;
import com.erp.sales.SalesOrderCreateService;
import com.erp.sales.SalesOrderUpdateService;
import com.erp.sales.SalesPriceService;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import com.erp.wms.WmsInboundService;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.Mockito;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.sql.Date;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/**
 * APP 改单 / 撤单闭环：真实全量迁移 + 事务模板（幂等执行器内部 TransactionTemplate）。
 * 库存服务、授权密码校验、操作日志只替换外部边界；归属/范围/状态机/日结/幂等全部真实。
 */
class SalesAppOrderUpdateTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private InventoryCostService inventory;
    private ApprovalService approvals;
    private OperationLogService opLog;
    private SalesAppOrderController controller;
    private OrderController pc;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_order_update_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seed();
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));

        inventory = mock(InventoryCostService.class);
        when(inventory.getAvailableQty(anyString(), anyString())).thenReturn(new BigDecimal("100"));
        when(inventory.getLockedQty(anyString(), anyString())).thenReturn(new BigDecimal("48"));
        approvals = mock(ApprovalService.class);
        opLog = mock(OperationLogService.class);
        SalesOrderCreateService creator = new SalesOrderCreateService(jdbc, new BillNoGenerator(jdbc),
                inventory, opLog, approvals, mock(GoodsImportSupport.class));
        SalesAppContext context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        SalesAppCustomerService customers = new SalesAppCustomerService(jdbc, context, dataScope,
                mock(FieldMasker.class));
        SalesAppGoodsService goods = new SalesAppGoodsService(jdbc, context, customers, dataScope,
                mock(FieldMasker.class), new SalesPriceService(jdbc));
        SalesAppOrderDetailNormalizer normalizer = new SalesAppOrderDetailNormalizer(goods);
        BizDayCloseGuard dayClose = new BizDayCloseGuard(jdbc, new SysParamService(jdbc));
        SalesOrderUpdateService updater = new SalesOrderUpdateService(jdbc, inventory, opLog,
                mock(GoodsImportSupport.class), dayClose, dataScope, creator);
        SalesAppOrderService orders = new SalesAppOrderService(context, customers, normalizer, creator);
        SalesAppOrderUpdateService orderUpdates = new SalesAppOrderUpdateService(context, customers,
                normalizer, updater);
        IdempotencyService idempotency = new IdempotencyService(jdbc, new ObjectMapper(),
                new DataSourceTransactionManager(dataSource));
        controller = new SalesAppOrderController(orders, orderUpdates, idempotency);
        pc = new OrderController(jdbc, new BillNoGenerator(jdbc), inventory, mock(WmsInboundService.class),
                opLog, dataScope, mock(FieldMasker.class), dayClose,
                mock(GoodsImportSupport.class), creator, updater, mock(SalesAppNotificationService.class));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
        Mockito.reset(inventory, approvals, opLog);
    }

    // ============ 改单 ============

    @Test
    void editOwnPendingSucceedsWithServerRepricingAndRelock() {
        String orderId = createOrder("APP-CREATE-1");

        // 请求体伪造业务员/仓库/价格/金额/单位，服务端一律忽略，按 JWT 身份 + 客户价重算
        Map<String, Object> request = updateRequest("UPD-1", orderId, 3, 2);
        request.put("salesman", "李四");
        request.put("salesmanCode", "S002");
        request.put("warehouseId", "W2");
        request.put("customerName", "伪造客户");
        @SuppressWarnings("unchecked")
        Map<String, Object> line = ((List<Map<String, Object>>) request.get("details")).get(0);
        line.put("goodsName", "伪造商品");
        line.put("unitId", "瓶");
        line.put("convertQty", 1);
        line.put("baseQty", 3);
        line.put("price", new BigDecimal("0.01"));
        line.put("amount", new BigDecimal("0.03"));

        ApiResponse<Map<String, Object>> updated = controller.update(request);
        assertThat(updated.code()).isEqualTo("0");
        assertThat(updated.data()).containsEntry("orderId", orderId).containsEntry("success", true)
                .containsEntry("status", "PENDING");
        assertThat((BigDecimal) updated.data().get("amount")).isEqualByComparingTo("102.00");

        Map<String, Object> head = jdbc.queryForMap("SELECT * FROM sales_order WHERE order_id=?", orderId);
        assertThat(head.get("SALESMAN")).isEqualTo("张三");
        assertThat(head.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(head.get("WAREHOUSE")).isEqualTo("华东仓");
        assertThat(head.get("CUSTOMER")).isEqualTo("客户一");
        assertThat(head.get("STATUS")).isEqualTo("PENDING");
        assertThat((BigDecimal) head.get("AMOUNT")).isEqualByComparingTo("102.00");
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat(detail.get("GOODS_NAME")).isEqualTo("饮用水");
        assertThat(detail.get("UNIT_NAME")).isEqualTo("箱");
        assertThat((BigDecimal) detail.get("QTY")).isEqualByComparingTo("3");
        assertThat((BigDecimal) detail.get("BASE_QTY")).isEqualByComparingTo("72");
        assertThat((BigDecimal) detail.get("PRICE")).isEqualByComparingTo("34");
        // 先整体释放旧占用，再整体锁定新数量
        verify(inventory).releaseLock(eq("APP-G1"), eq("华东仓"), sameValue("48"));
        verify(inventory).lockStock(eq("APP-G1"), eq("华东仓"), sameValue("72"));
        // 操作日志：主表 + 明细行改前改后快照
        verify(opLog).logUpdate(anyString(), anyString(), anyString(), anyString(),
                any(), any(), any(), any());
        assertThat(countByIdem("UPD-1")).isEqualTo(1);
    }

    @Test
    void editRejectsForeignWarehouseForeignSalesmanAndNonPending() {
        String orderId = createOrder("APP-CREATE-2");
        Mockito.clearInvocations(inventory);

        jdbc.update("UPDATE sales_order SET warehouse='城南仓' WHERE order_id=?", orderId);
        assertThatThrownBy(() -> controller.update(updateRequest("UPD-F1", orderId, 3, 2)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");
        assertThat(countByIdem("UPD-F1")).isZero();

        jdbc.update("UPDATE sales_order SET warehouse='华东仓', salesman='李四', salesman_code='S002' "
                + "WHERE order_id=?", orderId);
        assertThatThrownBy(() -> controller.update(updateRequest("UPD-F2", orderId, 3, 2)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");
        assertThat(countByIdem("UPD-F2")).isZero();

        jdbc.update("UPDATE sales_order SET salesman='张三', salesman_code='S001', status='APPROVED' "
                + "WHERE order_id=?", orderId);
        assertThatThrownBy(() -> controller.update(updateRequest("UPD-F3", orderId, 3, 2)))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("仅待审核销售订单允许编辑");
        assertThat(countByIdem("UPD-F3")).isZero();
        // 全部拒绝路径都不该动单据或库存锁
        verify(inventory, never()).releaseLock(anyString(), anyString(), any());
        verify(inventory, never()).lockStock(anyString(), anyString(), any());
        Map<String, Object> head = jdbc.queryForMap("SELECT * FROM sales_order WHERE order_id=?", orderId);
        assertThat((BigDecimal) head.get("AMOUNT")).isEqualByComparingTo("68.00");
    }

    @Test
    void editChecksAvailablePlusOwnLockAndRejectsShortage() {
        String orderId = createOrder("APP-CREATE-3");
        // 创建时的锁库/校验调用不算本次改单动作，清掉避免污染 never() 断言
        Mockito.clearInvocations(inventory);
        // 可用 60 + 本单已占用 min(48, 锁定量 48) = 48 → 上限 108；需求 6 箱 = 144 → 拒绝
        when(inventory.getAvailableQty("APP-G1", "华东仓")).thenReturn(new BigDecimal("60"));

        assertThatThrownBy(() -> controller.update(updateRequest("UPD-SHORT", orderId, 6, 2)))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("库存不足").hasMessageContaining("（含本单已占用 48");
        verify(inventory, never()).releaseLock(anyString(), anyString(), any());
        verify(inventory, never()).lockStock(anyString(), anyString(), any());
        assertThat(countByIdem("UPD-SHORT")).isZero();
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat((BigDecimal) detail.get("QTY")).isEqualByComparingTo("2");
    }

    @Test
    void editOverCreditStillNeedsApprovalBeforeChangingOrderOrLocks() {
        String orderId = createOrder("APP-CREATE-CREDIT");
        jdbc.update("UPDATE base_customer SET credit_limit=50 WHERE customer_code='C1'");
        Mockito.clearInvocations(inventory);
        when(approvals.requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any()))
                .thenThrow(new NeedApprovalException(ApprovalType.OVER_CREDIT, null, "需要超信用授权"))
                .thenReturn(ApprovalService.SOURCE_APPROVER);

        Map<String, Object> original = updateRequest("UPD-CREDIT", orderId, 2, 2);
        assertThatThrownBy(() -> controller.update(original))
                .isInstanceOf(NeedApprovalException.class);
        assertThat(countByIdem("UPD-CREDIT")).isZero();
        verify(inventory, never()).releaseLock(anyString(), anyString(), any());
        verify(inventory, never()).lockStock(anyString(), anyString(), any());

        Map<String, Object> approved = updateRequest("UPD-CREDIT", orderId, 2, 2);
        approved.put("approverAccount", "manager");
        approved.put("approverPassword", "never-store-this");
        ApiResponse<Map<String, Object>> updated = controller.update(approved);
        assertThat(updated.code()).isEqualTo("0");
        assertThat((BigDecimal) updated.data().get("amount")).isEqualByComparingTo("68.00");
        String responseBody = jdbc.queryForObject(
                "SELECT response_body FROM sys_idempotency WHERE client_request_id='UPD-CREDIT'",
                String.class);
        assertThat(responseBody).doesNotContain("never-store-this").doesNotContain("approverPassword");
        ApiResponse<Map<String, Object>> replay = controller.update(original);
        assertThat(replay.data().get("orderId")).isEqualTo(orderId);
        verify(approvals, times(2)).requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any());
    }

    @Test
    void editLowPriceStillNeedsApprovalThenReplaySameKeyWithCreds() {
        String orderId = createOrder("APP-CREATE-4");
        // 换成 1.8 元/瓶（客户价）低于最低售价 2 元 → 必须主管授权，改单不绕过低价红线
        when(approvals.requireApproval(eq(ApprovalType.LOW_PRICE), anyString(),
                any(), any(), any(), any()))
                .thenThrow(new NeedApprovalException(ApprovalType.LOW_PRICE, null, "需要低价销售授权"))
                .thenReturn(ApprovalService.SOURCE_APPROVER);

        Map<String, Object> original = updateRequest("UPD-APPROVAL", orderId, 1, 1);
        assertThatThrownBy(() -> controller.update(original))
                .isInstanceOf(NeedApprovalException.class);
        assertThat(countByIdem("UPD-APPROVAL")).isZero();
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat((BigDecimal) detail.get("PRICE")).isEqualByComparingTo("34");

        Map<String, Object> approved = updateRequest("UPD-APPROVAL", orderId, 1, 1);
        approved.put("approverAccount", "manager");
        approved.put("approverPassword", "never-store-this");
        ApiResponse<Map<String, Object>> updated = controller.update(approved);
        assertThat(updated.code()).isEqualTo("0");
        assertThat((BigDecimal) updated.data().get("amount")).isEqualByComparingTo("1.80");
        detail = jdbc.queryForMap("SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat((BigDecimal) detail.get("PRICE")).isEqualByComparingTo("1.80");
        assertThat((BigDecimal) detail.get("BASE_QTY")).isEqualByComparingTo("1");
        verify(inventory).releaseLock(eq("APP-G1"), eq("华东仓"), sameValue("48"));
        verify(inventory).lockStock(eq("APP-G1"), eq("华东仓"), sameValue("1"));
        // 授权密码只当次使用，不进幂等摘要与响应
        String requestHash = jdbc.queryForObject(
                "SELECT request_hash FROM sys_idempotency WHERE client_request_id='UPD-APPROVAL'",
                String.class);
        assertThat(requestHash).doesNotContain("never-store-this");
        String responseBody = jdbc.queryForObject(
                "SELECT response_body FROM sys_idempotency WHERE client_request_id='UPD-APPROVAL'",
                String.class);
        assertThat(responseBody).doesNotContain("never-store-this");

        // 原请求（无授权字段）同键重放命中缓存，不再触发第二次授权
        ApiResponse<Map<String, Object>> replay = controller.update(original);
        assertThat(replay.data().get("orderId")).isEqualTo(orderId);
        assertThat(count("sales_order_detail")).isEqualTo(1);
        verify(approvals, times(2)).requireApproval(any(), any(), any(), any(), any(), any());
    }

    @Test
    void updateIdempotentReplayAndConflict() {
        String orderId = createOrder("APP-CREATE-5");
        ApiResponse<Map<String, Object>> first = controller.update(updateRequest("UPD-IDEM", orderId, 3, 2));
        assertThat(first.code()).isEqualTo("0");
        assertThat((BigDecimal) first.data().get("amount")).isEqualByComparingTo("102.00");

        ApiResponse<Map<String, Object>> replay = controller.update(updateRequest("UPD-IDEM", orderId, 3, 2));
        assertThat(replay.data().get("orderId")).isEqualTo(orderId);
        assertThat(count("sales_order_detail")).isEqualTo(1);
        verify(inventory, times(1)).lockStock(eq("APP-G1"), eq("华东仓"), sameValue("72"));
        verify(inventory, times(1)).releaseLock(eq("APP-G1"), eq("华东仓"), sameValue("48"));

        Map<String, Object> conflict = updateRequest("UPD-IDEM", orderId, 4, 2);
        assertThatThrownBy(() -> controller.update(conflict))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请求内容不一致");
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat((BigDecimal) detail.get("QTY")).isEqualByComparingTo("3");
        assertThat((BigDecimal) detail.get("BASE_QTY")).isEqualByComparingTo("72");
    }

    @Test
    void failedUpdateRollsBackEverythingThroughTransactionTemplate() {
        String orderId = createOrder("APP-CREATE-6");
        doThrow(new IllegalStateException("模拟日志写入失败")).when(opLog).logUpdate(
                anyString(), anyString(), anyString(), anyString(), any(), any(), any(), any());

        assertThatThrownBy(() -> controller.update(updateRequest("UPD-ROLLBACK", orderId, 3, 2)))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("模拟日志写入失败");
        assertThat(countByIdem("UPD-ROLLBACK")).isZero();
        // 释放-重锁-改主表-重建明细全部在同一事务里，日志失败即整体回滚
        Map<String, Object> head = jdbc.queryForMap("SELECT * FROM sales_order WHERE order_id=?", orderId);
        assertThat((BigDecimal) head.get("AMOUNT")).isEqualByComparingTo("68.00");
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat((BigDecimal) detail.get("QTY")).isEqualByComparingTo("2");
        assertThat((BigDecimal) detail.get("BASE_QTY")).isEqualByComparingTo("48");
    }

    // ============ 撤单 ============

    @Test
    void closeReleasesLockAndRejectsReclose() {
        String orderId = createOrder("APP-CREATE-7");

        ApiResponse<Map<String, Object>> closed = controller.close(closeRequest("CLOSE-1", orderId));
        assertThat(closed.code()).isEqualTo("0");
        assertThat(closed.data()).containsEntry("status", "CLOSED").containsEntry("statusText", "已关闭")
                .containsEntry("success", true);
        assertThat((String) closed.data().get("effect")).contains("库存占用已释放");
        verify(inventory).releaseLock(eq("APP-G1"), eq("华东仓"), sameValue("48"));
        verify(inventory, times(1)).lockStock(anyString(), anyString(), any()); // 仅创建时锁了一次
        assertThat(jdbc.queryForObject(
                "SELECT status FROM sales_order WHERE order_id=?", String.class, orderId))
                .isEqualTo("CLOSED");

        assertThatThrownBy(() -> controller.close(closeRequest("CLOSE-2", orderId)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("订单状态不允许关闭");
    }

    @Test
    void closeApprovedOrderReleasesRemainingLock() {
        String orderId = createOrder("APP-CREATE-8");
        jdbc.update("UPDATE sales_order SET status='APPROVED' WHERE order_id=?", orderId);

        ApiResponse<Map<String, Object>> closed = controller.close(closeRequest("CLOSE-APPROVED", orderId));
        assertThat(closed.code()).isEqualTo("0");
        assertThat(closed.data().get("status")).isEqualTo("CLOSED");
        verify(inventory).releaseLock(eq("APP-G1"), eq("华东仓"), sameValue("48"));
    }

    @Test
    void closeAndEditRejectedOnceFulfillmentStarted() {
        String orderId = createOrder("APP-CREATE-9");
        String orderNo = jdbc.queryForObject(
                "SELECT order_no FROM sales_order WHERE order_id=?", String.class, orderId);
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,"
                + "bill_date,qty,amount,status) VALUES('OB1','SOB1',?,'客户一','华东仓',?,48,68,'PENDING')",
                orderNo, Date.valueOf(LocalDate.now()));

        assertThatThrownBy(() -> controller.close(closeRequest("CLOSE-OB", orderId)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已有出库单");
        assertThatThrownBy(() -> controller.update(updateRequest("UPD-OB", orderId, 3, 2)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("订单已有出库单，不允许修改");
        assertThat(jdbc.queryForObject(
                "SELECT status FROM sales_order WHERE order_id=?", String.class, orderId))
                .isEqualTo("PENDING");

        // 已审核出库（实际已出库）同样拒绝；不释放任何库存
        jdbc.update("UPDATE sales_outbound SET status='APPROVED' WHERE outbound_id='OB1'");
        jdbc.update("INSERT INTO sales_outbound_detail(detail_id,outbound_id,goods_code,goods_name,warehouse,"
                + "qty,price,amount) VALUES('OBD1','OB1','APP-G1','饮用水','华东仓',48,34,68)");
        assertThatThrownBy(() -> controller.close(closeRequest("CLOSE-OB2", orderId)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已有出库单");
        verify(inventory, never()).releaseLock(anyString(), anyString(), any());
    }

    // ============ PC 委托保持原行为 ============

    @Test
    void pcUpdateAndCloseDelegateKeepOriginalBehavior() {
        String orderId = createOrder("APP-CREATE-10");
        Mockito.clearInvocations(inventory);

        // PC 改单：信任请求体（价格/金额由内勤填写），deliveryType 缺省保持原单
        Map<String, Object> pcUpdate = new HashMap<>();
        pcUpdate.put("orderId", orderId);
        pcUpdate.put("customerName", "客户一");
        pcUpdate.put("customerCode", "C1");
        pcUpdate.put("salesman", "张三");
        pcUpdate.put("warehouseId", "华东仓");
        Map<String, Object> line = new HashMap<>();
        line.put("goodsCode", "APP-G1");
        line.put("goodsName", "饮用水");
        line.put("unitId", "箱");
        line.put("unitLevel", 2);
        line.put("convertQty", 24);
        line.put("qty", 2);
        line.put("baseQty", 48);
        line.put("price", new BigDecimal("34"));
        line.put("amount", new BigDecimal("68"));
        line.put("taxRate", "13%");
        line.put("salesAttribute", "正常");
        line.put("remark", "");
        pcUpdate.put("details", List.of(line));
        ApiResponse<Map<String, Object>> updated = pc.updateSales(pcUpdate);
        assertThat(updated.code()).isEqualTo("0");
        assertThat((BigDecimal) updated.data().get("amount")).isEqualByComparingTo("68.00");
        Map<String, Object> head = jdbc.queryForMap("SELECT * FROM sales_order WHERE order_id=?", orderId);
        assertThat(head.get("DELIVERY_TYPE")).isEqualTo("SELF_PICKUP");
        assertThat(head.get("BILL_DATE")).isEqualTo(Date.valueOf(LocalDate.now()));
        verify(inventory).releaseLock(eq("APP-G1"), eq("华东仓"), sameValue("48"));
        verify(inventory).lockStock(eq("APP-G1"), eq("华东仓"), sameValue("48"));

        // PC 关闭：成功 → 再关被状态机拒绝
        ApiResponse<Map<String, Object>> closed = pc.closeSales(Map.of("orderId", orderId));
        assertThat(closed.code()).isEqualTo("0");
        assertThat(closed.data().get("status")).isEqualTo("CLOSED");
        ApiResponse<Map<String, Object>> again = pc.closeSales(Map.of("orderId", orderId));
        assertThat(again.code()).isEqualTo("400");
        assertThat(again.message()).contains("订单状态不允许关闭");

        // PC 错误消息与历史一致
        ApiResponse<Map<String, Object>> noId = pc.updateSales(Map.of());
        assertThat(noId.code()).isEqualTo("400");
        assertThat(noId.message()).contains("缺少 orderId");
        ApiResponse<Map<String, Object>> missing = pc.updateSales(Map.of("orderId", "NOPE"));
        assertThat(missing.code()).isEqualTo("404");
        assertThat(missing.message()).contains("订单不存在");
    }

    // ============ 辅助 ============

    private String createOrder(String requestId) {
        ApiResponse<Map<String, Object>> created = controller.create(createRequest(requestId, 2, 2));
        assertThat(created.code()).isEqualTo("0");
        return String.valueOf(created.data().get("orderId"));
    }

    private Map<String, Object> createRequest(String requestId, int qty, int unitLevel) {
        Map<String, Object> line = new HashMap<>();
        line.put("goodsCode", "APP-G1");
        line.put("unitLevel", unitLevel);
        line.put("qty", qty);
        Map<String, Object> request = new HashMap<>();
        request.put("clientRequestId", requestId);
        request.put("customerCode", "C1");
        request.put("deliveryType", "SELF_PICKUP");
        request.put("expectedDeliveryDate", "2026-11-02");
        request.put("remark", "APP 真实开单测试");
        request.put("details", new ArrayList<>(List.of(line)));
        return request;
    }

    private Map<String, Object> updateRequest(String requestId, String orderId, int qty, int unitLevel) {
        Map<String, Object> line = new HashMap<>();
        line.put("goodsCode", "APP-G1");
        line.put("unitLevel", unitLevel);
        line.put("qty", qty);
        Map<String, Object> request = new HashMap<>();
        request.put("clientRequestId", requestId);
        request.put("orderId", orderId);
        request.put("customerCode", "C1");
        request.put("deliveryType", "SELF_PICKUP");
        request.put("remark", "APP 真实改单测试");
        request.put("details", new ArrayList<>(List.of(line)));
        return request;
    }

    private static Map<String, Object> closeRequest(String requestId, String orderId) {
        Map<String, Object> request = new HashMap<>();
        request.put("clientRequestId", requestId);
        request.put("orderId", orderId);
        return request;
    }

    private long count(String table) {
        Long count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return count == null ? 0 : count;
    }

    /** 幂等占位按 clientRequestId 计数（成功的 create 会永久留一条 COMPLETED，不能全表断言）。 */
    private long countByIdem(String requestId) {
        Long count = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sys_idempotency WHERE client_request_id = ?", Long.class, requestId);
        return count == null ? 0 : count;
    }

    /** BigDecimal 按数值匹配：DB 回读的 DECIMAL(18,2) 组合运算会产生 48.0000 这类尾零差异。 */
    private static BigDecimal sameValue(String value) {
        return org.mockito.ArgumentMatchers.argThat(a ->
                a instanceof BigDecimal b && b.compareTo(new BigDecimal(value)) == 0);
    }

    private void seed() {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        jdbc.update("UPDATE base_price_group SET enabled=TRUE WHERE price_group_code='PG01'");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code,"
                + "status,price_group_code) VALUES('C1','C1','客户一','张三','S001','NORMAL','PG01'),"
                + "('C2','C2','客户二','李四','S002','NORMAL','PG01')");
        String units = "["
                + "{\"unitName\":\"瓶\",\"convertQty\":1,\"standardPrice\":2,\"barcode\":\"B1\","
                + "\"enabled\":true,\"isSaleUnit\":true},"
                + "{\"unitName\":\"箱\",\"convertQty\":24,\"standardPrice\":36,\"barcode\":\"B24\","
                + "\"enabled\":true,\"isSaleUnit\":true},"
                + "{\"unitName\":\"托盘\",\"convertQty\":240,\"standardPrice\":300,"
                + "\"enabled\":true,\"isSaleUnit\":false}]";
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,"
                        + "min_sale_price,can_sale,status,unit_config,tax_rate) "
                        + "VALUES('APP-G1','APP-G1','饮用水','瓶',2,2,TRUE,'NORMAL',?,'13%')", units);
        jdbc.update("INSERT INTO base_price_group_item(id,goods_code,price_group_code,unit_level,price,is_active) "
                + "VALUES('PGI1','APP-G1','PG01',2,34,TRUE)");
        jdbc.update("INSERT INTO base_customer_price_adjust(adjust_id,adjust_no,customer_code,customer_name,"
                + "bill_date,effective_mode,status) VALUES('PA1','PA1','C1','客户一',CURRENT_DATE,'IMMEDIATE','APPROVED')");
        jdbc.update("INSERT INTO base_customer_price_item(id,customer_code,goods_code,unit_level,price,adjust_no,"
                + "is_active) VALUES('CPI1','C1','APP-G1',1,1.80,'PA1',TRUE)");
    }
}
