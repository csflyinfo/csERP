package com.erp.finance;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.account.AdvanceWriteoffService;
import com.erp.finance.account.CustomerAccountService;
import com.erp.finance.account.PrepayWriteoffService;
import com.erp.finance.account.SupplierAccountService;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.system.OperationLogService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.RETURNS_DEEP_STUBS;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 真实 H2 验证应收结算收款单沿来源归属，跨业务员不得合并。 */
class FinanceReceiptOwnershipTest {

    @Test
    void receiptOwnershipFollowsSourcesAcrossSettlementAndReconcilePaths() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:finance_receipt_ownership;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','业务员一','NORMAL'),('E2','S002','业务员二','NORMAL')");
        insertAr(jdbc, "A1", "AR1", "业务员一", "S001");
        // 历史空编号仅在有唯一同名快照时回退，不应与已编号来源误判成两个人。
        insertAr(jdbc, "A2", "AR2", "业务员一", null);
        insertAr(jdbc, "A3", "AR3", "业务员一", "S001");
        insertAr(jdbc, "A4", "AR4", "业务员二", "S002");

        CustomerAccountService customerAccounts = mock(CustomerAccountService.class);
        when(customerAccounts.resolveArCustomerCode(any())).thenReturn("C001");
        DataScopeService dataScope = mock(DataScopeService.class, RETURNS_DEEP_STUBS);
        when(dataScope.target().customer(org.mockito.ArgumentMatchers.anyString())
                .build().predicateSql()).thenReturn("");
        FinanceController finance = new FinanceController(jdbc, new BillNoGenerator(jdbc),
                mock(OperationLogService.class), mock(GlHookService.class),
                dataScope, mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), customerAccounts, mock(AdvanceWriteoffService.class),
                mock(SupplierAccountService.class), mock(PrepayWriteoffService.class),
                new ArSettlementLockService(jdbc));

        ApiResponse<Map<String, Object>> settled = finance.arSettle(settleRequest(30, "AR1", "AR2"));
        assertThat(settled.code()).isEqualTo("0");
        Map<String, Object> receipt = jdbc.queryForMap(
                "SELECT salesman,salesman_code,total_amount FROM fin_receipt_bill WHERE business_source='AR_SETTLE'");
        assertThat(receipt.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(receipt.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat((BigDecimal) receipt.get("TOTAL_AMOUNT")).isEqualByComparingTo("30.00");

        int receiptsBefore = jdbc.queryForObject("SELECT COUNT(*) FROM fin_receipt_bill", Integer.class);
        assertThatThrownBy(() -> finance.arSettle(settleRequest(30, "AR3", "AR4")))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("本次结算包含不同业务员的应收单，请按业务员分别结算");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_receipt_bill", Integer.class))
                .isEqualTo(receiptsBefore);
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR3'", BigDecimal.class))
                .isEqualByComparingTo("0.00");
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR4'", BigDecimal.class))
                .isEqualByComparingTo("0.00");

        // 同一收款单混有已知与完全未知的来源时，整单保持空归属，不能把未知部分算给已知人员。
        insertAr(jdbc, "A8", "AR8", "业务员一", "S001");
        insertAr(jdbc, "A9", "AR9", null, null);
        ApiResponse<Map<String, Object>> mixedUnknown = finance.arSettle(settleRequest(30, "AR8", "AR9"));
        assertThat(mixedUnknown.code()).isEqualTo("0");
        Map<String, Object> unknownReceipt = jdbc.queryForMap(
                "SELECT b.salesman,b.salesman_code FROM fin_receipt_bill b "
                        + "JOIN fin_reconcile_record r ON r.receipt_no=b.receipt_no WHERE r.ar_no='AR9'");
        assertThat(unknownReceipt.get("SALESMAN")).isNull();
        assertThat(unknownReceipt.get("SALESMAN_CODE")).isNull();

        // 后台手工收款创建时不知道来源，实际核销后才沿 AR 快照补齐归属。
        insertAr(jdbc, "A5", "AR5", "业务员一", "S001");
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,receipt_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source) "
                        + "VALUES('R1','SK-MANUAL',CURRENT_DATE,'APPROVED','CUSTOMER','C001','客户一',"
                        + "'客户一','现金',15,15,0,'BACKOFFICE')");
        ApiResponse<Map<String, Object>> reconciled = finance.reconcileReceipt(Map.of(
                "receiptId", "R1",
                "bills", List.of(Map.of("billNo", "AR5", "billTypeKey", "AR", "settleAmount", 15))));
        assertThat(reconciled.code()).isEqualTo("0");
        Map<String, Object> manual = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_receipt_bill WHERE receipt_id='R1'");
        assertThat(manual.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(manual.get("SALESMAN_CODE")).isEqualTo("S001");

        // 客户对账结算沿实际参与核销的 AR，而不是对账单或客户当前归属。
        insertAr(jdbc, "A6", "AR6", "业务员一", "S001");
        jdbc.update("INSERT INTO fin_customer_statement(statement_id,statement_no,customer_code,customer_name,"
                        + "statement_date,total_amount,paid_amount,status) "
                        + "VALUES('CS1','CS001','C001','客户一',CURRENT_DATE,15,0,'APPROVED')");
        jdbc.update("INSERT INTO fin_customer_statement_detail(detail_id,statement_id,source_bill_no,"
                        + "bill_amount,reconcile_amount,paid_amount,unpaid_amount,sort_order) "
                        + "VALUES('CSD1','CS1','AR6',15,15,0,15,1)");
        ApiResponse<Map<String, Object>> statementSettled = finance.csSettle(Map.of(
                "statementIds", List.of("CS1"), "handler", "财务", "settleDate", "2026-10-30",
                "accounts", List.of(Map.of("fundAccount", "现金", "amount", 15))));
        assertThat(statementSettled.code()).isEqualTo("0");
        Map<String, Object> statementReceipt = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_receipt_bill WHERE business_source='CUSTOMER_STATEMENT'");
        assertThat(statementReceipt.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(statementReceipt.get("SALESMAN_CODE")).isEqualTo("S001");

        // 司机交账的定向核销同样以实际 AR 为准；溢收预收继承原结算收款单归属。
        insertAr(jdbc, "A7", "AR7", "业务员一", "S001");
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,receipt_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source) "
                        + "VALUES('R2','SK-SETTLE',CURRENT_DATE,'PENDING','CUSTOMER','C001','客户一',"
                        + "'客户一','现金',15,15,0,'DRIVER_SETTLE')");
        jdbc.update("INSERT INTO fin_receipt_detail(detail_id,receipt_id,fund_account,amount,sort_order) "
                + "VALUES('RD2','R2','现金',15,1)");
        Map<String, Object> driverAudited = finance.auditReceiptForSettle("R2", List.of("AR7"));
        assertThat(driverAudited.get("status")).isEqualTo("APPROVED");
        assertThat((BigDecimal) driverAudited.get("unmatchedAmount")).isEqualByComparingTo("0.00");
        Map<String, Object> driverReceipt = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_receipt_bill WHERE receipt_id='R2'");
        assertThat(driverReceipt.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(driverReceipt.get("SALESMAN_CODE")).isEqualTo("S001");

        String advanceNo = finance.createAdvanceReceiptFromStoreOverpay(
                "MJ001", "SK-SETTLE", "C001", "客户一", new BigDecimal("5"));
        Map<String, Object> advance = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_receipt_bill WHERE receipt_no=?", advanceNo);
        assertThat(advance.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(advance.get("SALESMAN_CODE")).isEqualTo("S001");
    }

    private static Map<String, Object> settleRequest(int amount, String... arNos) {
        List<Map<String, Object>> arList = java.util.Arrays.stream(arNos)
                .map(no -> Map.<String, Object>of("arNo", no, "settleAmount", 15))
                .toList();
        return Map.of(
                "receiptDate", "2026-10-30",
                "handler", "财务",
                "arList", arList,
                "accounts", List.of(Map.of("fundAccount", "现金", "amount", amount)));
    }

    private static void insertAr(JdbcTemplate jdbc, String id, String no, String salesman, String code) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                        + "ar_amount,received_amount,unreceived_amount,due_date,status) "
                        + "VALUES(?,?,?,?,?,?,15,0,15,CURRENT_DATE,'UNVERIFIED')",
                id, no, "FH" + id, "客户一", salesman, code);
    }
}
