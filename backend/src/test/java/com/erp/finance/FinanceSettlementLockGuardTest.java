package com.erp.finance;

import com.erp.common.api.PageRequest;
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
import org.assertj.core.api.ThrowableAssert;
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
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.RETURNS_DEEP_STUBS;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 锁定应收在所有后台手工结算入口均不可被重复核销。 */
class FinanceSettlementLockGuardTest {

    @Test
    void everyManualSettlementPathRejectsSettlingArWithoutWritingBusinessFacts() {
        Fixture f = new Fixture("finance_lock_manual_paths");
        String[] arNos = {"AR-SETTLE", "AR-QUICK", "AR-RECEIPT", "AR-PAYMENT",
                "AR-STATEMENT", "AR-ADVANCE", "AR-AUDIT"};
        for (int i = 0; i < arNos.length; i++) {
            insertAr(f.jdbc, "A" + i, arNos[i]);
            f.locks.lock(arNos[i], "SK-APP-" + i);
        }
        insertReceipt(f.jdbc, "R-RECONCILE", "SK-BACK-RECONCILE", "APPROVED");
        insertPayment(f.jdbc, "P1", "FK-BACK-1");
        insertStatement(f.jdbc, "CS1", "AR-STATEMENT");
        insertAdvanceWriteoff(f.jdbc, "XW1", "AR-ADVANCE");
        insertReceipt(f.jdbc, "R-AUDIT", "SK-BACK-AUDIT", "PENDING");

        int receiptCount = count(f.jdbc, "fin_receipt_bill");
        assertLocked(() -> f.finance.arSettle(Map.of(
                        "receiptDate", "2026-10-30", "handler", "财务",
                        "arList", List.of(Map.of("arNo", "AR-SETTLE", "settleAmount", 15)),
                        "accounts", List.of(Map.of("fundAccount", "现金", "amount", 15)))),
                "AR-SETTLE", "SK-APP-0");
        assertLocked(() -> f.finance.receiveReconcile(new FinanceController.FundBillRequest(
                        "AR-QUICK", "现金", new BigDecimal("15"), "后台快速核销")),
                "AR-QUICK", "SK-APP-1");
        assertLocked(() -> f.finance.reconcileReceipt(Map.of(
                        "receiptId", "R-RECONCILE", "bills", List.of(Map.of(
                                "billNo", "AR-RECEIPT", "billTypeKey", "AR", "settleAmount", 15)))),
                "AR-RECEIPT", "SK-APP-2");
        assertLocked(() -> f.finance.reconcilePayment(Map.of(
                        "paymentId", "P1", "bills", List.of(Map.of(
                                "billNo", "AR-PAYMENT", "billTypeKey", "AR", "settleAmount", 15)))),
                "AR-PAYMENT", "SK-APP-3");
        assertLocked(() -> f.finance.csSettle(Map.of(
                        "statementIds", List.of("CS1"), "handler", "财务", "settleDate", "2026-10-30",
                        "accounts", List.of(Map.of("fundAccount", "现金", "amount", 15)))),
                "AR-STATEMENT", "SK-APP-4");
        assertLocked(() -> f.advanceWriteoff.audit("XW1", "财务"),
                "AR-ADVANCE", "SK-APP-5");
        f.jdbc.update("UPDATE fin_ar SET due_date='2020-01-01' WHERE ar_no='AR-AUDIT'");
        assertLocked(() -> f.finance.auditReceipt(Map.of("receiptId", "R-AUDIT")),
                "AR-AUDIT", "SK-APP-6");

        assertThat(count(f.jdbc, "fin_receipt_bill")).isEqualTo(receiptCount);
        assertThat(count(f.jdbc, "fin_reconcile_record")).isZero();
        assertThat(count(f.jdbc, "fin_fund_ledger")).isZero();
        assertThat(f.jdbc.queryForObject(
                "SELECT COUNT(*) FROM fin_ar WHERE received_amount<>0", Integer.class)).isZero();
        assertThat(f.jdbc.queryForObject(
                "SELECT status FROM fin_receipt_bill WHERE receipt_id='R-AUDIT'", String.class))
                .isEqualTo("PENDING");
        assertThat(f.jdbc.queryForObject(
                "SELECT status FROM fin_advance_writeoff WHERE writeoff_id='XW1'", String.class))
                .isEqualTo("PENDING");
        assertThat(f.jdbc.queryForObject(
                "SELECT paid_amount FROM fin_customer_statement WHERE statement_id='CS1'",
                BigDecimal.class)).isEqualByComparingTo("0.00");
    }

