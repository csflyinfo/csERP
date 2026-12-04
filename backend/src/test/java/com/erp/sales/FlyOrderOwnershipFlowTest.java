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
import com.erp.purchase.PurchaseController;
import com.erp.purchase.PurchaseReceiptController;
import com.erp.report.dws.PurchaseDwsService;
import com.erp.report.dws.ReportDimGoodsService;
import com.erp.report.dws.SalesDwsService;
import com.erp.system.OperationLogService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 真实 H2 验证快速开单审核生成的销售链保留来源业务员编号。 */
class FlyOrderOwnershipFlowTest {

    @Test
    void auditWritesSalesmanCodeThroughGeneratedSalesDocuments() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:fly_order_ownership;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','业务员一','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,warehouse_type,status) "
                + "VALUES('W1','VW1','虚拟仓一','虚拟仓','NORMAL')");

        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        OperationLogService opLog = mock(OperationLogService.class);
        InventoryCostService inventory = mock(InventoryCostService.class);
        when(inventory.getCurrentCostPrice(anyString(), anyString())).thenReturn(new BigDecimal("5"));
        SalesReceiptController receipts = new SalesReceiptController(jdbc, billNos,
                mock(RejectInboundController.class), opLog, mock(GlHookService.class),
                mock(DataScopeService.class), mock(FieldMasker.class), mock(BizDayCloseGuard.class),
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));
        SalesOutboundController outbounds = new SalesOutboundController(jdbc, inventory, receipts, billNos,
                opLog, mock(GlHookService.class), mock(ApprovalService.class), mock(DataScopeService.class),
                mock(FieldMasker.class), mock(BizDayCloseGuard.class));

        // 采购半链与本测试的归属断言无关，保留真实飞单审核调用边界，销售半链全部走真实控制器和 H2。
        PurchaseController purchases = mock(PurchaseController.class);
        when(purchases.createInbound(any())).thenReturn(ApiResponse.ok(
                Map.of("inboundId", "PI1", "inboundNo", "PI001")));
        when(purchases.auditInbound(any())).thenAnswer(invocation -> {
            jdbc.update("INSERT INTO pur_receipt(receipt_id,receipt_no,source_inbound_no,receipt_date) "
                    + "VALUES('PR1','PR001','PI001',CURRENT_DATE)");
            return ApiResponse.ok(Map.of("receiptNo", "PR001"));
        });
        PurchaseReceiptController purchaseReceipts = mock(PurchaseReceiptController.class);
        when(purchaseReceipts.auditReceipt(any())).thenReturn(ApiResponse.ok(Map.of("apNo", "AP001")));

        FlyOrderController flyOrders = new FlyOrderController(jdbc, billNos, opLog,
                mock(DataScopeService.class), mock(FieldMasker.class), mock(BizDayCloseGuard.class),
                mock(GoodsImportSupport.class), purchases, purchaseReceipts, outbounds, receipts,
                mock(PurchaseDwsService.class), mock(SalesDwsService.class), mock(ReportDimGoodsService.class),
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));

        Map<String, Object> detail = Map.ofEntries(
                Map.entry("goodsCode", "G001"), Map.entry("goodsName", "商品一"),
                Map.entry("spec", "规格一"), Map.entry("unitName", "箱"),
                Map.entry("unitLevel", 1), Map.entry("convertQty", 1), Map.entry("qty", 2),
                Map.entry("purchasePrice", 5), Map.entry("salesPrice", 10),
                Map.entry("purchaseAmount", 10), Map.entry("salesAmount", 20),
                Map.entry("taxRate", "13%"));
        ApiResponse<Map<String, Object>> created = flyOrders.create(Map.of(
                "supplierCode", "P001", "supplierName", "供应商一",
                "customerCode", "C001", "customerName", "客户一",
                "salesman", "业务员一", "warehouseCode", "VW1",
                "billDate", "2026-10-30", "details", List.of(detail)));
        assertThat(created.code()).isEqualTo("0");

        ApiResponse<Map<String, Object>> audited = flyOrders.audit(
                Map.of("flyId", created.data().get("flyId")));

        assertThat(audited.code()).isEqualTo("0");
        String orderNo = String.valueOf(audited.data().get("salesOrderNo"));
        assertOwnership(jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM sales_order WHERE order_no=?", orderNo));
        assertOwnership(jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM sales_outbound WHERE source_order=?", orderNo));
        String receiptNo = String.valueOf(audited.data().get("xsfhNo"));
        assertOwnership(jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM sales_receipt WHERE receipt_no=?", receiptNo));
        assertOwnership(jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_ar WHERE source_bill=?", receiptNo));
        String arNo = String.valueOf(audited.data().get("arNo"));
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow WHERE biz_key=?",
                Integer.class, "AR:" + arNo)).isEqualTo(1);

        ApiResponse<Map<String, Object>> unaudited = flyOrders.unaudit(
                Map.of("flyId", created.data().get("flyId")));

        assertThat(unaudited.code()).isEqualTo("0");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE ar_no=?", Integer.class, arNo)).isZero();
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow WHERE biz_key=?",
                Integer.class, "AR:" + arNo)).isZero();
        assertThat(jdbc.queryForObject("SELECT ar_balance FROM fin_customer_account WHERE customer_code='C001'",
                BigDecimal.class)).isEqualByComparingTo("0");
    }

    private static void assertOwnership(Map<String, Object> row) {
        assertThat(row.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(row.get("SALESMAN_CODE")).isEqualTo("S001");
    }
}
