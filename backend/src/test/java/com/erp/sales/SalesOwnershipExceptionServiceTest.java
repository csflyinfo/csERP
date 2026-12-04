package com.erp.sales;

import com.erp.common.security.CurrentUser;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/** 历史归属人工核对：白名单修码、原快照保留、客户账户同步及防覆盖。 */
class SalesOwnershipExceptionServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesOwnershipExceptionService service;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_owner_review_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        service = new SalesOwnershipExceptionService(jdbc);
        CurrentUser.set(CurrentUser.of("U1", "admin", "管理员", null,
                Set.of("SYS_ADMIN"), "SYS_ADMIN", "ERP", null));
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,department,status) "
                + "VALUES('E1','E001','确认业务员','销售一部','NORMAL'),"
                + "('E2','E002','离职业务员','销售二部','DISABLED')");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void historicalOrderResolutionOnlyAddsCodeAndLeavesAudit() {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer,salesman,bill_date) "
                + "VALUES('O1','SO1','客户一','历史姓名','2026-09-01')");
        exception("EX1", "sales_order", "O1", "SO1", "历史姓名");

        Map<String, Object> result = service.resolve(Map.of(
                "exceptionId", "EX1", "employeeCode", "E001", "remark", "纸质订单确认"));

        assertThat(result).containsEntry("status", "RESOLVED").containsEntry("salesmanCode", "E001");
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM sales_order WHERE order_id='O1'", String.class))
                .isEqualTo("E001");
        assertThat(jdbc.queryForObject("SELECT salesman FROM sales_order WHERE order_id='O1'", String.class))
                .isEqualTo("历史姓名");
        Map<String, Object> closed = jdbc.queryForMap(
                "SELECT status,resolved_by,remark,resolved_at FROM sales_ownership_backfill_exception WHERE exception_id='EX1'");
        assertThat(closed.get("STATUS")).isEqualTo("RESOLVED");
        assertThat(closed.get("RESOLVED_BY")).isEqualTo("管理员");
        assertThat(closed.get("REMARK")).isEqualTo("纸质订单确认");
        assertThat(closed.get("RESOLVED_AT")).isNotNull();
        assertThat((Long) service.page(Map.of("status", "OPEN")).get("total")).isZero();
        assertThat((Long) service.page(Map.of("status", "RESOLVED")).get("total")).isEqualTo(1);
        assertThat(service.employees("离职")).extracting(row -> row.get("employeeCode")).containsExactly("E002");
        assertThatThrownBy(() -> service.resolve(Map.of(
                "exceptionId", "EX1", "employeeCode", "E002", "remark", "重复核对")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已核对");
    }

    @Test
    void customerResolutionSynchronizesCurrentAccountWithoutChangingBalancesOrOverwritingCodes() {
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman) "
                + "VALUES('C1','C001','客户一','旧负责人'),('C2','C002','客户二','已有负责人')");
        jdbc.update("UPDATE base_customer SET salesman_code='E002' WHERE customer_code='C002'");
        jdbc.update("INSERT INTO fin_customer_account(customer_code,customer_name,salesman,ar_balance,advance_balance) "
                + "VALUES('C001','客户一','旧负责人',88,22)");
        exception("EX2", "base_customer", "C001", "C001", "旧负责人");
        exception("EX3", "base_customer", "C002", "C002", "已有负责人");

        service.resolve(Map.of("exceptionId", "EX2", "employeeCode", "E001", "remark", "客户档案确认"));

        Map<String, Object> account = jdbc.queryForMap(
                "SELECT salesman,salesman_code,ar_balance,advance_balance FROM fin_customer_account WHERE customer_code='C001'");
        assertThat(account.get("SALESMAN")).isEqualTo("确认业务员");
        assertThat(account.get("SALESMAN_CODE")).isEqualTo("E001");
        assertThat((BigDecimal) account.get("AR_BALANCE")).isEqualByComparingTo("88");
        assertThat((BigDecimal) account.get("ADVANCE_BALANCE")).isEqualByComparingTo("22");

        assertThatThrownBy(() -> service.resolve(Map.of(
                "exceptionId", "EX3", "employeeCode", "E001", "remark", "试图覆盖")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已存在人员编号");
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM base_customer WHERE customer_code='C002'", String.class))
                .isEqualTo("E002");
        assertThat(jdbc.queryForObject("SELECT status FROM sales_ownership_backfill_exception WHERE exception_id='EX3'",
                String.class)).isEqualTo("OPEN");
    }

    private void exception(String id, String table, String key, String no, String name) {
        jdbc.update("INSERT INTO sales_ownership_backfill_exception(exception_id,table_name,record_key,record_no,"
                + "salesman_name,reason) VALUES(?,?,?,?,?,'NO_MATCH')", id, table, key, no, name);
    }
}