    @Test
    void controlledConfirmationAllowsOnlyTheLockOwnedByCurrentReceipt() {
        Fixture f = new Fixture("finance_lock_controlled_confirmation");
        insertAr(f.jdbc, "A1", "AR-OWN");
        insertAr(f.jdbc, "A2", "AR-FOREIGN");
        insertReceipt(f.jdbc, "R-OWN", "SK-OWN", "PENDING");
        insertReceipt(f.jdbc, "R-OTHER", "SK-OTHER", "PENDING");
        f.locks.lock("AR-OWN", "SK-OWN");
        f.locks.lock("AR-FOREIGN", "SK-APP-OWNER");

        Map<String, Object> confirmed = f.finance.auditReceiptForSettle("R-OWN", List.of("AR-OWN"));
        assertThat(confirmed.get("status")).isEqualTo("APPROVED");
        assertThat((BigDecimal) confirmed.get("unmatchedAmount")).isEqualByComparingTo("0.00");
        assertThat(f.jdbc.queryForObject(
                "SELECT received_amount FROM fin_ar WHERE ar_no='AR-OWN'", BigDecimal.class))
                .isEqualByComparingTo("15.00");

        assertLocked(() -> f.finance.auditReceiptForSettle("R-OTHER", List.of("AR-FOREIGN")),
                "AR-FOREIGN", "SK-APP-OWNER");
        assertThat(f.jdbc.queryForObject(
                "SELECT received_amount FROM fin_ar WHERE ar_no='AR-FOREIGN'", BigDecimal.class))
                .isEqualByComparingTo("0.00");
        assertThat(f.jdbc.queryForObject(
                "SELECT status FROM fin_receipt_bill WHERE receipt_id='R-OTHER'", String.class))
                .isEqualTo("PENDING");
        assertThat(count(f.jdbc, "fin_reconcile_record")).isEqualTo(1);
        assertThat(count(f.jdbc, "fin_fund_ledger")).isEqualTo(1);
    }

    @Test
    void salesAppReceiptsCannotBypassHandoverOrArrivalConfirmationThroughBackofficePaths() {
        Fixture f = new Fixture("finance_sales_app_receipt_guard");
        insertReceipt(f.jdbc, "R-APP-P", "SK-APP-P", "PENDING");
        insertReceipt(f.jdbc, "R-APP-A", "SK-APP-A", "APPROVED");
        f.jdbc.update("UPDATE fin_receipt_bill SET business_source='SALES_APP',"
                + "sales_app_status='PENDING_CONFIRM' WHERE receipt_id IN ('R-APP-P','R-APP-A')");

        for (ThrowableAssert.ThrowingCallable action : List.<ThrowableAssert.ThrowingCallable>of(
                () -> f.finance.auditReceipt(Map.of("receiptId", "R-APP-P")),
                () -> f.finance.batchAuditReceipt(Map.of("receiptIds", List.of("R-APP-P"))),
                () -> f.finance.updateReceipt(Map.of("receiptId", "R-APP-P")),
                () -> f.finance.deleteReceipt(Map.of("receiptId", "R-APP-P")),
                () -> f.finance.reconcileReceipt(Map.of("receiptId", "R-APP-A")),
                () -> f.finance.cancelAuditReceipt(Map.of("receiptId", "R-APP-A")),
                () -> f.finance.auditReceiptForSettle("R-APP-P", List.of()))) {
            assertThatThrownBy(action).isInstanceOf(IllegalArgumentException.class)
                    .hasMessageContaining("业务员端收款单")
                    .hasMessageContaining("不能后台手工");
        }
        assertThat(f.jdbc.queryForObject("SELECT status FROM fin_receipt_bill WHERE receipt_id='R-APP-P'",
                String.class)).isEqualTo("PENDING");
        assertThat(f.jdbc.queryForObject("SELECT status FROM fin_receipt_bill WHERE receipt_id='R-APP-A'",
                String.class)).isEqualTo("APPROVED");
        assertThat(count(f.jdbc, "fin_receipt_bill")).isEqualTo(2);
        assertThat(count(f.jdbc, "fin_reconcile_record")).isZero();
        assertThat(count(f.jdbc, "fin_fund_ledger")).isZero();
    }

