package com.erp.sales.app;

import com.erp.base.GoodsImportSupport;
import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.approval.ApprovalService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.inventory.service.InventoryCostService;
import com.erp.sales.SalesPriceService;
import com.erp.sales.SalesReturnController;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import com.erp.wms.BinStockService;
import com.erp.wms.WmsInboundService;
import com.erp.wms.WmsWarehouseResolver;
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
import java.sql.Timestamp;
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
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/**
 * 管理通 APP 批二：业务员端销售退货（按单/按品）全链路。
 * 真实全量迁移 + 真实 WMS 收货/上架链，只替换库存成本、日志、总账、日结守卫外部边界。
 */
class SalesAppReturnFlowTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private InventoryCostService inventory;
    private SalesAppReturnController app;
    private SalesReturnController pc;
    private WmsInboundService wms;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_return_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seed();
        login("张三", "E1", "U1");

        inventory = mock(InventoryCostService.class);
        when(inventory.getCurrentCostPrice(anyString(), anyString())).thenReturn(new BigDecimal("5"));
        OperationLogService opLog = mock(OperationLogService.class);
        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        SalesAppContext context = new SalesAppContext(jdbc);
        SalesAppCustomerService customers = new SalesAppCustomerService(
                jdbc, context, new DataScopeService(jdbc), mock(FieldMasker.class));
        SalesAppReturnService returns = new SalesAppReturnService(jdbc, context, customers,
                new SalesPriceService(jdbc), billNos, opLog, new DataScopeService(jdbc));
        IdempotencyService idempotency = new IdempotencyService(jdbc, new ObjectMapper(),
                new DataSourceTransactionManager(dataSource));
        app = new SalesAppReturnController(returns, idempotency);

        SysParamService params = mock(SysParamService.class);
        when(params.getInt(anyString(), anyInt(), anyInt(), anyInt()))
                .thenAnswer(invocation -> invocation.getArgument(1));
        when(params.get(anyString(), anyString())).thenAnswer(invocation -> invocation.getArgument(1));
        pc = new SalesReturnController(jdbc, inventory, billNos, null, opLog,
                mock(GlHookService.class), new DataScopeService(jdbc), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), mock(GoodsImportSupport.class),
                new SalesAppNotificationService(jdbc, mock(com.erp.tms.service.GetuiPushClient.class)),
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));
        wms = new WmsInboundService(jdbc, billNos, params, null, inventory, pc,
                new WmsWarehouseResolver(jdbc), mock(com.erp.common.security.PermissionService.class),
                new BinStockService(jdbc));
        // 让 PC 推送仓库走真实 WMS 任务链（先建空 PC 控制器再注回，循环依赖用字段替换）
        pc = new SalesReturnController(jdbc, inventory, billNos, wms, opLog,
                mock(GlHookService.class), new DataScopeService(jdbc), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), mock(GoodsImportSupport.class),
                new SalesAppNotificationService(jdbc, mock(com.erp.tms.service.GetuiPushClient.class)),
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
        Mockito.reset(inventory);
    }

    // ========================================================================
    //  身份/归属/仓库伪造
    // ========================================================================

    @Test
    void serverDecidesIdentityWarehouseAndSourceOwnershipCannotBeForged() {
        Map<String, Object> request = byBill("APP-FORGE-1", "OB1",
                List.of(item("G1", 2, 2, "L1")));
        request.put("warehouseId", "W2");
        request.put("salesman", "李四");
        request.put("salesmanCode", "S002");
        request.put("customerName", "伪造客户");
        request.put("remark", "伪造备注");
        request.put("returnReason", "质量原因");

        ApiResponse<Map<String, Object>> created = app.create(request);
        assertThat(created.code()).isEqualTo("0");
        String applyNo = String.valueOf(created.data().get("applyNo"));
        Map<String, Object> head = jdbc.queryForMap("SELECT * FROM sales_return_apply WHERE apply_no=?", applyNo);
        assertThat(head.get("SALESMAN")).isEqualTo("张三");
        assertThat(head.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(head.get("WAREHOUSE")).isEqualTo("华东仓");
        assertThat(head.get("CUSTOMER_CODE")).isEqualTo("C1");
        assertThat(head.get("CUSTOMER_NAME")).isEqualTo("客户一");
        assertThat(head.get("STATUS")).isEqualTo("PENDING");
        assertThat(head.get("RETURN_TYPE")).isEqualTo("WAREHOUSE");
        assertThat(head.get("SOURCE_TYPE")).isEqualTo("BY_BILL");
        assertThat(head.get("CREATOR_EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(head.get("REMARK")).isEqualTo("伪造备注"); // 备注可写，身份字段不可写

        // 客户归属伪造：非本人客户
        Map<String, Object> foreign = byBill("APP-FORGE-2", "OB1", List.of(item("G1", 1, 2, "L1")));
        foreign.put("customerCode", "C2");
        assertThatThrownBy(() -> app.create(foreign))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");

        // 来源归属伪造：李四的发货单
        Map<String, Object> otherOwner = byBill("APP-FORGE-3", "OB-LI", List.of(item("G1", 1, 2, "LLI")));
        assertThatThrownBy(() -> app.create(otherOwner))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");

        // 客户不一致：张三名下但发货给客户二的单
        Map<String, Object> wrongCustomer = byBill("APP-FORGE-4", "OB-C2", List.of(item("G1", 1, 2, "LC2")));
        assertThatThrownBy(() -> app.create(wrongCustomer))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("来源发货单客户与所选客户不一致");

        // 超期单不可退（>30 天）
        Map<String, Object> overdue = byBill("APP-FORGE-5", "OB-OLD", List.of(item("G1", 1, 2, "LOLD")));
        assertThatThrownBy(() -> app.create(overdue))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已超过 30 天退货期限");
        assertThat(count("sales_return_apply")).isEqualTo(1);
    }

    // ========================================================================
    //  幂等
    // ========================================================================

    @Test
    void idempotentReplayReturnsFirstResponseAndDifferentPayloadRejected() {
        Map<String, Object> request = byBill("APP-IDEM-1", "OB1", List.of(item("G1", 1, 2, "L1")));
        ApiResponse<Map<String, Object>> first = app.create(request);
        String applyNo = String.valueOf(first.data().get("applyNo"));

        ApiResponse<Map<String, Object>> replay = app.create(request);
        assertThat(replay.code()).isEqualTo("0");
        assertThat(replay.data().get("applyNo")).isEqualTo(applyNo);
        assertThat(count("sales_return_apply")).isEqualTo(1);
        assertThat(count("sys_idempotency")).isEqualTo(1);

        Map<String, Object> conflict = byBill("APP-IDEM-1", "OB1", List.of(item("G1", 2, 2, "L1")));
        assertThatThrownBy(() -> app.create(conflict))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请求内容不一致");
        assertThat(count("sales_return_apply")).isEqualTo(1);

        // 失败不缓存：超退后重试同 key 可成（失败事务回滚不占幂等槽）
        Map<String, Object> failKey = byBill("APP-IDEM-2", "OB1", List.of(item("G1", 99, 2, "L1")));
        assertThatThrownBy(() -> app.create(failKey))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("超过可退数量");
        assertThat(count("sys_idempotency")).isEqualTo(1);
        Map<String, Object> retry = byBill("APP-IDEM-2", "OB1", List.of(item("G1", 1, 2, "L1")));
        assertThat(app.create(retry).code()).isEqualTo("0");
    }

    // ========================================================================
    //  按单退货：部分退 / 同商品不同源行 / 并发锁下的超退
    // ========================================================================

    @Test
    void byBillPartialReturnAndSameGoodsDifferentSourceLines() {
        // PC 同商品不同源行：V141 前被错误去重，现在允许（先走 PC，占 L1 1 箱、L2 1 箱）
        Map<String, Object> pcReq = new HashMap<>();
        pcReq.put("customer", "客户一");
        pcReq.put("warehouse", "华东仓");
        pcReq.put("returnReason", "质量原因");
        pcReq.put("details", List.of(
                new HashMap<>(Map.of("goodsCode", "G1", "goodsName", "饮用水", "unitName", "箱", "qty", 1, "price", 30,
                        "returnMode", "BY_BILL", "sourceOutboundNo", "OB1", "sourceDetailId", "L1")),
                new HashMap<>(Map.of("goodsCode", "G1", "goodsName", "饮用水", "unitName", "箱", "qty", 1, "price", 30,
                        "returnMode", "BY_BILL", "sourceOutboundNo", "OB1", "sourceDetailId", "L2"))));
        assertThat(pc.createReturnOrder(pcReq).code()).isEqualTo("0");
        // PC 同源行重复仍拒绝（单请求内同源行重复；跨请求续退同一源行是合法的部分退货）
        Map<String, Object> dupReq = new HashMap<>(pcReq);
        dupReq.put("details", List.of(
                new HashMap<>(Map.of("goodsCode", "G1", "goodsName", "饮用水", "unitName", "箱", "qty", 1, "price", 30,
                        "returnMode", "BY_BILL", "sourceOutboundNo", "OB1", "sourceDetailId", "L1")),
                new HashMap<>(Map.of("goodsCode", "G1", "goodsName", "饮用水", "unitName", "箱", "qty", 1, "price", 30,
                        "returnMode", "BY_BILL", "sourceOutboundNo", "OB1", "sourceDetailId", "L1"))));
        assertThatThrownBy(() -> pc.createReturnOrder(dupReq))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请勿重复添加");

        // 同商品不同源行（L1 剩 1 箱、L2 剩 2 箱）允许同单退；同源行单请求重复 → 拒绝
        ApiResponse<Map<String, Object>> both = app.create(byBill("APP-BILL-1", "OB1",
                List.of(item("G1", 1, 2, "L1"), item("G1", 2, 2, "L2"))));
        assertThat(both.code()).isEqualTo("0");
        String applyNo = String.valueOf(both.data().get("applyNo"));
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_return_apply_detail WHERE apply_id=(SELECT apply_id FROM sales_return_apply WHERE apply_no=?) "
                        + "AND source_detail_id='L1' ORDER BY detail_id DESC LIMIT 1", applyNo);
        assertThat((BigDecimal) detail.get("QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) detail.get("BASE_QTY")).isEqualByComparingTo("24");
        assertThat((BigDecimal) detail.get("CONVERT_QTY")).isEqualByComparingTo("24");
        assertThat(detail.get("UNIT_LEVEL")).isEqualTo(2);
        assertThat((BigDecimal) detail.get("RETURNABLE_QTY")).isEqualByComparingTo("1");

        assertThatThrownBy(() -> app.create(byBill("APP-BILL-2", "OB1",
                List.of(item("G1", 1, 2, "L1B"), item("G1", 1, 2, "L1B")))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请勿重复添加");

        // 超退：L1 已被占满（PC 1 + APP-BILL-1 1）
        assertThatThrownBy(() -> app.create(byBill("APP-BILL-3", "OB1", List.of(item("G1", 2, 2, "L1")))))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("退货数量 2").hasMessageContaining("超过可退数量 0");

        // 剩余额度可再退（部分退 + 续退到同商品另一源行 L1B）
        ApiResponse<Map<String, Object>> again = app.create(byBill("APP-BILL-4", "OB1", List.of(item("G1", 1, 2, "L1B"))));
        assertThat(again.code()).isEqualTo("0");
        assertThatThrownBy(() -> app.create(byBill("APP-BILL-5", "OB1", List.of(item("G1", 2, 2, "L1B")))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("超过可退数量 1");
    }

    // ========================================================================
    //  按品退货：权威价 / 改价原因 / 行原因 / 负价
    // ========================================================================

    @Test
    void byGoodsAuthoritativePriceAdjustReasonLineReasonAndNegativePrice() {
        Map<String, Object> request = byGoods("APP-GOODS-1", List.of(Map.of(
                "goodsCode", "G2", "unitLevel", 1, "qty", 3)));
        ApiResponse<Map<String, Object>> created = app.create(request);
        assertThat(created.code()).isEqualTo("0");
        String applyNo = String.valueOf(created.data().get("applyNo"));
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_return_apply_detail WHERE apply_id=(SELECT apply_id FROM sales_return_apply WHERE apply_no=?)",
                applyNo);
        assertThat((BigDecimal) detail.get("PRICE")).isEqualByComparingTo("10"); // 权威价 = 商品标价
        assertThat(detail.get("EXCEPTION_FLAG")).isNull();

        // 改价必须带原因
        assertThatThrownBy(() -> app.create(byGoods("APP-GOODS-2", List.of(Map.of(
                "goodsCode", "G2", "unitLevel", 1, "qty", 1, "price", 8)))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("修改退货价格必须填写调整原因");

        // 改价 + 原因 + 行原因落库
        ApiResponse<Map<String, Object>> adjusted = app.create(byGoods("APP-GOODS-3", List.of(Map.of(
                "goodsCode", "G2", "unitLevel", 1, "qty", 1, "price", 8,
                "priceAdjustReason", "外包装破损折价", "lineReason", "客户反馈桶身划痕"))));
        assertThat(adjusted.code()).isEqualTo("0");
        Map<String, Object> adjustedRow = jdbc.queryForMap(
                "SELECT * FROM sales_return_apply_detail WHERE apply_id=(SELECT apply_id FROM sales_return_apply WHERE apply_no=?)",
                adjusted.data().get("applyNo"));
        assertThat((BigDecimal) adjustedRow.get("PRICE")).isEqualByComparingTo("8");
        assertThat(adjustedRow.get("PRICE_ADJUST_REASON")).isEqualTo("外包装破损折价");
        assertThat(adjustedRow.get("LINE_REASON")).isEqualTo("客户反馈桶身划痕");
        assertThat(adjustedRow.get("REMARK")).isEqualTo("客户反馈桶身划痕");

        // 负价拒绝
        assertThatThrownBy(() -> app.create(byGoods("APP-GOODS-4", List.of(Map.of(
                "goodsCode", "G2", "unitLevel", 1, "qty", 1, "price", -1,
                "priceAdjustReason", "倒贴")))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("退货价格不能为负数");

        // 非销售商品（兑换物）允许按品退（退货准入不复制 can_sale）
        ApiResponse<Map<String, Object>> exchange = app.create(byGoods("APP-GOODS-5", List.of(Map.of(
                "goodsCode", "G3", "unitLevel", 1, "qty", 2))));
        assertThat(exchange.code()).isEqualTo("0");
        // 兑换物无历史出库 → 异常标记但仍在 PENDING 待后台审核
        assertThat(exchange.data().get("status")).isEqualTo("PENDING");
        assertThat(exchange.data().get("exceptionFlag")).isEqualTo("NO_HISTORY");
    }

    // ========================================================================
    //  按品异常：超期 / 超量 / 无历史 → 只标记不拒绝
    // ========================================================================

    @Test
    void byGoodsAnomaliesMarkedButStillPendingForBackendReview() {
        // 无历史（G3 从未出库）
        ApiResponse<Map<String, Object>> noHistory = app.create(byGoods("APP-ANOM-1", List.of(Map.of(
                "goodsCode", "G3", "unitLevel", 1, "qty", 1))));
        assertThat(noHistory.data().get("exceptionFlag")).isEqualTo("NO_HISTORY");
        assertThat(String.valueOf(noHistory.data().get("exceptionReason"))).contains("无历史出库记录");

        // 超期（G4 只有 40 天前的出库）
        ApiResponse<Map<String, Object>> overAge = app.create(byGoods("APP-ANOM-2", List.of(Map.of(
                "goodsCode", "G4", "unitLevel", 1, "qty", 1))));
        assertThat(overAge.data().get("exceptionFlag")).isEqualTo("OVER_AGE");
        assertThat(String.valueOf(overAge.data().get("exceptionReason"))).contains("超过 30 天");

        // 正常量（G1 期限内历史 120 基本单位，退 5 箱 = 120 基本单位 = 历史上限，无异常）
        // 先建正常单：超量判定要扣掉已占用（含本测试早先的 PENDING 单）
        ApiResponse<Map<String, Object>> normal = app.create(byGoods("APP-ANOM-4", List.of(Map.of(
                "goodsCode", "G1", "unitLevel", 2, "qty", 5))));
        assertThat(normal.data().get("exceptionFlag")).isEqualTo("");

        // 超量（正常单占满 120 基本单位后，退 6 箱 = 144 超限）
        ApiResponse<Map<String, Object>> overLimit = app.create(byGoods("APP-ANOM-3", List.of(Map.of(
                "goodsCode", "G1", "unitLevel", 2, "qty", 6))));
        assertThat(overLimit.data().get("exceptionFlag")).isEqualTo("OVER_LIMIT");
        assertThat(normal.data().get("exceptionReason")).isEqualTo("");

        // 全部异常单仍 PENDING，未推仓、未生成入库单（审批前不能动库存）
        for (String no : List.of(String.valueOf(noHistory.data().get("applyNo")),
                String.valueOf(overAge.data().get("applyNo")), String.valueOf(overLimit.data().get("applyNo")))) {
            Map<String, Object> head = jdbc.queryForMap("SELECT status,logistics_status,inbound_generated FROM sales_return_apply WHERE apply_no=?", no);
            assertThat(head.get("STATUS")).isEqualTo("PENDING");
            assertThat(head.get("LOGISTICS_STATUS")).isEqualTo("未安排");
            assertThat(head.get("INBOUND_GENERATED")).isEqualTo(false);
        }
        assertThat(count("sales_return_inbound")).isZero();

        // 异常单确认后可推仓（后台审核放行后走正常链）
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(String.valueOf(overLimit.data().get("applyNo")), ""));
        Map<String, Object> pushed = pc.pushWarehouse(
                new SalesReturnController.AuditRequest(String.valueOf(overLimit.data().get("applyNo")), "")).data();
        assertThat(pushed.get("logisticsStatus")).isEqualTo("已推送仓库");
    }

    // ========================================================================
    //  多单位：贯穿申请 → 生成入库 → WMS 实收 → 库存（基本单位）→ 金额
    // ========================================================================

    @Test
    void multiUnitBaseQuantityThroughFullWmsChainAndActualInboundAmounts() {
        ApiResponse<Map<String, Object>> created = app.create(byBill("APP-MU-1", "OB1", List.of(item("G1", 2, 2, "L1"))));
        String applyNo = String.valueOf(created.data().get("applyNo"));
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(applyNo, ""));

        // 未入库不可审核（实际入库才计退货业绩）
        assertThatThrownBy(() -> pc.auditReturnOrder(new SalesReturnController.AuditRequest(applyNo, "")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("尚未入库");

        ApiResponse<Map<String, Object>> pushed = pc.pushWarehouse(new SalesReturnController.AuditRequest(applyNo, ""));
        String inboundNo = String.valueOf(pushed.data().get("inboundNo"));
        Map<String, Object> sriHead = jdbc.queryForMap("SELECT * FROM sales_return_inbound WHERE inbound_no=?", inboundNo);
        assertThat((BigDecimal) sriHead.get("QTY")).isEqualByComparingTo("2"); // 申请 2 箱
        assertThat((BigDecimal) sriHead.get("AMOUNT")).isEqualByComparingTo("60");

        String taskId = jdbc.queryForObject(
                "SELECT task_id FROM wms_inbound_task WHERE source_order_no=? AND inbound_type='SALES_RETURN'",
                String.class, inboundNo);
        String taskLineId = jdbc.queryForObject(
                "SELECT detail_id FROM wms_inbound_task_detail WHERE task_id=?", String.class, taskId);

        // PDA 实收 1 箱（部分入库）→ 上架 → 自动审核回库
        wms.receive(taskLineId, new BigDecimal("1"), "B1", LocalDate.of(2026, 10, 1), null, null, "仓管");
        wms.finishReceive(taskId, "仓管");
        String putawayId = jdbc.queryForObject(
                "SELECT putaway_id FROM wms_putaway_task WHERE inbound_task_id=?", String.class, taskId);
        wms.confirmPutaway(putawayId, "A1", "仓管");

        // SRI 行/头金额按实收重算
        Map<String, Object> sriDetail = jdbc.queryForMap("SELECT * FROM sales_return_inbound_detail WHERE inbound_id=?", sriHead.get("INBOUND_ID"));
        assertThat((BigDecimal) sriDetail.get("QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) sriDetail.get("AMOUNT")).isEqualByComparingTo("30");
        Map<String, Object> sriHeadAfter = jdbc.queryForMap("SELECT * FROM sales_return_inbound WHERE inbound_no=?", inboundNo);
        assertThat((BigDecimal) sriHeadAfter.get("QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) sriHeadAfter.get("AMOUNT")).isEqualByComparingTo("30");

        // 库存按基本单位回库：1 箱 = 24 瓶
        verify(inventory).purchaseInbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B1"),
                baseQty("24"), baseQty("5"), eq(inboundNo), eq(LocalDate.of(2026, 10, 1)));

        // 退货单回写实际入库数量/金额（自提到仓：退货数量 = 入库数量）
        Map<String, Object> applyHead = jdbc.queryForMap("SELECT * FROM sales_return_apply WHERE apply_no=?", applyNo);
        assertThat((BigDecimal) applyHead.get("RETURN_QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) applyHead.get("RETURN_AMOUNT")).isEqualByComparingTo("30");
        assertThat((BigDecimal) applyHead.get("INBOUND_QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) applyHead.get("INBOUND_AMOUNT")).isEqualByComparingTo("30");
        assertThat(applyHead.get("LOGISTICS_STATUS")).isEqualTo("已入库");

        // 审核写负向应收：金额与实际入库一致，税额按入库单实收倒算
        clearInvocations(inventory);
        ApiResponse<Map<String, Object>> audited = pc.auditReturnOrder(new SalesReturnController.AuditRequest(applyNo, ""));
        assertThat(audited.data().get("status")).isEqualTo("APPROVED");
        Map<String, Object> ar = jdbc.queryForMap("SELECT * FROM fin_ar WHERE source_bill=?", applyNo);
        assertThat((BigDecimal) ar.get("AR_AMOUNT")).isEqualByComparingTo("-30.00");
        // 税额 = 30 × 13% / 1.13 = 3.45
        assertThat(String.valueOf(audited.data().get("effect"))).contains("税额 3.45");

        // 已审核后再回调：幂等跳过，不重复回库
        Map<String, Object> again = pc.auditFromWms(inboundNo, taskId, "仓管");
        assertThat(String.valueOf(again.get("effect"))).contains("幂等跳过");
        verify(inventory, never()).purchaseInbound(anyString(), anyString(), anyString(), anyString(),
                any(), any(), anyString(), any());
    }

    // ========================================================================
    //  整行未收 / 全不合格 → 按 0 回库，不按申请数
    // ========================================================================

    @Test
    void unreceivedOrAllUnqualifiedLinesDoNotStockBackApplyAmounts() {
        // 整行未收
        ApiResponse<Map<String, Object>> a = app.create(byBill("APP-ZERO-1", "OB1", List.of(item("G1", 1, 2, "L1"))));
        String applyNo = String.valueOf(a.data().get("applyNo"));
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(applyNo, ""));
        String inboundNo = String.valueOf(pc.pushWarehouse(
                new SalesReturnController.AuditRequest(applyNo, "")).data().get("inboundNo"));
        String taskId = jdbc.queryForObject(
                "SELECT task_id FROM wms_inbound_task WHERE source_order_no=? AND inbound_type='SALES_RETURN'",
                String.class, inboundNo);
        clearInvocations(inventory);
        pc.auditFromWms(inboundNo, taskId, "仓管"); // 未收直接过账（WMS_RECEIVE_WITHOUT_ORDER）
        Map<String, Object> sri = jdbc.queryForMap("SELECT * FROM sales_return_inbound WHERE inbound_no=?", inboundNo);
        assertThat((BigDecimal) sri.get("QTY")).isEqualByComparingTo("0");
        assertThat((BigDecimal) sri.get("AMOUNT")).isEqualByComparingTo("0");
        Map<String, Object> apply = jdbc.queryForMap("SELECT * FROM sales_return_apply WHERE apply_no=?", applyNo);
        assertThat((BigDecimal) apply.get("RETURN_QTY")).isEqualByComparingTo("0");
        assertThat((BigDecimal) apply.get("RETURN_AMOUNT")).isEqualByComparingTo("0");
        verify(inventory, never()).purchaseInbound(anyString(), anyString(), anyString(), anyString(),
                any(), any(), anyString(), any());

        // 全不合格（复检后 qualified_qty=0，必须按 0 回库而不是回退实收数）
        ApiResponse<Map<String, Object>> b = app.create(byBill("APP-ZERO-2", "OB1", List.of(item("G1", 2, 2, "L2"))));
        String applyNo2 = String.valueOf(b.data().get("applyNo"));
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(applyNo2, ""));
        String inboundNo2 = String.valueOf(pc.pushWarehouse(
                new SalesReturnController.AuditRequest(applyNo2, "")).data().get("inboundNo"));
        String taskId2 = jdbc.queryForObject(
                "SELECT task_id FROM wms_inbound_task WHERE source_order_no=? AND inbound_type='SALES_RETURN'",
                String.class, inboundNo2);
        String lineId2 = jdbc.queryForObject(
                "SELECT detail_id FROM wms_inbound_task_detail WHERE task_id=?", String.class, taskId2);
        wms.receive(lineId2, new BigDecimal("2"), "B2", LocalDate.of(2026, 10, 2), null, null, "仓管");
        jdbc.update("UPDATE wms_inbound_task_detail SET qualified_qty=0 WHERE detail_id=?", lineId2);
        clearInvocations(inventory);
        pc.auditFromWms(inboundNo2, taskId2, "仓管");
        Map<String, Object> sri2 = jdbc.queryForMap("SELECT * FROM sales_return_inbound WHERE inbound_no=?", inboundNo2);
        assertThat((BigDecimal) sri2.get("QTY")).isEqualByComparingTo("0");
        assertThat((BigDecimal) sri2.get("AMOUNT")).isEqualByComparingTo("0");
        Map<String, Object> apply2 = jdbc.queryForMap("SELECT * FROM sales_return_apply WHERE apply_no=?", applyNo2);
        assertThat((BigDecimal) apply2.get("RETURN_AMOUNT")).isEqualByComparingTo("0");
        verify(inventory, never()).purchaseInbound(anyString(), anyString(), anyString(), anyString(),
                any(), any(), anyString(), any());

        // 部分合格（qualified=1 优先于实收 2；L2 已退 2 只剩 1 可退，改用未占用的 L1B）
        ApiResponse<Map<String, Object>> c = app.create(byBill("APP-ZERO-3", "OB1", List.of(item("G1", 2, 2, "L1B"))));
        String applyNo3 = String.valueOf(c.data().get("applyNo"));
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(applyNo3, ""));
        String inboundNo3 = String.valueOf(pc.pushWarehouse(
                new SalesReturnController.AuditRequest(applyNo3, "")).data().get("inboundNo"));
        String taskId3 = jdbc.queryForObject(
                "SELECT task_id FROM wms_inbound_task WHERE source_order_no=? AND inbound_type='SALES_RETURN'",
                String.class, inboundNo3);
        String lineId3 = jdbc.queryForObject(
                "SELECT detail_id FROM wms_inbound_task_detail WHERE task_id=?", String.class, taskId3);
        wms.receive(lineId3, new BigDecimal("2"), "B2", LocalDate.of(2026, 10, 2), null, null, "仓管");
        jdbc.update("UPDATE wms_inbound_task_detail SET qualified_qty=1 WHERE detail_id=?", lineId3);
        clearInvocations(inventory);
        pc.auditFromWms(inboundNo3, taskId3, "仓管");
        Map<String, Object> sri3 = jdbc.queryForMap("SELECT * FROM sales_return_inbound WHERE inbound_no=?", inboundNo3);
        assertThat((BigDecimal) sri3.get("QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) sri3.get("AMOUNT")).isEqualByComparingTo("30");
        verify(inventory).purchaseInbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B2"),
                baseQty("24"), baseQty("5"), eq(inboundNo3), any());
    }

    // ========================================================================
    //  WMS 任务仓库必须生效
    // ========================================================================

    @Test
    void wmsTaskWarehouseOverridesPrefilledLineWarehouse() {
        ApiResponse<Map<String, Object>> created = app.create(byBill("APP-WH-1", "OB1", List.of(item("G1", 1, 2, "L1"))));
        String applyNo = String.valueOf(created.data().get("applyNo"));
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(applyNo, ""));
        String inboundNo = String.valueOf(pc.pushWarehouse(
                new SalesReturnController.AuditRequest(applyNo, "")).data().get("inboundNo"));
        String taskId = jdbc.queryForObject(
                "SELECT task_id FROM wms_inbound_task WHERE source_order_no=? AND inbound_type='SALES_RETURN'",
                String.class, inboundNo);
        // 行级仓库被 PC 预填成别的仓（多仓收货场景），任务仓库华东仓必须覆盖它
        jdbc.update("UPDATE sales_return_inbound_detail SET warehouse='华南仓' WHERE inbound_id=("
                + "SELECT inbound_id FROM sales_return_inbound WHERE inbound_no=?)", inboundNo);
        String lineId = jdbc.queryForObject(
                "SELECT detail_id FROM wms_inbound_task_detail WHERE task_id=?", String.class, taskId);
        wms.receive(lineId, new BigDecimal("1"), "B1", LocalDate.of(2026, 10, 1), null, null, "仓管");
        clearInvocations(inventory);
        pc.auditFromWms(inboundNo, taskId, "仓管");
        String wh = jdbc.queryForObject(
                "SELECT warehouse FROM sales_return_inbound_detail WHERE inbound_id=("
                        + "SELECT inbound_id FROM sales_return_inbound WHERE inbound_no=?)",
                String.class, inboundNo);
        assertThat(wh).isEqualTo("华东仓");
        verify(inventory).purchaseInbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B1"),
                baseQty("24"), baseQty("5"), eq(inboundNo), any());
    }

    // ========================================================================
    //  PENDING 撤回释放额度 / 非 PENDING 不可撤回
    // ========================================================================

    @Test
    void cancelReleasesQuotaAndOnlyPendingCancellable() {
        ApiResponse<Map<String, Object>> created = app.create(byBill("APP-CANCEL-1", "OB1", List.of(item("G1", 1, 2, "L1"))));
        String applyNo = String.valueOf(created.data().get("applyNo"));

        // 撤回后额度释放，可再次退同一源行
        ApiResponse<Map<String, Object>> cancelled = app.cancel(Map.of("applyNo", applyNo));
        assertThat(cancelled.data().get("status")).isEqualTo("CANCELLED");
        assertThat(cancelled.data().get("allowedActions")).isEqualTo(List.of());
        assertThat(jdbc.queryForObject("SELECT cancel_user FROM sales_return_apply WHERE apply_no=?",
                String.class, applyNo)).isEqualTo("张三");
        ApiResponse<Map<String, Object>> again = app.create(byBill("APP-CANCEL-2", "OB1", List.of(item("G1", 1, 2, "L1"))));
        assertThat(again.code()).isEqualTo("0");

        // 已确认不可撤回
        pc.confirmReturnOrder(new SalesReturnController.AuditRequest(String.valueOf(again.data().get("applyNo")), ""));
        assertThatThrownBy(() -> app.cancel(Map.of("applyNo", again.data().get("applyNo"))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("仅待确认");
    }

    // ========================================================================
    //  列表 / 详情 / 状态计数 / 归属隔离
    // ========================================================================

    @Test
    void pageStatusCountsDetailTimelineAndOwnershipIsolation() {
        ApiResponse<Map<String, Object>> created = app.create(byBill("APP-PAGE-1", "OB1", List.of(item("G1", 1, 2, "L1"))));
        String applyNo = String.valueOf(created.data().get("applyNo"));
        ApiResponse<Map<String, Object>> second = app.create(byGoods("APP-PAGE-2", List.of(Map.of(
                "goodsCode", "G2", "unitLevel", 1, "qty", 2))));
        app.cancel(Map.of("applyNo", second.data().get("applyNo")));

        PageResult<Map<String, Object>> page = app.page(new PageRequest(1, 10, null, null, Map.of())).data();
        assertThat(page.total()).isEqualTo(2);
        @SuppressWarnings("unchecked")
        Map<String, Long> statusCounts = (Map<String, Long>) page.summary().get("statusCounts");
        assertThat(statusCounts.get("PENDING")).isEqualTo(1);
        assertThat(statusCounts.get("CANCELLED")).isEqualTo(1);
        assertThat(statusCounts.get("APPROVED")).isZero();
        assertThat(page.summary().get("all")).isEqualTo(2L);
        Map<String, Object> row = page.records().stream()
                .filter(r -> applyNo.equals(r.get("applyNo"))).findFirst().orElseThrow();
        assertThat(row.get("returnMode")).isEqualTo("BY_BILL");
        assertThat(row.get("statusText")).isEqualTo("待确认");

        // 按退货方式筛选（表头 source_type 可筛）
        PageResult<Map<String, Object>> byGoodsPage = app.page(new PageRequest(1, 10, null, null,
                Map.of("returnMode", "BY_GOODS"))).data();
        assertThat(byGoodsPage.total()).isEqualTo(1);

        // 状态 + 方式组合筛选：列表状态条件不得污染计数 SQL 的参数。
        PageResult<Map<String, Object>> pendingByBill = app.page(new PageRequest(1, 10, null, null,
                Map.of("status", "PENDING", "returnMode", "BY_BILL"))).data();
        assertThat(pendingByBill.total()).isEqualTo(1);
        assertThat(pendingByBill.records().get(0).get("applyNo")).isEqualTo(applyNo);
        @SuppressWarnings("unchecked")
        Map<String, Long> filteredCounts = (Map<String, Long>) pendingByBill.summary().get("statusCounts");
        assertThat(filteredCounts.get("PENDING")).isEqualTo(1);
        assertThat(filteredCounts.get("CANCELLED")).isZero();
        assertThat(pendingByBill.summary().get("all")).isEqualTo(1L);

        // 详情 + 时间线
        Map<String, Object> detail = app.detail(Map.of("applyNo", applyNo)).data();
        assertThat(detail.get("allowedActions")).isEqualTo(
                List.of(Map.of("code", "CANCEL", "enabled", true, "reason", "")));
        assertThat(detail.get("returnReason")).isEqualTo("质量原因");
        assertThat(detail.get("exceptionFlag")).isEqualTo("");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> timeline = (List<Map<String, Object>>) detail.get("timeline");
        assertThat(timeline).hasSize(1);
        assertThat(timeline.get(0).get("code")).isEqualTo("APPLY");
        assertThat(timeline.get(0).get("title")).isEqualTo("申请提交");
        assertThat(timeline.get(0).get("subtitle").toString()).contains("退货申请已提交");
        assertThat(timeline.get(0).get("state")).isEqualTo("current");

        // 他人（李四）看不到张三的单
        login("李四", "E2", "U2");
        assertThatThrownBy(() -> app.detail(Map.of("applyNo", applyNo)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("销售退货单不存在");
        PageResult<Map<String, Object>> otherPage = app.page(new PageRequest(1, 10, null, null, Map.of())).data();
        assertThat(otherPage.total()).isZero();
    }

    // ========================================================================
    //  发货单列表 / 详情 / 商品列表
    // ========================================================================

    @Test
    void outboundPageDetailAndGoodsPageRespectScopeAndWindow() {
        PageResult<Map<String, Object>> page = app.outboundPage(new PageRequest(1, 10, null, null, Map.of())).data();
        // 张三本人 + 当前仓 + 归属客户（客户一/客户二都在其名下）：OB1、OB-C2、OB-OLD、OB-OLD4
        assertThat(page.total()).isEqualTo(4);
        List<String> nos = page.records().stream().map(r -> String.valueOf(r.get("outboundNo"))).toList();
        assertThat(nos).contains("OB1", "OB-C2", "OB-OLD", "OB-OLD4");
        assertThat(nos).doesNotContain("OB-LI"); // 李四的发货单不可见
        Map<String, Object> old = page.records().stream()
                .filter(r -> "OB-OLD".equals(r.get("outboundNo"))).findFirst().orElseThrow();
        assertThat(old.get("canReturn")).isEqualTo(false);
        assertThat(String.valueOf(old.get("disabledReason"))).contains("30 天");
        assertThat(((Number) old.get("sourceAgeDays")).longValue()).isGreaterThan(30);
        Map<String, Object> fresh = page.records().stream()
                .filter(r -> "OB1".equals(r.get("outboundNo"))).findFirst().orElseThrow();
        assertThat(fresh.get("canReturn")).isEqualTo(true);
        assertThat(fresh.get("customerCode")).isEqualTo("C1");
        assertThat(String.valueOf(fresh.get("goodsSummary"))).contains("饮用水");

        // 发货单详情：服务端重算可退量 + 多单位映射
        Map<String, Object> detail = app.outboundDetail(Map.of("outboundNo", "OB1")).data();
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> items = (List<Map<String, Object>>) detail.get("items");
        Map<String, Object> l1 = items.stream().filter(i -> "L1".equals(i.get("sourceDetailId"))).findFirst().orElseThrow();
        assertThat(l1.get("unitName")).isEqualTo("箱");
        assertThat(l1.get("unitLevel")).isEqualTo(2);
        assertThat((BigDecimal) l1.get("convertQty")).isEqualByComparingTo("24");
        assertThat((BigDecimal) l1.get("returnableQty")).isEqualByComparingTo("2");
        assertThat((BigDecimal) l1.get("price")).isEqualByComparingTo("30");

        // 商品列表：库存仅展示、单位带权威价、兑换物在列
        PageResult<Map<String, Object>> goods = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "keyword", "水"))).data();
        List<String> codes = goods.records().stream().map(r -> String.valueOf(r.get("goodsCode"))).toList();
        assertThat(codes).contains("G1", "G2").doesNotContain("G3");
        Map<String, Object> g1 = goods.records().stream()
                .filter(r -> "G1".equals(r.get("goodsCode"))).findFirst().orElseThrow();
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> units = (List<Map<String, Object>>) g1.get("units");
        Map<String, Object> boxUnit = units.stream().filter(u -> ((Integer) u.get("unitLevel")) == 2)
                .findFirst().orElseThrow();
        assertThat((BigDecimal) boxUnit.get("price")).isEqualByComparingTo("30"); // 价格组权威价
        assertThat(String.valueOf(g1.get("stockDisplay"))).contains("瓶");

        // 客户必填
        assertThatThrownBy(() -> app.goodsPage(new PageRequest(1, 10, null, null, Map.of())))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请先选择客户");
    }

    // ========================================================================
    //  按品退货筛选：分类树 / 父分类后代 / 多品牌 / 旧参数兼容 / inStock 修复
    // ========================================================================

    @Test
    void returnGoodsFiltersCategoriesBrandsAndStockFiltering() {
        jdbc.update("INSERT INTO base_category(category_id,category_code,category_name,parent_id,parent_code,status) "
                + "VALUES('RC1','R-DRINK','饮料',NULL,NULL,'NORMAL'),"
                + "('RC2','R-DRINK-W','矿泉水','RC1','R-DRINK','NORMAL'),"
                + "('RC3','R-GIFT','礼盒',NULL,NULL,'NORMAL')");
        jdbc.update("UPDATE base_goods SET category_name='饮料', brand_name='品牌A' WHERE goods_code='G1'");
        jdbc.update("UPDATE base_goods SET category_name='矿泉水', brand_name='品牌A' WHERE goods_code='G2'");
        jdbc.update("UPDATE base_goods SET category_name='礼盒', brand_name='品牌B' WHERE goods_code='G3'");
        jdbc.update("UPDATE base_goods SET category_name='矿泉水', brand_name='品牌B' WHERE goods_code='G4'");

        // 筛选条件：平铺字段保留，新增真实档案两级分类树；兑换物（goods_type='4'）在列
        Map<String, Object> filters = app.goodsFilters(Map.of("customerCode", "C1")).data();
        assertThat(filters.get("categories")).asList().contains("饮料", "矿泉水", "礼盒");
        assertThat(filters.get("brands")).asList().contains("品牌A", "品牌B");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> tree = (List<Map<String, Object>>) filters.get("categoryTree");
        assertThat(tree).extracting(n -> n.get("categoryName")).containsExactlyInAnyOrder("饮料", "礼盒");
        Map<String, Object> drink = tree.stream()
                .filter(n -> "饮料".equals(n.get("categoryName"))).findFirst().orElseThrow();
        assertThat((List<?>) drink.get("children")).extracting(c -> ((Map<String, Object>) c).get("categoryName"))
                .containsExactly("矿泉水");
        assertThat((List<?>) tree.stream().filter(n -> "礼盒".equals(n.get("categoryName")))
                .findFirst().orElseThrow().get("children")).isEmpty();
        assertThatThrownBy(() -> app.goodsFilters(Map.of()))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请先选择客户");

        // 父分类展开后代筛选：categoryNames 数组精确 IN
        PageResult<Map<String, Object>> child = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "categoryNames", List.of("矿泉水")))).data();
        assertThat(child.records()).extracting(r -> r.get("goodsCode")).containsExactly("G2", "G4");
        PageResult<Map<String, Object>> expand = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "categoryNames", List.of("饮料", "矿泉水")))).data();
        assertThat(expand.records()).extracting(r -> r.get("goodsCode")).containsExactly("G1", "G2", "G4");
        // 旧参数兼容：categoryName 单值 + categoryCode
        PageResult<Map<String, Object>> legacyName = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "categoryName", "礼盒"))).data();
        assertThat(legacyName.records()).extracting(r -> r.get("goodsCode")).containsExactly("G3");
        PageResult<Map<String, Object>> legacyCode = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "categoryCode", "R-DRINK-W"))).data();
        assertThat(legacyCode.records()).extracting(r -> r.get("goodsCode")).containsExactly("G2", "G4");
        // 多品牌数组 + 旧单品牌兼容
        PageResult<Map<String, Object>> brands = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "brandNames", List.of("品牌B")))).data();
        assertThat(brands.records()).extracting(r -> r.get("goodsCode")).containsExactly("G3", "G4");
        PageResult<Map<String, Object>> legacyBrand = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "brand", "品牌A"))).data();
        assertThat(legacyBrand.records()).extracting(r -> r.get("goodsCode")).containsExactly("G1", "G2");

        // G1 华东仓有货；G2 两条批次合计为 0；G3 余额行为 0；G4 只有城南仓库存。
        jdbc.update("INSERT INTO inv_stock_balance(balance_id,goods_code,goods_name,warehouse,physical_qty,"
                + "locked_qty,frozen_qty,available_qty) VALUES('BS1','G1','饮用水','华东仓',10,0,0,10),"
                + "('BS2','G3','兑换物','华东仓',0,0,0,0),"
                + "('BS3','G4','礼品盒','城南仓',5,0,0,5),"
                + "('BS4','G2','商品二','华东仓',4,0,0,4),"
                + "('BS5','G2','商品二','华东仓',0,4,0,-4)");
        PageResult<Map<String, Object>> hasStock = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "inStock", true))).data();
        assertThat(hasStock.records()).extracting(r -> r.get("goodsCode")).containsExactly("G1");
        assertThat(hasStock.total()).isEqualTo(1);
        PageResult<Map<String, Object>> noStock = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "inStock", false))).data();
        assertThat(noStock.records()).extracting(r -> r.get("goodsCode")).containsExactly("G2", "G3", "G4");
        assertThat(noStock.total()).isEqualTo(3);
        // inStock 缺省不过滤
        PageResult<Map<String, Object>> all = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1"))).data();
        assertThat(all.total()).isEqualTo(4);
    }

    // ========================================================================
    //  按品退货：历史标识 / 单位条码搜索 / 最近订单排序
    // ========================================================================

    @Test
    void returnGoodsPageHistoryMarkersUnitBarcodeSearchAndRecentOrderSorting() {
        jdbc.update("UPDATE base_goods SET simple_code='SC2' WHERE goods_code='G2'");
        jdbc.update("UPDATE base_goods SET unit_config="
                + "'[{\"unitName\":\"瓶\",\"convertQty\":1,\"standardPrice\":2,\"barcode\":\"B1\",\"enabled\":true,"
                + "\"isSaleUnit\":true},{\"unitName\":\"箱\",\"convertQty\":24,\"standardPrice\":36,\"barcode\":\"B24\","
                + "\"enabled\":true,\"isSaleUnit\":true}]' WHERE goods_code='G1'");
        LocalDate today = LocalDate.now();
        // 最近已审核订单：G1（本人/当前仓/当前客户）；G2 只有其他仓/其他业务员的（更近但不算）
        orderFor("SO1", "SO1", "G1", "C1", "客户一", "华东仓", "S001",
                today, Timestamp.valueOf(today.atTime(9, 0)));
        orderFor("SO2", "SO2", "G2", "C1", "客户一", "城南仓", "S001",
                today, Timestamp.valueOf(today.atTime(10, 0)));
        orderFor("SO3", "SO3", "G2", "C1", "客户一", "华东仓", "S002",
                today, Timestamp.valueOf(today.atTime(10, 0)));
        // 有效退货申请：G4 → hasReturned；G1 已撤回不算；G3 其他业务员的退货不算
        returnApply("RA1", "G4", "C1", "客户一", "华东仓", "S001", "PENDING");
        returnApply("RA2", "G1", "C1", "客户一", "华东仓", "S001", "CANCELLED");
        returnApply("RA3", "G3", "C1", "客户一", "华东仓", "S002", "PENDING");

        PageResult<Map<String, Object>> page = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1"))).data();
        // 排序同销售：最近订单优先（G1），未购商品在后按 goods_code
        assertThat(page.records()).extracting(r -> r.get("goodsCode")).containsExactly("G1", "G2", "G3", "G4");
        Map<String, Object> g1 = page.records().get(0);
        assertThat(g1.get("lastOrderedAt")).isEqualTo(today.atTime(9, 0).toString());
        assertThat(g1.get("hasSold")).isEqualTo(true);
        assertThat(g1.get("hasReturned")).isEqualTo(false);
        Map<String, Object> g2 = page.records().get(1);
        assertThat(g2.get("lastOrderedAt")).isNull();
        assertThat(g2.get("hasSold")).isEqualTo(false);
        Map<String, Object> g4 = page.records().get(3);
        assertThat(g4.get("hasReturned")).isEqualTo(true);
        assertThat(g4.get("hasSold")).isEqualTo(false);
        assertThat(page.records().get(2).get("hasReturned")).isEqualTo(false);

        // 单位条码 HID 查询（unit_config JSON 内条码）+ 简码搜索
        PageResult<Map<String, Object>> byUnitBarcode = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "keyword", "B24"))).data();
        assertThat(byUnitBarcode.records()).extracting(r -> r.get("goodsCode")).containsExactly("G1");
        PageResult<Map<String, Object>> bySimpleCode = app.goodsPage(new PageRequest(1, 10, null, null,
                Map.of("customerCode", "C1", "keyword", "SC2"))).data();
        assertThat(bySimpleCode.records()).extracting(r -> r.get("goodsCode")).containsExactly("G2");
    }

    // ========================================================================
    //  工具
    // ========================================================================

    private void login(String name, String employeeId, String userId) {
        CurrentUser.set(CurrentUser.of(userId, "sales", name, employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private static Map<String, Object> item(String goodsCode, int qty, int unitLevel, String sourceDetailId) {
        Map<String, Object> item = new HashMap<>();
        item.put("goodsCode", goodsCode);
        item.put("unitLevel", unitLevel);
        item.put("qty", qty);
        item.put("sourceDetailId", sourceDetailId);
        return item;
    }

    private static Map<String, Object> byBill(String requestId, String sourceOutboundNo, List<Map<String, Object>> items) {
        Map<String, Object> request = new HashMap<>();
        request.put("clientRequestId", requestId);
        request.put("returnMode", "BY_BILL");
        request.put("customerCode", "C1");
        request.put("sourceOutboundNo", sourceOutboundNo);
        request.put("returnReason", "质量原因");
        request.put("items", new ArrayList<>(items));
        return request;
    }

    private static Map<String, Object> byGoods(String requestId, List<Map<String, Object>> items) {
        Map<String, Object> request = new HashMap<>();
        request.put("clientRequestId", requestId);
        request.put("returnMode", "BY_GOODS");
        request.put("customerCode", "C1");
        request.put("returnReason", "质量原因");
        request.put("items", new ArrayList<>(items));
        return request;
    }

    private long count(String table) {
        Long count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return count == null ? 0 : count;
    }

    private static BigDecimal baseQty(String expected) {
        return argThat(actual -> actual != null && actual.compareTo(new BigDecimal(expected)) == 0);
    }

    private void orderFor(String id, String orderNo, String goodsCode, String customerCode, String customerName,
                          String warehouse, String salesmanCode, LocalDate billDate, Timestamp createTime) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,salesman_code,"
                        + "warehouse,bill_date,amount,status,create_time) VALUES(?,?,?,?,?, ?,?, ?,?,'APPROVED',?)",
                id, orderNo, customerCode, customerName,
                "S002".equals(salesmanCode) ? "李四" : "张三", salesmanCode, warehouse,
                Date.valueOf(billDate), new BigDecimal("1"), createTime);
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,qty,price,amount) "
                + "VALUES(?,?,?,?, '瓶', 1, 1, 1)", "D" + id, id, goodsCode, "测试商品");
    }

    private void returnApply(String applyId, String goodsCode, String customerCode, String customerName,
                             String warehouse, String salesmanCode, String status) {
        jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,customer_code,customer_name,warehouse,"
                        + "bill_date,qty,amount,return_reason,status,return_type,logistics_status,"
                        + "salesman,salesman_code,creator_name,creator_employee_id,source_type) "
                        + "VALUES(?,?,?,?,?,?,0,0,'质量原因',?,'WAREHOUSE','未安排',?,?,?,'E1','BY_GOODS')",
                applyId, applyId, customerCode, customerName, warehouse, Date.valueOf(LocalDate.now()),
                status, "S002".equals(salesmanCode) ? "李四" : "张三", salesmanCode, "张三");
        jdbc.update("INSERT INTO sales_return_apply_detail(detail_id,apply_id,goods_code,goods_name,qty,price,amount) "
                + "VALUES(?,?,?,?,1,1,1)", "RD" + applyId, applyId, goodsCode, "测试商品");
    }

    private void outbound(String id, String outboundNo, String customer, String salesman, String salesmanCode,
                          LocalDate billDate, List<Map<String, Object>> lines) {
        BigDecimal totalQty = lines.stream().map(l -> (BigDecimal) l.get("qty")).reduce(BigDecimal.ZERO, BigDecimal::add);
        BigDecimal totalAmount = lines.stream().map(l -> (BigDecimal) l.get("amount")).reduce(BigDecimal.ZERO, BigDecimal::add);
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,bill_date,"
                + "qty,amount,status,delivery_type,salesman,salesman_code) VALUES(?,?,?,?,?,?,?,?,'APPROVED','DELIVERY',?,?)",
                id, outboundNo, "SO-" + outboundNo, customer, "华东仓", Date.valueOf(billDate),
                totalQty, totalAmount, salesman, salesmanCode);
        for (Map<String, Object> line : lines) {
            jdbc.update("INSERT INTO sales_outbound_detail(detail_id,outbound_id,goods_code,goods_name,warehouse,"
                    + "unit_name,qty,price,amount,small_unit_name,small_unit_qty,batch_no,production_date) "
                    + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    line.get("detailId"), id, line.get("goodsCode"), line.get("goodsName"), "华东仓",
                    line.get("unitName"), line.get("qty"), line.get("price"), line.get("amount"),
                    line.get("smallUnitName"), line.get("smallUnitQty"), line.get("batchNo"),
                    line.get("productionDate"));
        }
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
        String units1 = "[{\"unitName\":\"瓶\",\"convertQty\":1,\"standardPrice\":2,\"enabled\":true,\"isSaleUnit\":true},"
                + "{\"unitName\":\"箱\",\"convertQty\":24,\"standardPrice\":36,\"enabled\":true,\"isSaleUnit\":true}]";
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,can_sale,"
                + "status,unit_config,tax_rate) VALUES('G1','G1','饮用水','瓶',2,TRUE,'NORMAL',?,'13%')", units1);
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,can_sale,"
                + "status,unit_config,tax_rate) VALUES('G2','G2','桶装水','桶',10,TRUE,'NORMAL',"
                + "'[{\"unitName\":\"桶\",\"convertQty\":1,\"enabled\":true,\"isSaleUnit\":true}]','0%')");
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,can_sale,"
                + "goods_type,status,unit_config,tax_rate) VALUES('G3','G3','兑换物','个',5,FALSE,'4','NORMAL',"
                + "'[{\"unitName\":\"个\",\"convertQty\":1,\"enabled\":true,\"isSaleUnit\":true}]','13%')");
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,can_sale,"
                + "status,unit_config,tax_rate) VALUES('G4','G4','礼品盒','盒',20,TRUE,'NORMAL',"
                + "'[{\"unitName\":\"盒\",\"convertQty\":1,\"enabled\":true,\"isSaleUnit\":true}]','13%')");
        jdbc.update("INSERT INTO base_price_group_item(id,goods_code,price_group_code,unit_level,price,is_active) "
                + "VALUES('PGI1','G1','PG01',2,30,TRUE)");
        jdbc.update("INSERT INTO base_customer_price_adjust(adjust_id,adjust_no,customer_code,customer_name,"
                + "bill_date,effective_mode,status) VALUES('PA1','PA1','C1','客户一',CURRENT_DATE,'IMMEDIATE','APPROVED')");
        jdbc.update("INSERT INTO base_customer_price_item(id,customer_code,goods_code,unit_level,price,adjust_no,"
                + "is_active) VALUES('CPI1','C1','G1',1,1.80,'PA1',TRUE)");

        LocalDate today = LocalDate.now();
        outbound("OB1", "OB1", "客户一", "张三", "S001", today, List.of(
                line("L1", "G1", "饮用水", "箱", 2, 30, "瓶", 48, "B1", today.minusDays(3)),
                line("L1B", "G1", "饮用水", "箱", 2, 30, "瓶", 48, "B1", today.minusDays(3)),
                line("L2", "G1", "饮用水", "箱", 3, 30, "瓶", 72, "B2", today.minusDays(2)),
                line("L3", "G2", "桶装水", "桶", 5, 10, null, null, null, null)));
        outbound("OB-C2", "OB-C2", "客户二", "张三", "S001", today, List.of(
                line("LC2", "G1", "饮用水", "箱", 1, 30, "瓶", 24, "B1", today.minusDays(1))));
        outbound("OB-LI", "OB-LI", "客户一", "李四", "S002", today, List.of(
                line("LLI", "G1", "饮用水", "箱", 1, 30, "瓶", 24, "B1", today.minusDays(1))));
        outbound("OB-OLD", "OB-OLD", "客户一", "张三", "S001", today.minusDays(40), List.of(
                line("LOLD", "G1", "饮用水", "箱", 1, 30, "瓶", 24, "B1", today.minusDays(41))));
        outbound("OB-OLD4", "OB-OLD4", "客户一", "张三", "S001", today.minusDays(40), List.of(
                line("LOLD4", "G4", "礼品盒", "盒", 2, 20, null, null, null, null)));
    }

    private static Map<String, Object> line(String detailId, String goodsCode, String goodsName, String unitName,
                                            int qty, int price, String smallUnitName, Integer smallUnitQty,
                                            String batchNo, LocalDate productionDate) {
        Map<String, Object> line = new HashMap<>();
        line.put("detailId", detailId);
        line.put("goodsCode", goodsCode);
        line.put("goodsName", goodsName);
        line.put("unitName", unitName);
        line.put("qty", new BigDecimal(qty));
        line.put("price", new BigDecimal(price));
        line.put("amount", new BigDecimal(qty * price));
        line.put("smallUnitName", smallUnitName);
        line.put("smallUnitQty", smallUnitQty == null ? null : new BigDecimal(smallUnitQty));
        line.put("batchNo", batchNo);
        line.put("productionDate", productionDate);
        return line;
    }
}
