package com.erp.tms;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.PermissionService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.FinanceController;
import com.erp.sales.SalesReturnController;
import com.erp.system.SysParamService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.PlatformTransactionManager;

import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 真实 H2 验证司机门店结算收款单沿发货/应收来源快照归属。 */
class TmsStoreSettleOwnershipTest {

    @Test
    void submitWritesSourceSalesmanToDriverSettleReceipt() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:tms_store_settle_ownership;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('D1','D001','司机一','NORMAL'),('E1','S001','业务员一','NORMAL')");
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,customer_code,"
                        + "customer_name,receipt_date,deliver_amount,salesman,salesman_code) "
                        + "VALUES('SR1','FH001','CK001','C001','客户一',CURRENT_DATE,20,'业务员一','S001')");
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                        + "ar_amount,received_amount,unreceived_amount,due_date,status) "
                        + "VALUES('A1','AR001','FH001','客户一','业务员一','S001',20,0,20,CURRENT_DATE,'UNVERIFIED')");
        jdbc.update("INSERT INTO tms_dispatch(dispatch_id,dispatch_no,dispatch_date,driver_id,driver_name,status) "
                + "VALUES('DP1','DP001',CURRENT_DATE,'D1','司机一','DEPARTED')");
        jdbc.update("INSERT INTO tms_dispatch_detail(detail_id,dispatch_id,bill_type,source_bill_no,"
                        + "customer_code,customer_name,qty,status,seq_no) "
                        + "VALUES('DD1','DP1','RECEIPT','FH001','C001','客户一',2,'PENDING',1)");

        PermissionService permissions = mock(PermissionService.class);
        when(permissions.hasFunc(anyString())).thenReturn(true);
        TmsStoreSettleController controller = new TmsStoreSettleController(jdbc, new BillNoGenerator(jdbc),
                mock(SalesReturnController.class), mock(FinanceController.class), mock(SysParamService.class),
                mock(PlatformTransactionManager.class), permissions);
        CurrentUser.set(CurrentUser.of("U1", "driver", "司机一", "D1",
                Set.of("DRIVER"), "DRIVER", "DRIVER", null));
        try {
            ApiResponse<Map<String, Object>> result = controller.submit(Map.of(
                    "dispatchId", "DP1", "customerCode", "C001", "signer", "客户签收人",
                    "bills", List.of(Map.of("detailId", "DD1", "sourceBillNo", "FH001",
                            "billType", "RECEIPT", "signType", "NORMAL", "signedQty", 2,
                            "rejectQty", 0, "signAmount", 20)),
                    "accounts", List.of(Map.of("fundAccountName", "现金", "amount", 20)),
                    "creditAmount", 0));
            assertThat(result.code()).isEqualTo("0");
        } finally {
            CurrentUser.clear();
        }

        Map<String, Object> receipt = jdbc.queryForMap(
                "SELECT salesman,salesman_code,total_amount FROM fin_receipt_bill WHERE business_source='DRIVER_SETTLE'");
        assertThat(receipt.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(receipt.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(receipt.get("TOTAL_AMOUNT")).isEqualTo(new java.math.BigDecimal("20.00"));
    }
}
