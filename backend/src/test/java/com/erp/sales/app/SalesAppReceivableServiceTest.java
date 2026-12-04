package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.system.perm.SensitiveFieldRegistry;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.sql.Date;
import java.time.LocalDate;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 应收选择使用真实迁移与数据范围，验证未收/逾期/归属及金额权限。 */
class SalesAppReceivableServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final LocalDate DAY = LocalDate.of(2026, 10, 31);

    private JdbcTemplate jdbc;
    private SalesAppReceivableService receivables;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_receivable_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,salesman,"
                + "salesman_code,status) VALUES('C1','C1','客户一','联系人一','张三','S001','NORMAL'),"
                + "('C2','C2','客户二','联系人二','李四','S002','NORMAL')");
        login();
        receivables = service(mock(FieldMasker.class));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void pageSelectsOnlyOwnCurrentWarehouseOpenReceivablesAndCalculatesRealOverdue() {
        source("R1", "OB1", "C1", "客户一", "华东仓", "2026-09-25");
        ar("AR1", "R1", "客户一", "张三", "S001", "3200", "0", "3200", "2026-09-26", "UNVERIFIED");
        source("R2", "OB2", "C1", "客户一", "华东仓", "2026-10-12");
        ar("AR2", "R2", "客户一", "张三", "S001", "6000", "600", "5400", "2026-11-10", "UNVERIFIED");
        source("R3", "OB3", "C1", "客户一", "华东仓", "2026-10-13");
        ar("AR3", "R3", "客户一", "张三", "S001", "100", "100", "0", "2026-10-01", "VERIFIED");
        source("R4", "OB4", "C1", "客户一", "华东仓", "2026-10-14");
        ar("AR4", "R4", "客户一", "张三", "S001", "100", "0", "100", "2026-10-01", "CANCELLED");
        source("R5", "OB5", "C1", "客户一", "城南仓", "2026-10-15");
        ar("AR5", "R5", "客户一", "张三", "S001", "500", "0", "500", "2026-10-01", "UNVERIFIED");
        source("R6", "OB6", "C1", "客户一", "华东仓", "2026-10-16");
        ar("AR6", "R6", "客户一", "李四", "S002", "600", "0", "600", "2026-10-01", "UNVERIFIED");
        source("R7", "OB7", "C1", "客户一", "华东仓", "2026-10-17");
        ar("AR7", "R7", "客户一", "张三", "S001", "-20", "0", "-20", "2026-10-01", "UNVERIFIED");

        PageResult<Map<String, Object>> page = receivables.page(request("C1"), DAY);
        assertThat(page.total()).isEqualTo(2);
        assertThat(page.records()).extracting(row -> row.get("arNo")).containsExactly("AR1", "AR2");
        assertThat(page.summary()).containsEntry("receivableCount", 2L)
                .containsEntry("overdueCount", 1L).containsEntry("customerName", "客户一")
                .containsEntry("warehouseName", "华东仓").containsEntry("partialAmounts", false);
        assertThat((BigDecimal) page.summary().get("totalUnreceived")).isEqualByComparingTo("8600");
        assertThat((BigDecimal) page.summary().get("overdueAmount")).isEqualByComparingTo("3200");
        assertThat(page.records().get(0)).containsEntry("overdue", true)
                .containsEntry("overdueDays", 35L).containsEntry("billDate", LocalDate.of(2026, 9, 25))
                .containsEntry("selectable", true);
        assertThat(page.records().get(1)).containsEntry("overdue", false)
                .containsEntry("overdueDays", 0L).containsEntry("billDate", LocalDate.of(2026, 10, 12));

        PageRequest overdue = new PageRequest(1, 20, null, null,
                Map.of("customerCode", "C1", "overdueOnly", true));
        assertThat(receivables.page(overdue, DAY).records())
                .extracting(row -> row.get("arNo")).containsExactly("AR1");
        PageRequest keyword = new PageRequest(1, 20, null, null,
                Map.of("customerCode", "C1", "keyword", "r2"));
        assertThat(receivables.page(keyword, DAY).records())
                .extracting(row -> row.get("arNo")).containsExactly("AR2");
        PageRequest secondPage = new PageRequest(2, 1, null, null, Map.of("customerCode", "C1"));
        assertThat(receivables.page(secondPage, DAY).records())
                .extracting(row -> row.get("arNo")).containsExactly("AR2");
        assertThatThrownBy(() -> receivables.page(request("C2"), DAY))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");
        assertThatThrownBy(() -> receivables.page(request(""), DAY))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("客户编码不能为空");
    }

    @Test
    void fieldPermissionMasksAllHeaderAndLineAmountsWithoutFakingZero() {
        source("R1", "OB1", "C1", "客户一", "华东仓", "2026-09-25");
        ar("AR1", "R1", "客户一", "张三", "S001", "3200", "200", "3000", "2026-09-26", "UNVERIFIED");
        SalesAppReceivableService masked = service(denyAllMasker());
        PageResult<Map<String, Object>> page = masked.page(request("C1"), DAY);
        assertThat(page.records().get(0)).containsEntry("arAmount", null)
                .containsEntry("receivedAmount", null).containsEntry("unreceivedAmount", null)
                .containsEntry("selectable", true);
        assertThat(page.summary()).containsEntry("totalUnreceived", null)
                .containsEntry("overdueAmount", null).containsEntry("receivableCount", 1L);
    }

    @Test
    void settlingReceivableReturnsReceiptOwnerAndCannotBeSelectedAgain() {
        source("R1", "OB1", "C1", "客户一", "华东仓", "2026-09-25");
        ar("AR1", "R1", "客户一", "张三", "S001", "3200", "0", "3200", "2026-09-26", "UNVERIFIED");
        source("R2", "OB2", "C1", "客户一", "华东仓", "2026-10-12");
        ar("AR2", "R2", "客户一", "张三", "S001", "6000", "0", "6000", "2026-11-10", "UNVERIFIED");
        jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no='SK-LOCK-1' "
                + "WHERE ar_no='AR2'");

        PageResult<Map<String, Object>> page = receivables.page(request("C1"), DAY);
        assertThat(page.records().get(0)).containsEntry("settleStatus", "NORMAL")
                .containsEntry("settling", false).containsEntry("selectable", true)
                .containsEntry("settlingReceiptNo", null);
        assertThat(page.records().get(1)).containsEntry("settleStatus", "SETTLING")
                .containsEntry("settling", true).containsEntry("selectable", false)
                .containsEntry("settlingReceiptNo", "SK-LOCK-1");
        assertThat((String) page.records().get(1).get("disabledReason"))
                .contains("SK-LOCK-1").contains("不能重复收款");
        // 锁定只是禁止重复选择，不抹掉客户真实应收余额。
        assertThat((BigDecimal) page.summary().get("totalUnreceived")).isEqualByComparingTo("9200");
    }

    @Test
    void legacyBlankCodeFallbackStopsWhenEmployeeNameIsDuplicated() {
        source("R1", "OB1", "C1", "客户一", "华东仓", "2026-09-25");
        ar("AR1", "R1", "客户一", "张三", null, "3200", "0", "3200", "2026-09-26", "UNVERIFIED");
        assertThat(receivables.page(request("C1"), DAY).total()).isEqualTo(1);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E3','S003','张三','NORMAL')");
        assertThat(receivables.page(request("C1"), DAY).total()).isZero();
    }

    private SalesAppReceivableService service(FieldMasker masker) {
        SalesAppContext context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        SalesAppCustomerService customers = new SalesAppCustomerService(jdbc, context, dataScope, masker);
        return new SalesAppReceivableService(jdbc, context, customers, dataScope, masker);
    }

    private void source(String receiptNo, String outboundNo, String customerCode, String customerName,
                        String warehouse, String outboundDate) {
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,customer,warehouse,bill_date,"
                + "qty,amount,status,delivery_type) VALUES(?,?,?,?,?,1,100,'APPROVED','DELIVERY')",
                outboundNo, outboundNo, customerName, warehouse, Date.valueOf(outboundDate));
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,customer_code,"
                + "customer_name,warehouse,receipt_date,deliver_amount,status,delivery_type) "
                + "VALUES(?,?,?,?,?,?,?,100,'APPROVED','DELIVERY')", receiptNo, receiptNo, outboundNo,
                customerCode, customerName, warehouse, Date.valueOf(outboundDate));
    }

    private void ar(String arNo, String sourceBill, String customer, String salesman, String salesmanCode,
                    String amount, String received, String unreceived, String dueDate, String status) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,ar_amount,"
                + "received_amount,unreceived_amount,due_date,status) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                arNo, arNo, sourceBill, customer, salesman, salesmanCode, new BigDecimal(amount),
                new BigDecimal(received), new BigDecimal(unreceived), Date.valueOf(dueDate), status);
    }

    private static PageRequest request(String customerCode) {
        return new PageRequest(1, 20, null, null, Map.of("customerCode", customerCode));
    }

    private static FieldMasker denyAllMasker() {
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.currentFieldCodes()).thenReturn(Set.of());
        return new FieldMasker(mock(SensitiveFieldRegistry.class), permissions);
    }

    private static void login() {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }
}