    @Test
    void receiptPageExposesSalesAppStatusAndPaymentMethodForConfirmationAction() {
        Fixture f = new Fixture("finance_sales_app_receipt_page");
        insertReceipt(f.jdbc, "R-WECHAT", "SK-WECHAT", "PENDING");
        insertReceipt(f.jdbc, "R-CASH", "SK-CASH", "PENDING");
        f.jdbc.update("UPDATE fin_receipt_bill SET business_source='SALES_APP',"
                + "sales_app_status='PENDING_CONFIRM',payment_method='WECHAT' WHERE receipt_id='R-WECHAT'");
        f.jdbc.update("UPDATE fin_receipt_bill SET business_source='SALES_APP',"
                + "sales_app_status='PENDING_HANDOVER',payment_method='CASH' WHERE receipt_id='R-CASH'");

        var page = f.finance.receiptPage(new PageRequest(1, 20, null, null,
                Map.of("businessSource", "SALES_APP")));
        assertThat(page.data().records()).hasSize(2);
        assertThat(page.data().records())
                .filteredOn(row -> "SK-WECHAT".equals(row.get("receiptNo")))
                .singleElement().satisfies(row -> assertThat(row)
                        .containsEntry("salesAppStatus", "PENDING_CONFIRM")
                        .containsEntry("paymentMethod", "WECHAT"));
        assertThat(page.data().records())
                .filteredOn(row -> "SK-CASH".equals(row.get("receiptNo")))
                .singleElement().satisfies(row -> assertThat(row)
                        .containsEntry("salesAppStatus", "PENDING_HANDOVER")
                        .containsEntry("paymentMethod", "CASH"));

        insertReceipt(f.jdbc, "R-BACKOFFICE", "SK-BACKOFFICE", "PENDING");
        var restricted = f.finance.salesAppReceiptPage(new PageRequest(1, 20, null, null, Map.of()));
        assertThat(restricted.data().records()).hasSize(2)
                .allSatisfy(row -> assertThat(row).containsEntry("businessSource", "SALES_APP"));
        assertThat(f.finance.salesAppReceiptDetail(Map.of("receiptId", "R-WECHAT")).data())
                .containsEntry("businessSource", "SALES_APP");
        assertThatThrownBy(() -> f.finance.salesAppReceiptDetail(Map.of("receiptId", "R-BACKOFFICE")))
                .isInstanceOf(com.erp.common.security.PermissionDeniedException.class)
                .hasMessageContaining("只能查看业务员端收款单");
    }

    private static void assertLocked(ThrowableAssert.ThrowingCallable action,
                                     String arNo, String ownerReceiptNo) {
        assertThatThrownBy(action)
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining(arNo)
                .hasMessageContaining("正在结算中")
                .hasMessageContaining(ownerReceiptNo);
    }

