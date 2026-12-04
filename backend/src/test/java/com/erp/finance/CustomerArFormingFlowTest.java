package com.erp.finance;

import com.erp.base.GoodsImportSupport;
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
import com.erp.finance.init.ArInitService;
import com.erp.init.InitSupport;
import com.erp.inventory.service.InventoryCostService;
import com.erp.sales.RejectInboundController;
import com.erp.sales.SalesReceiptController;
import com.erp.sales.SalesReturnController;
import com.erp.sales.app.SalesAppNotificationService;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.support.TransactionTemplate;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.RETURNS_DEEP_STUBS;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** PRD-35：应收形成流水必须与 fin_ar 同事务、同生命周期，不能只靠事后数据修复。 */
class CustomerArFormingFlowTest {

    @Test
    void signWritesArSignAndUnsignDeletesItWithoutRepairDuplication() {
        Fixture f = new Fixture("customer_ar_forming_sign");
        f.receipt("SR1", "XSFH-SIGN-1", "20.00");
        SalesReceiptController receipts = f.receiptController();

        ApiResponse<Map<String, Object>> signed = receipts.sign(Map.of("receiptId", "XSFH-SIGN-1"));
        String arNo = String.valueOf(signed.data().get("arNo"));

        f.assertFlow(arNo, "AR_SIGN", "20.00", "N");
        f.assertBalance("20.00");
        Map<String, Object> repair = f.accounts.repair("C001");
        assertThat(repair.get("missingForming")).isEqualTo(0);
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow WHERE biz_key=?",
                Integer.class, "AR:" + arNo)).isEqualTo(1);
        f.assertBalance("20.00");

        receipts.unsign(new SalesReceiptController.AuditRequest("XSFH-SIGN-1", "回归撤签"));

        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE ar_no=?", Integer.class, arNo)).isZero();
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow WHERE biz_key=?",
                Integer.class, "AR:" + arNo)).isZero();
        f.assertBalance("0.00");
    }

    @Test
    void returnAuditWritesNegativeArReturnAndReverseDeletesIt() {
        Fixture f = new Fixture("customer_ar_forming_return");
        f.jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,customer_code,customer_name,warehouse,"
                + "bill_date,amount,return_amount,return_reason,status,return_type,logistics_status) "
                + "VALUES('RA1','TH-SIGN-1','C001','客户一','华东仓',CURRENT_DATE,4,4,'质量原因',"
                + "'CONFIRMED','WAREHOUSE','已入库')");
        SalesReturnController returns = f.returnController();

        returns.auditReturnOrder(new SalesReturnController.AuditRequest("RA1", "回归审核"));
        String arNo = f.jdbc.queryForObject("SELECT ar_no FROM fin_ar WHERE source_bill='TH-SIGN-1'", String.class);

        f.assertFlow(arNo, "AR_RETURN", "-4.00", "Y");
        f.assertBalance("-4.00");

        returns.reverseAuditReturnOrder(new SalesReturnController.AuditRequest("RA1", "回归反审核"));

        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE ar_no=?", Integer.class, arNo)).isZero();
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow WHERE biz_key=?",
                Integer.class, "AR:" + arNo)).isZero();
        f.assertBalance("0.00");
    }

    @Test
    void customerExpenseIncomeWithoutFundAccountCreatesArAndArExpense() {
        Fixture f = new Fixture("customer_ar_forming_expense");
        FinanceController finance = f.financeController();
        Map<String, Object> create = new HashMap<>();
        create.put("expenseDate", LocalDate.now().toString());
        create.put("direction", "IN");
        create.put("counterpartyType", "CUSTOMER");
        create.put("counterpartyCode", "C001");
        create.put("counterpartyName", "客户一");
        create.put("fundAccount", "");
        create.put("details", List.of(Map.of("expenseType", "其他", "qty", 1, "price", 7, "amount", 7)));
        Map<String, Object> created = finance.createExpense(create).data();
        String expenseId = String.valueOf(created.get("expenseId"));
        String expenseNo = String.valueOf(created.get("expenseNo"));

        finance.auditExpense(Map.of("expenseId", expenseId));

        String arNo = f.jdbc.queryForObject("SELECT ar_no FROM fin_ar WHERE source_bill=?", String.class, expenseNo);
        f.assertFlow(arNo, "AR_EXPENSE", "7.00", "N");
        f.assertBalance("7.00");
    }

    @Test
    void arOpeningWritesArOpeningAndReverseDeletesIt() {
        Fixture f = new Fixture("customer_ar_forming_opening");
        ArInitService init = f.arInitService();
        init.saveLine(Map.of("customerCode", "C001", "customerName", "导入名称", "arAmount", "10"));

        init.post();
        String arNo = f.jdbc.queryForObject("SELECT ar_no FROM fin_ar WHERE source_bill LIKE 'QCAR-%'", String.class);

        f.assertFlow(arNo, "AR_OPENING", "10.00", "N");
        f.assertBalance("10.00");

        init.reverse("回归反建账");

        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE ar_no=?", Integer.class, arNo)).isZero();
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow WHERE biz_key=?",
                Integer.class, "AR:" + arNo)).isZero();
        f.assertBalance("0.00");
    }

    @Test
    void settledArCannotBeRemovedByUnsign() {
        Fixture f = new Fixture("customer_ar_forming_settled_guard");
        f.receipt("SR1", "XSFH-SETTLED-1", "20.00");
        f.jdbc.update("UPDATE sales_receipt SET status='APPROVED',sign_status='已签收',"
                + "sign_time=CURRENT_TIMESTAMP,ar_status='已生成' WHERE receipt_no='XSFH-SETTLED-1'");
        f.jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,ar_amount,received_amount,"
                + "unreceived_amount,due_date,status) VALUES('AR-SETTLED','AR-SETTLED','XSFH-SETTLED-1',"
                + "'客户一',20,20,0,CURRENT_DATE,'VERIFIED')");
        f.accounts.repair("C001");
        SalesReceiptController receipts = f.receiptController();

        assertThatThrownBy(() -> receipts.unsign(
                new SalesReceiptController.AuditRequest("XSFH-SETTLED-1", "已结算撤签")))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("已有收款记录");

        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE ar_no='AR-SETTLED'", Integer.class))
                .isEqualTo(1);
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow "
                + "WHERE biz_key='AR:AR-SETTLED'", Integer.class)).isEqualTo(1);
        f.assertBalance("0.00");
    }

    @Test
    void formingFailureRollsBackWholeSignTransaction() {
        Fixture f = new Fixture("customer_ar_forming_rollback");
        f.receipt("SR1", "XSFH-ROLLBACK-1", "20.00");
        CustomerAccountService failingAccounts = mock(CustomerAccountService.class);
        doThrow(new IllegalStateException("模拟形成流水写入失败"))
                .when(failingAccounts).postArForming(anyString());
        SalesReceiptController receipts = f.receiptController(failingAccounts);
        TransactionTemplate transaction = new TransactionTemplate(new DataSourceTransactionManager(f.dataSource));

        assertThatThrownBy(() -> transaction.executeWithoutResult(status ->
                receipts.sign(Map.of("receiptId", "XSFH-ROLLBACK-1"))))
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("模拟形成流水写入失败");

        assertThat(f.jdbc.queryForObject("SELECT status FROM sales_receipt WHERE receipt_no='XSFH-ROLLBACK-1'",
                String.class)).isEqualTo("PENDING");
        assertThat(f.jdbc.queryForObject("SELECT sign_status FROM sales_receipt WHERE receipt_no='XSFH-ROLLBACK-1'",
                String.class)).isEqualTo("待签收");
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE source_bill='XSFH-ROLLBACK-1'",
                Integer.class)).isZero();
        assertThat(f.jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow", Integer.class)).isZero();
    }

    private static final class Fixture {
        private final DriverManagerDataSource dataSource;
        private final JdbcTemplate jdbc;
        private final CustomerAccountService accounts;
        private final BillNoGenerator billNos;
        private final OperationLogService opLog = mock(OperationLogService.class);

        private Fixture(String databaseName) {
            dataSource = new DriverManagerDataSource(
                    "jdbc:h2:mem:" + databaseName + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;"
                            + "DB_CLOSE_DELAY=-1", "sa", "");
            dataSource.setDriverClassName("org.h2.Driver");
            Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                    .baselineOnMigrate(true).baselineVersion("0").load().migrate();
            jdbc = new JdbcTemplate(dataSource);
            jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                    + "VALUES('E1','S001','业务员一','NORMAL')");
            jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code) "
                    + "VALUES('C1','C001','客户一','业务员一','S001')");
            accounts = new CustomerAccountService(jdbc, opLog);
            billNos = new BillNoGenerator(jdbc);
        }

        private SalesReceiptController receiptController() {
            return receiptController(accounts);
        }

        private SalesReceiptController receiptController(CustomerAccountService customerAccounts) {
            return new SalesReceiptController(jdbc, billNos, mock(RejectInboundController.class), opLog,
                    mock(GlHookService.class), mock(DataScopeService.class), mock(FieldMasker.class),
                    mock(BizDayCloseGuard.class), customerAccounts);
        }

        private SalesReturnController returnController() {
            return new SalesReturnController(jdbc, mock(InventoryCostService.class), billNos, null, opLog,
                    mock(GlHookService.class), mock(DataScopeService.class), mock(FieldMasker.class),
                    mock(BizDayCloseGuard.class), mock(GoodsImportSupport.class),
                    mock(SalesAppNotificationService.class), accounts);
        }

        private ArInitService arInitService() {
            InitSupport support = new InitSupport(jdbc, new SysParamService(jdbc),
                    mock(BizDayCloseGuard.class), opLog);
            return new ArInitService(jdbc, support, billNos, accounts);
        }

        private FinanceController financeController() {
            DataScopeService dataScope = mock(DataScopeService.class, RETURNS_DEEP_STUBS);
            when(dataScope.target().customer(anyString()).build().predicateSql()).thenReturn("");
            when(dataScope.target().supplier(anyString()).build().predicateSql()).thenReturn("");
            return new FinanceController(jdbc, billNos, opLog, mock(GlHookService.class), dataScope,
                    mock(FieldMasker.class), mock(BizDayCloseGuard.class), accounts,
                    mock(AdvanceWriteoffService.class), mock(SupplierAccountService.class),
                    mock(PrepayWriteoffService.class), new ArSettlementLockService(jdbc));
        }

        private void receipt(String id, String no, String amount) {
            jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,source_order_no,"
                    + "customer_code,customer_name,warehouse,receipt_date,deliver_amount,status,sign_status,ar_status) "
                    + "VALUES(?,?,?,?,'C001','客户一','华东仓',CURRENT_DATE,?,'PENDING','待签收','未生成')",
                    id, no, "OUT-" + id, "ORDER-" + id, new BigDecimal(amount));
            jdbc.update("INSERT INTO sales_receipt_detail(detail_id,receipt_id,goods_code,goods_name,unit_name,"
                    + "qty,price,amount,tax_rate) VALUES('D-" + id + "',?,'G1','商品一','瓶',1,?,?,'0%')",
                    id, new BigDecimal(amount), new BigDecimal(amount));
        }

        private void assertFlow(String arNo, String bizType, String increase, String red) {
            Map<String, Object> flow = jdbc.queryForMap("SELECT biz_type,increase_amount,is_red,balance_after,"
                    + "settle_status FROM fin_customer_account_flow WHERE biz_key=?", "AR:" + arNo);
            assertThat(flow.get("BIZ_TYPE")).isEqualTo(bizType);
            assertThat((BigDecimal) flow.get("INCREASE_AMOUNT")).isEqualByComparingTo(increase);
            assertThat(flow.get("IS_RED")).isEqualTo(red);
            assertThat(flow.get("SETTLE_STATUS")).isEqualTo("未结算");
        }

        private void assertBalance(String expected) {
            assertThat(jdbc.queryForObject("SELECT ar_balance FROM fin_customer_account WHERE customer_code='C001'",
                    BigDecimal.class)).isEqualByComparingTo(expected);
            BigDecimal arTruth = jdbc.queryForObject(
                    "SELECT COALESCE(SUM(unreceived_amount),0) FROM fin_ar WHERE customer='客户一'", BigDecimal.class);
            assertThat(arTruth).isEqualByComparingTo(expected);
        }
    }
}
