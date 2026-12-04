package com.erp.sales;

import com.erp.base.GoodsImportSupport;
import com.erp.common.api.ApiResponse;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.approval.ApprovalService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.inventory.service.InventoryCostService;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import com.erp.tms.TmsDispatchController;
import com.erp.tms.service.TmsNotifyService;
import com.erp.wms.WmsInboundService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 真实 H2 + 控制器调用，验证配送方式沿订单→出库→发货透传及 TMS 双重自提拦截。 */
class SalesDeliveryTypeFlowTest {

    @Test
    void selfPickupFlowsThroughDocumentsAndCannotEnterDispatch() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_delivery_flow;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);
        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        InventoryCostService inventory = mock(InventoryCostService.class);
        when(inventory.getCurrentCostPrice(anyString(), anyString())).thenReturn(new BigDecimal("5"));
        OperationLogService opLog = mock(OperationLogService.class);

        jdbc.update("INSERT INTO base_employee (employee_id,employee_code,employee_name,status) VALUES ('E1','S001','业务员一','NORMAL')");
        jdbc.update("INSERT INTO base_customer (customer_id,customer_code,customer_name,salesman) VALUES ('C1','C001','客户一','业务员一')");

        ApprovalService approvals = mock(ApprovalService.class);
        GoodsImportSupport goodsImport = mock(GoodsImportSupport.class);
        SalesOrderCreateService createService = new SalesOrderCreateService(
                jdbc, billNos, inventory, opLog, approvals, goodsImport);
        SalesOrderUpdateService updateService = new SalesOrderUpdateService(jdbc, inventory, opLog,
                goodsImport, mock(BizDayCloseGuard.class), mock(DataScopeService.class), createService);
        OrderController orders = new OrderController(jdbc, billNos, inventory, mock(WmsInboundService.class),
                opLog, mock(DataScopeService.class), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), goodsImport, createService, updateService,
                mock(com.erp.sales.app.SalesAppNotificationService.class));
        RejectInboundController rejectInbounds = new RejectInboundController(jdbc, inventory, billNos,
                opLog, mock(DataScopeService.class), mock(FieldMasker.class), mock(BizDayCloseGuard.class));
        SalesReceiptController receipts = new SalesReceiptController(jdbc, billNos,
                rejectInbounds, opLog, mock(GlHookService.class),
                mock(DataScopeService.class), mock(FieldMasker.class), mock(BizDayCloseGuard.class),
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));
        SalesOutboundController outbounds = new SalesOutboundController(jdbc, inventory, receipts, billNos,
                opLog, mock(GlHookService.class), mock(ApprovalService.class), mock(DataScopeService.class),
                mock(FieldMasker.class), mock(BizDayCloseGuard.class));
        TmsDispatchController dispatch = new TmsDispatchController(jdbc, billNos,
                mock(TmsNotifyService.class), mock(SysParamService.class));

        String selfReceipt = createThroughReceipt(orders, outbounds, receipts, jdbc, "SELF_PICKUP");
        String deliveryReceipt = createThroughReceipt(orders, outbounds, receipts, jdbc, "DELIVERY");

        assertThat(jdbc.queryForList(
                "SELECT delivery_type FROM sales_order GROUP BY delivery_type ORDER BY delivery_type", String.class))
                .containsExactly("DELIVERY", "SELF_PICKUP");
        assertThat(jdbc.queryForObject(
                "SELECT delivery_type FROM sales_outbound WHERE source_order=(SELECT source_order_no FROM sales_receipt WHERE receipt_no=?)",
                String.class, selfReceipt)).isEqualTo("SELF_PICKUP");
        assertThat(jdbc.queryForObject("SELECT delivery_type FROM sales_receipt WHERE receipt_no=?",
                String.class, selfReceipt)).isEqualTo("SELF_PICKUP");
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM sales_receipt WHERE receipt_no=?",
                String.class, selfReceipt)).isEqualTo("S001");
        Map<String, Object> outboundOwnership = jdbc.queryForMap(
                "SELECT salesman, salesman_code FROM sales_outbound WHERE source_order=" +
                        "(SELECT source_order_no FROM sales_receipt WHERE receipt_no=?)", selfReceipt);
        assertThat(outboundOwnership.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(outboundOwnership.get("SALESMAN_CODE")).isEqualTo("S001");

        ApiResponse<Map<String, Object>> pool = dispatch.pool(Map.of());
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> poolReceipts = (List<Map<String, Object>>) pool.data().get("receipts");
        assertThat(poolReceipts).extracting(r -> r.get("receiptNo")).containsExactly(deliveryReceipt);
        assertThat(poolReceipts).extracting(r -> r.get("receiptNo")).doesNotContain(selfReceipt);

        Map<String, Object> directDispatch = new HashMap<>();
        directDispatch.put("driverId", "D1");
        directDispatch.put("driverName", "司机一");
        directDispatch.put("receiptNos", List.of(selfReceipt));
        assertThatThrownBy(() -> dispatch.create(directDispatch))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("发货单 " + selfReceipt + " 为客户自提，不能加入 TMS 派单");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM tms_dispatch", Integer.class)).isZero();
        assertThat(jdbc.queryForObject("SELECT dispatch_status FROM sales_receipt WHERE receipt_no=?",
                String.class, selfReceipt)).isEqualTo("UNDISPATCHED");

        ApiResponse<Map<String, Object>> signed = receipts.sign(Map.of("receiptId", selfReceipt));
        assertThat(signed.code()).isEqualTo("0");
        Map<String, Object> ar = jdbc.queryForMap(
                "SELECT salesman, salesman_code, ar_amount FROM fin_ar WHERE source_bill=?", selfReceipt);
        assertThat(ar.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(ar.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat((BigDecimal) ar.get("AR_AMOUNT")).isEqualByComparingTo("20.00");

        jdbc.update("UPDATE sales_receipt_detail SET reject_qty=1 WHERE receipt_id="
                + "(SELECT receipt_id FROM sales_receipt WHERE receipt_no=?)", selfReceipt);
        String rejectNo = rejectInbounds.generateFromReceipt(selfReceipt);
        Map<String, Object> reject = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM inv_reject_inbound WHERE inbound_no=?", rejectNo);
        assertThat(reject.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(reject.get("SALESMAN_CODE")).isEqualTo("S001");

        String wmsOrder = createApprovedOrder(orders, jdbc, "SELF_PICKUP");
        String wmsReceipt = outbounds.createAndAuditForWms(wmsOrder, "W1",
                List.of(Map.of("goodsCode", "G001", "qty", 2, "batchNo", "B001")), "WMS归属测试");
        Map<String, Object> wmsOutbound = jdbc.queryForMap(
                "SELECT salesman,salesman_code,delivery_type FROM sales_outbound WHERE source_order=?", wmsOrder);
        assertThat(wmsOutbound.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(wmsOutbound.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(wmsOutbound.get("DELIVERY_TYPE")).isEqualTo("SELF_PICKUP");
        Map<String, Object> wmsDelivery = jdbc.queryForMap(
                "SELECT salesman,salesman_code,delivery_type FROM sales_receipt WHERE receipt_no=?", wmsReceipt);
        assertThat(wmsDelivery.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(wmsDelivery.get("DELIVERY_TYPE")).isEqualTo("SELF_PICKUP");
    }

    private static String createThroughReceipt(OrderController orders, SalesOutboundController outbounds,
                                               SalesReceiptController receipts, JdbcTemplate jdbc,
                                               String deliveryType) {
        String orderNo = createApprovedOrder(orders, jdbc, deliveryType);
        Map<String, Object> outboundRequest = new HashMap<>();
        outboundRequest.put("sourceOrder", orderNo);
        outboundRequest.put("warehouse", "W1");
        outboundRequest.put("billDate", "2026-10-30");
        // 来源订单的归属和配送方式都不能被出库请求覆盖。
        outboundRequest.put("salesman", "篡改业务员");
        outboundRequest.put("deliveryType", "DELIVERY");
        ApiResponse<Map<String, Object>> outboundResult = outbounds.create(outboundRequest);
        assertThat(outboundResult.code()).isEqualTo("0");
        return receipts.generateFromOutbound(String.valueOf(outboundResult.data().get("outboundId")));
    }

    private static String createApprovedOrder(OrderController orders, JdbcTemplate jdbc,
                                              String deliveryType) {
        Map<String, Object> detail = new HashMap<>();
        detail.put("goodsCode", "G001");
        detail.put("goodsName", "商品一");
        detail.put("unitId", "箱");
        detail.put("unitLevel", 1);
        detail.put("convertQty", 1);
        detail.put("qty", 2);
        detail.put("baseQty", 2);
        detail.put("price", 10);
        detail.put("amount", 20);
        detail.put("taxRate", "13%");
        Map<String, Object> orderRequest = new HashMap<>();
        orderRequest.put("customerCode", "C001");
        orderRequest.put("customerName", "客户一");
        orderRequest.put("salesman", "业务员一");
        orderRequest.put("deliveryType", deliveryType);
        orderRequest.put("billDate", "2026-10-30");
        orderRequest.put("details", new ArrayList<>(List.of(detail)));
        ApiResponse<Map<String, Object>> orderResult = orders.createSales(orderRequest);
        assertThat(orderResult.code()).isEqualTo("0");
        String orderId = String.valueOf(orderResult.data().get("orderId"));
        jdbc.update("UPDATE sales_order SET status='APPROVED' WHERE order_id=?", orderId);
        return String.valueOf(orderResult.data().get("orderNo"));
    }
}
