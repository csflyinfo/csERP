package com.erp.sales;

import com.erp.base.GoodsImportSupport;
import com.erp.common.api.ApiResponse;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.inventory.service.InventoryCostService;
import com.erp.system.OperationLogService;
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
import static org.mockito.Mockito.mock;

/** 真实 H2 验证退货申请→换来源→入库→负向应收的业务员归属。 */
class SalesReturnOwnershipFlowTest {

    @Test
    void returnChainKeepsSourceOwnershipAndRejectsMixedOwners() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_return_ownership;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);

        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','业务员一','NORMAL'),('E2','S002','业务员二','NORMAL')");
        // 客户当前归属故意与历史出库不同，退货必须沿来源单，而不是按客户现归属重算。
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code) "
                + "VALUES('C1','C001','客户一','业务员二','S002')");
        outbound(jdbc, "O1", "业务员一", "S001");
        outbound(jdbc, "O2", "业务员二", "S002");
        outboundDetail(jdbc, "OD1", "O1", "G001", "商品一");
        outboundDetail(jdbc, "OD2", "O2", "G002", "商品二");

        SalesReturnController returns = new SalesReturnController(jdbc, mock(InventoryCostService.class),
                new BillNoGenerator(jdbc), mock(WmsInboundService.class), mock(OperationLogService.class),
                mock(GlHookService.class), mock(DataScopeService.class), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), mock(GoodsImportSupport.class),
                new com.erp.sales.app.SalesAppNotificationService(
                        jdbc, mock(com.erp.tms.service.GetuiPushClient.class)),
                new com.erp.finance.account.CustomerAccountService(jdbc, mock(OperationLogService.class)));

        Map<String, Object> mixed = returnRequest("O1", "OD1", "G001", "商品一");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> mixedDetails = (List<Map<String, Object>>) mixed.get("details");
        mixedDetails.add(returnLine("O2", "OD2", "G002", "商品二"));
        assertThatThrownBy(() -> returns.createReturnOrder(mixed))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("退货明细来源业务员不一致，请按业务员分开创建退货单");

        ApiResponse<Map<String, Object>> created = returns.createReturnOrder(
                returnRequest("O1", "OD1", "G001", "商品一"));
        assertThat(created.code()).isEqualTo("0");
        String applyId = String.valueOf(created.data().get("applyId"));
        assertOwnership(jdbc, "sales_return_apply", "apply_id", applyId, "业务员一", "S001");

        Map<String, Object> update = returnRequest("O2", "OD2", "G002", "商品二");
        update.put("applyId", applyId);
        assertThat(returns.updateReturnOrder(update).code()).isEqualTo("0");
        assertOwnership(jdbc, "sales_return_apply", "apply_id", applyId, "业务员二", "S002");

        String inboundNo = returns.generateInboundFromApply(applyId, false);
        assertThat(jdbc.queryForObject(
                "SELECT salesman_code FROM sales_return_inbound WHERE inbound_no=?", String.class, inboundNo))
                .isEqualTo("S002");

        jdbc.update("UPDATE sales_return_apply SET status='CONFIRMED', logistics_status='已入库' WHERE apply_id=?",
                applyId);
        assertThat(returns.auditReturnOrder(new SalesReturnController.AuditRequest(applyId, null)).code())
                .isEqualTo("0");
        Map<String, Object> ar = jdbc.queryForMap(
                "SELECT a.salesman, a.salesman_code, a.ar_amount FROM fin_ar a "
                        + "JOIN sales_return_apply r ON r.apply_no=a.source_bill WHERE r.apply_id=?", applyId);
        assertThat(ar.get("SALESMAN")).isEqualTo("业务员二");
        assertThat(ar.get("SALESMAN_CODE")).isEqualTo("S002");
        assertThat((BigDecimal) ar.get("AR_AMOUNT")).isEqualByComparingTo("-20.00");
    }

    private static void outbound(JdbcTemplate jdbc, String id, String salesman, String code) {
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,customer,warehouse,bill_date,"
                        + "qty,amount,status,salesman,salesman_code) VALUES(?,?,?,?,CURRENT_DATE,5,50,'APPROVED',?,?)",
                id, id, "客户一", "华东仓", salesman, code);
    }

    private static void outboundDetail(JdbcTemplate jdbc, String id, String outboundId,
                                       String goodsCode, String goodsName) {
        jdbc.update("INSERT INTO sales_outbound_detail(detail_id,outbound_id,goods_code,goods_name,"
                        + "warehouse,unit_name,qty,price,amount) VALUES(?,?,?,?,?,'箱',5,10,50)",
                id, outboundId, goodsCode, goodsName, "华东仓");
    }

    private static Map<String, Object> returnRequest(String sourceNo, String sourceDetailId,
                                                      String goodsCode, String goodsName) {
        Map<String, Object> request = new HashMap<>();
        request.put("customerCode", "C001");
        request.put("customer", "客户一");
        request.put("warehouse", "华东仓");
        request.put("details", new ArrayList<>(List.of(
                returnLine(sourceNo, sourceDetailId, goodsCode, goodsName))));
        return request;
    }

    private static Map<String, Object> returnLine(String sourceNo, String sourceDetailId,
                                                   String goodsCode, String goodsName) {
        Map<String, Object> line = new HashMap<>();
        line.put("goodsCode", goodsCode);
        line.put("goodsName", goodsName);
        line.put("unitName", "箱");
        line.put("qty", 2);
        line.put("price", 10);
        line.put("taxRate", "0%");
        line.put("returnMode", "BY_BILL");
        line.put("sourceOutboundNo", sourceNo);
        line.put("sourceDetailId", sourceDetailId);
        return line;
    }

    private static void assertOwnership(JdbcTemplate jdbc, String table, String idColumn, String id,
                                        String salesman, String code) {
        Map<String, Object> row = jdbc.queryForMap(
                "SELECT salesman, salesman_code FROM " + table + " WHERE " + idColumn + "=?", id);
        assertThat(row.get("SALESMAN")).isEqualTo(salesman);
        assertThat(row.get("SALESMAN_CODE")).isEqualTo(code);
    }
}