    private static int count(JdbcTemplate jdbc, String table) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Integer.class);
        return count == null ? 0 : count;
    }

    private static void insertAr(JdbcTemplate jdbc, String id, String no) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                        + "ar_amount,received_amount,unreceived_amount,due_date,status) "
                        + "VALUES(?,?,?,?,?,?,15,0,15,CURRENT_DATE,'UNVERIFIED')",
                id, no, "FH" + id, "客户一", "业务员一", "S001");
    }

    private static void insertReceipt(JdbcTemplate jdbc, String id, String no, String status) {
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,receipt_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source,receipt_type) "
                        + "VALUES(?,?,CURRENT_DATE,?,'CUSTOMER','C001','客户一','客户一','现金',"
                        + "15,15,0,'BACKOFFICE','SETTLE')", id, no, status);
        jdbc.update("INSERT INTO fin_receipt_detail(detail_id,receipt_id,fund_account,amount,sort_order) "
                + "VALUES(?,?, '现金',15,1)", "D-" + id, id);
    }

    private static void insertPayment(JdbcTemplate jdbc, String id, String no) {
        jdbc.update("INSERT INTO fin_payment_bill(payment_id,payment_no,payment_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source) "
                        + "VALUES(?,?,CURRENT_DATE,'APPROVED','CUSTOMER','C001','客户一','客户一','现金',"
                        + "15,15,0,'BACKOFFICE')", id, no);
    }

    private static void insertStatement(JdbcTemplate jdbc, String id, String arNo) {
        jdbc.update("INSERT INTO fin_customer_statement(statement_id,statement_no,customer_code,customer_name,"
                        + "statement_date,total_amount,paid_amount,status) "
                        + "VALUES(?,'CS001','C001','客户一',CURRENT_DATE,15,0,'APPROVED')", id);
        jdbc.update("INSERT INTO fin_customer_statement_detail(detail_id,statement_id,source_bill_no,"
                        + "bill_amount,reconcile_amount,paid_amount,unpaid_amount,sort_order) "
                        + "VALUES('CSD1',?,?,15,15,0,15,1)", id, arNo);
    }

    private static void insertAdvanceWriteoff(JdbcTemplate jdbc, String id, String arNo) {
        jdbc.update("INSERT INTO fin_advance_writeoff(writeoff_id,writeoff_no,customer_code,customer_name,"
                        + "handler,writeoff_date,total_amount,status,business_source) "
                        + "VALUES(?,'XH001','C001','客户一','财务',CURRENT_DATE,15,'PENDING','MANUAL')", id);
        jdbc.update("INSERT INTO fin_advance_writeoff_detail(id,writeoff_id,ar_no,writeoff_amount,sort_order) "
                + "VALUES('XWD1',?,?,15,1)", id, arNo);
    }

    private static final class Fixture {
        private final JdbcTemplate jdbc;
        private final ArSettlementLockService locks;
        private final FinanceController finance;
        private final AdvanceWriteoffService advanceWriteoff;

        private Fixture(String databaseName) {
            DriverManagerDataSource dataSource = new DriverManagerDataSource(
                    "jdbc:h2:mem:" + databaseName + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;"
                            + "DB_CLOSE_DELAY=-1", "sa", "");
            dataSource.setDriverClassName("org.h2.Driver");
            Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                    .baselineOnMigrate(true).baselineVersion("0").load().migrate();
            jdbc = new JdbcTemplate(dataSource);
            jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                    + "VALUES('E1','S001','业务员一','NORMAL')");
            locks = new ArSettlementLockService(jdbc);
            CustomerAccountService accounts = mock(CustomerAccountService.class);
            when(accounts.resolveArCustomerCode(any())).thenReturn("C001");
            DataScopeService dataScope = mock(DataScopeService.class, RETURNS_DEEP_STUBS);
            when(dataScope.target().creator(anyString()).build().predicateSql()).thenReturn("");
            when(dataScope.target().customer(anyString()).build().predicateSql()).thenReturn("");
            when(dataScope.target().supplier(anyString()).build().predicateSql()).thenReturn("");
            BillNoGenerator billNos = new BillNoGenerator(jdbc);
            BizDayCloseGuard dayClose = mock(BizDayCloseGuard.class);
            advanceWriteoff = new AdvanceWriteoffService(jdbc, billNos, accounts,
                    mock(GlHookService.class), dayClose, mock(OperationLogService.class), locks);
            finance = new FinanceController(jdbc, billNos, mock(OperationLogService.class),
                    mock(GlHookService.class), dataScope, mock(FieldMasker.class), dayClose,
                    accounts, advanceWriteoff, mock(SupplierAccountService.class),
                    mock(PrepayWriteoffService.class), locks);
        }
    }
}
