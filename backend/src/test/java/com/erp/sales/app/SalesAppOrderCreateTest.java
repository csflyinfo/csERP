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
import com.erp.sales.SalesOrderCreateService;
import com.erp.sales.SalesOrderUpdateService;
import com.erp.sales.SalesPriceService;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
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
import static org.mockito.ArgumentMatchers.isNull;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** APP 开单使用真实全量迁移和事务管理器；只替换库存服务与授权密码校验外部边界。 */
class SalesAppOrderCreateTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private InventoryCostService inventory;
    private ApprovalService approvals;
    private OperationLogService opLog;
    private SalesAppOrderController controller;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_order_" + DB_SEQ.incrementAndGet()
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
        approvals = mock(ApprovalService.class);
        opLog = mock(OperationLogService.class);
        SalesOrderCreateService creator = new SalesOrderCreateService(jdbc, new BillNoGenerator(jdbc),
                inventory, opLog, approvals, mock(GoodsImportSupport.class));
        SalesAppContext context = new SalesAppContext(jdbc);
        SalesAppCustomerService customers = new SalesAppCustomerService(
                jdbc, context, new DataScopeService(jdbc), mock(FieldMasker.class));
        SalesAppGoodsService goods = new SalesAppGoodsService(jdbc, context, customers,
                new DataScopeService(jdbc), mock(FieldMasker.class), new SalesPriceService(jdbc));
        SalesAppOrderDetailNormalizer normalizer = new SalesAppOrderDetailNormalizer(goods);
        SalesOrderUpdateService updater = new SalesOrderUpdateService(jdbc, inventory, opLog,
                mock(GoodsImportSupport.class), new BizDayCloseGuard(jdbc, new SysParamService(jdbc)),
                new DataScopeService(jdbc), creator);
        SalesAppOrderService orders = new SalesAppOrderService(context, customers, normalizer, creator);
        SalesAppOrderUpdateService orderUpdates = new SalesAppOrderUpdateService(context, customers,
                normalizer, updater);
        IdempotencyService idempotency = new IdempotencyService(jdbc, new ObjectMapper(),
                new DataSourceTransactionManager(dataSource));
        controller = new SalesAppOrderController(orders, orderUpdates, idempotency);
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
        Mockito.reset(inventory, approvals, opLog);
    }

    @Test
    void createsWithServerIdentityAuthoritativePriceBaseQuantityAndIdempotentReplay() {
        Map<String, Object> request = request("APP-IDEM-1", 2, 2);
        request.put("salesman", "李四");
        request.put("salesmanCode", "S002");
        request.put("warehouseId", "W2");
        request.put("customerName", "伪造客户");
        @SuppressWarnings("unchecked")
        Map<String, Object> line = ((List<Map<String, Object>>) request.get("details")).get(0);
        line.put("goodsName", "伪造商品");
        line.put("unitId", "瓶");
        line.put("convertQty", 1);
        line.put("baseQty", 2);
        line.put("price", new BigDecimal("0.01"));
        line.put("amount", new BigDecimal("0.02"));

        ApiResponse<Map<String, Object>> first = controller.create(request);
        assertThat(first.code()).isEqualTo("0");
        assertThat(first.data()).containsEntry("status", "PENDING")
                .containsEntry("warehouse", "华东仓").containsEntry("deliveryType", "SELF_PICKUP");
        assertThat((BigDecimal) first.data().get("amount")).isEqualByComparingTo("68.00");
        String orderId = String.valueOf(first.data().get("orderId"));

        Map<String, Object> head = jdbc.queryForMap("SELECT * FROM sales_order WHERE order_id=?", orderId);
        assertThat(head.get("SALESMAN")).isEqualTo("张三");
        assertThat(head.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(head.get("WAREHOUSE")).isEqualTo("华东仓");
        assertThat(head.get("CUSTOMER")).isEqualTo("客户一");
        assertThat((BigDecimal) head.get("AMOUNT")).isEqualByComparingTo("68.00");
        Map<String, Object> detail = jdbc.queryForMap(
                "SELECT * FROM sales_order_detail WHERE order_id=?", orderId);
        assertThat(detail.get("GOODS_NAME")).isEqualTo("饮用水");
        assertThat(detail.get("UNIT_NAME")).isEqualTo("箱");
        assertThat((BigDecimal) detail.get("QTY")).isEqualByComparingTo("2");
        assertThat((BigDecimal) detail.get("BASE_QTY")).isEqualByComparingTo("48");
        assertThat((BigDecimal) detail.get("PRICE")).isEqualByComparingTo("34");
        verify(inventory).lockStock(eq("APP-G1"), eq("华东仓"), eq(new BigDecimal("48")));

        ApiResponse<Map<String, Object>> replay = controller.create(request);
        assertThat(replay.data().get("orderId")).isEqualTo(orderId);
        assertThat(count("sales_order")).isEqualTo(1);
        assertThat(count("sys_idempotency")).isEqualTo(1);
        verify(inventory, times(1)).lockStock(anyString(), anyString(), any());

        Map<String, Object> conflict = request("APP-IDEM-1", 3, 2);
        assertThatThrownBy(() -> controller.create(conflict))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请求内容不一致");
        assertThat(count("sales_order")).isEqualTo(1);
    }

    @Test
    void rejectsShortageForeignCustomerAndNonSaleUnitWithoutCachingSuccess() {
        when(inventory.getAvailableQty("APP-G1", "华东仓")).thenReturn(new BigDecimal("47"));
        assertThatThrownBy(() -> controller.create(request("APP-SHORT", 2, 2)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("需基本单位 48");
        assertThat(count("sales_order")).isZero();
        assertThat(count("sys_idempotency")).isZero();

        Map<String, Object> foreign = request("APP-FOREIGN", 1, 1);
        foreign.put("customerCode", "C2");
        assertThatThrownBy(() -> controller.create(foreign))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");

        assertThatThrownBy(() -> controller.create(request("APP-UNIT", 1, 3)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不可销售或已停用");
        Map<String, Object> badQty = request("APP-QTY", 0, 1);
        assertThatThrownBy(() -> controller.create(badQty))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("必须大于 0");
        assertThat(count("sales_order")).isZero();
        assertThat(count("sys_idempotency")).isZero();
    }

    @Test
    void lowPriceApprovalRetriesWithoutPersistingPasswordAndThenReplaysOriginalRequest() {
        when(approvals.requireApproval(eq(ApprovalType.LOW_PRICE), anyString(),
                any(), any(), any(), any()))
                .thenThrow(new NeedApprovalException(ApprovalType.LOW_PRICE, null, "需要低价销售授权"))
                .thenReturn(ApprovalService.SOURCE_APPROVER);

        Map<String, Object> original = request("APP-APPROVAL", 1, 1);
        assertThatThrownBy(() -> controller.create(original))
                .isInstanceOf(NeedApprovalException.class);
        assertThat(count("sales_order")).isZero();
        assertThat(count("sys_idempotency")).isZero();

        Map<String, Object> approved = request("APP-APPROVAL", 1, 1);
        approved.put("approverAccount", "manager");
        approved.put("approverPassword", "never-store-this");
        ApiResponse<Map<String, Object>> created = controller.create(approved);
        assertThat(created.code()).isEqualTo("0");
        String responseBody = jdbc.queryForObject(
                "SELECT response_body FROM sys_idempotency WHERE client_request_id='APP-APPROVAL'",
                String.class);
        assertThat(responseBody).doesNotContain("never-store-this").doesNotContain("approverPassword");
        String requestHash = jdbc.queryForObject(
                "SELECT request_hash FROM sys_idempotency WHERE client_request_id='APP-APPROVAL'",
                String.class);
        assertThat(requestHash).doesNotContain("never-store-this");

        ApiResponse<Map<String, Object>> replay = controller.create(original);
        assertThat(replay.data().get("orderId")).isEqualTo(created.data().get("orderId"));
        assertThat(count("sales_order")).isEqualTo(1);
    }

    @Test
    void overCreditNeedsApprovalBeforeCreatingOrLockingThenReplaysOriginalRequest() {
        jdbc.update("UPDATE base_customer SET credit_limit=50 WHERE customer_code='C1'");
        when(approvals.requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any()))
                .thenThrow(new NeedApprovalException(ApprovalType.OVER_CREDIT, null, "需要超信用授权"))
                .thenReturn(ApprovalService.SOURCE_APPROVER);

        Map<String, Object> original = request("APP-CREDIT", 2, 2);
        assertThatThrownBy(() -> controller.create(original))
                .isInstanceOf(NeedApprovalException.class);
        assertThat(count("sales_order")).isZero();
        assertThat(count("sys_idempotency")).isZero();
        verify(inventory, times(0)).lockStock(anyString(), anyString(), any());

        Map<String, Object> approved = request("APP-CREDIT", 2, 2);
        approved.put("approverAccount", "manager");
        approved.put("approverPassword", "never-store-this");
        ApiResponse<Map<String, Object>> created = controller.create(approved);
        assertThat(created.code()).isEqualTo("0");
        verify(inventory).lockStock(eq("APP-G1"), eq("华东仓"), eq(new BigDecimal("48")));
        String responseBody = jdbc.queryForObject(
                "SELECT response_body FROM sys_idempotency WHERE client_request_id='APP-CREDIT'",
                String.class);
        assertThat(responseBody).doesNotContain("never-store-this").doesNotContain("approverPassword");

        ApiResponse<Map<String, Object>> replay = controller.create(original);
        assertThat(replay.data().get("orderId")).isEqualTo(created.data().get("orderId"));
        assertThat(count("sales_order")).isEqualTo(1);
        verify(approvals, times(2)).requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any());
    }

    @Test
    void overCreditCombinesExistingArWithThisOrderAndAllowsExactBoundary() {
        jdbc.update("UPDATE base_customer SET credit_limit=100 WHERE customer_code='C1'");
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                + "ar_amount,received_amount,unreceived_amount,due_date,status) "
                + "VALUES('AR-CREDIT-1','AR-CREDIT-1','SR-CREDIT-1','客户一','张三','S001',"
                + "32,0,32,CURRENT_DATE,'VERIFIED')");
        ApiResponse<Map<String, Object>> atLimit = controller.create(request("APP-CREDIT-AR-EQUAL", 2, 2));
        assertThat(atLimit.code()).isEqualTo("0");
        verify(approvals, times(0)).requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any());

        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                + "ar_amount,received_amount,unreceived_amount,due_date,status) "
                + "VALUES('AR-CREDIT-2','AR-CREDIT-2','SR-CREDIT-2','客户一','张三','S001',"
                + "1,0,1,CURRENT_DATE,'VERIFIED')");
        when(approvals.requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any())).thenThrow(
                new NeedApprovalException(ApprovalType.OVER_CREDIT, null, "需要超信用授权"));
        assertThatThrownBy(() -> controller.create(request("APP-CREDIT-AR-OVER", 2, 2)))
                .isInstanceOf(NeedApprovalException.class);
        assertThat(count("sales_order")).isEqualTo(1);
        assertThat(count("sys_idempotency")).isEqualTo(1);
        verify(inventory, times(1)).lockStock(anyString(), anyString(), any());
        verify(approvals).requireApproval(eq(ApprovalType.OVER_CREDIT), eq("sales.order"), anyString(),
                org.mockito.ArgumentMatchers.argThat(reason -> reason.contains("当前未收 33")
                        && reason.contains("本单 68") && reason.contains("应收未收 101")),
                any(), any());
    }

    @Test
    void overCreditBoundaryEqualsLimitDoesNotNeedApproval() {
        jdbc.update("UPDATE base_customer SET credit_limit=68 WHERE customer_code='C1'");
        ApiResponse<Map<String, Object>> created = controller.create(request("APP-CREDIT-LIMIT", 2, 2));
        assertThat(created.code()).isEqualTo("0");
        verify(approvals, times(0)).requireApproval(eq(ApprovalType.OVER_CREDIT), anyString(),
                any(), any(), any(), any());
    }

    @Test
    void rollsBackCreatedOrderAndDeletesReservationWhenBusinessActionFails() {
        doThrow(new IllegalStateException("模拟日志写入失败")).when(opLog).log(any(), any(), any(),
                anyString(), anyString(), anyString());
        assertThatThrownBy(() -> controller.create(request("APP-ROLLBACK", 1, 1)))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("模拟日志写入失败");
        assertThat(count("sales_order")).isZero();
        assertThat(count("sales_order_detail")).isZero();
        assertThat(count("sys_idempotency")).isZero();
    }

    private Map<String, Object> request(String requestId, int qty, int unitLevel) {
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

    private long count(String table) {
        Long count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return count == null ? 0 : count;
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
