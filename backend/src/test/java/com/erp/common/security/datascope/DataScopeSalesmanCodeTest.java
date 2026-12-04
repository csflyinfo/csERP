package com.erp.common.security.datascope;

import com.erp.common.security.CurrentUser;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;

class DataScopeSalesmanCodeTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private DataScopeService service;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:data_scope_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        jdbc = new JdbcTemplate(dataSource);
        service = new DataScopeService(jdbc);
        jdbc.execute("CREATE TABLE base_employee (employee_id VARCHAR(32),employee_code VARCHAR(50),employee_name VARCHAR(100))");
        jdbc.execute("CREATE TABLE base_warehouse (warehouse_id VARCHAR(32),warehouse_name VARCHAR(100))");
        jdbc.execute("CREATE TABLE base_customer (customer_name VARCHAR(100),salesman VARCHAR(100),salesman_code VARCHAR(50))");
        jdbc.execute("CREATE TABLE sales_order (order_no VARCHAR(50),salesman VARCHAR(100),salesman_code VARCHAR(50),warehouse VARCHAR(100),creator_name VARCHAR(100))");
        jdbc.execute("CREATE TABLE sys_role_runtime (role_id VARCHAR(32),status VARCHAR(20))");
        jdbc.execute("CREATE TABLE sys_user_role_rel (user_id VARCHAR(32),role_id VARCHAR(32))");
        jdbc.execute("CREATE TABLE sys_role_data_scope (role_id VARCHAR(32),scope_type VARCHAR(30),scope_value VARCHAR(500))");
        jdbc.execute("CREATE TABLE sys_user_data_scope (user_id VARCHAR(32),scope_type VARCHAR(30),scope_value VARCHAR(500))");
        jdbc.execute("CREATE TABLE sys_user_warehouse (user_id VARCHAR(32),warehouse_id VARCHAR(32))");
        jdbc.update("INSERT INTO base_employee VALUES ('EMP1','E001','现名')");
        jdbc.update("INSERT INTO base_warehouse VALUES ('W1','一仓'),('W2','二仓')");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void salesmanUsesCodeFirstAndOnlyLegacyRowsFallBackToName() {
        login("U1", "W1");
        grant("U1", "R1", "SALESMAN", "SELF");
        jdbc.update("INSERT INTO sales_order VALUES ('O_CODE','改名前','E001','一仓','管理员')");
        jdbc.update("INSERT INTO sales_order VALUES ('O_OTHER_CODE','现名','E002','一仓','管理员')");
        jdbc.update("INSERT INTO sales_order VALUES ('O_LEGACY_NULL','现名',NULL,'一仓','管理员')");
        jdbc.update("INSERT INTO sales_order VALUES ('O_LEGACY_EMPTY','现名','','一仓','管理员')");
        jdbc.update("INSERT INTO sales_order VALUES ('O_OTHER_WAREHOUSE','现名',NULL,'二仓','管理员')");

        var scope = service.target().warehouse("o.warehouse")
                .salesman("o.salesman", "o.salesman_code").creator("o.creator_name").build();
        StringBuilder sql = new StringBuilder("SELECT o.order_no FROM sales_order o WHERE 1=1");
        List<Object> args = new ArrayList<>();
        scope.appendTo(sql, args);
        sql.append(" ORDER BY o.order_no");

        assertEquals(List.of("O_CODE", "O_LEGACY_EMPTY", "O_LEGACY_NULL"),
                jdbc.queryForList(sql.toString(), String.class, args.toArray()));
    }

    @Test
    void duplicateEmployeeNamesNeverFallBackForLegacyRows() {
        jdbc.update("INSERT INTO base_employee VALUES ('EMP2','E002','现名')");
        login("U1", "W1");
        grant("U1", "R1", "SALESMAN", "SELF");
        jdbc.update("INSERT INTO sales_order VALUES ('O_CODE','改名前','E001','一仓','管理员')");
        jdbc.update("INSERT INTO sales_order VALUES ('O_AMBIGUOUS','现名',NULL,'一仓','管理员')");

        var scope = service.target().salesman("o.salesman", "o.salesman_code").build();
        StringBuilder sql = new StringBuilder("SELECT o.order_no FROM sales_order o WHERE 1=1");
        List<Object> args = new ArrayList<>();
        scope.appendTo(sql, args);

        assertEquals(List.of("O_CODE"), jdbc.queryForList(sql.toString(), String.class, args.toArray()));
    }

    @Test
    void customerSelfUsesCodeFirstAndLegacyNameFallback() {
        login("U1", "W1");
        grant("U1", "R1", "CUSTOMER", "SELF");
        jdbc.update("INSERT INTO base_customer VALUES ('编号命中','改名前','E001')");
        jdbc.update("INSERT INTO base_customer VALUES ('他人编号','现名','E002')");
        jdbc.update("INSERT INTO base_customer VALUES ('历史空编号','现名',NULL)");
        jdbc.update("INSERT INTO base_customer VALUES ('历史空字符串','现名','')");

        var scope = service.target().customer("c.customer_name").archiveMode().build();
        StringBuilder sql = new StringBuilder("SELECT c.customer_name FROM base_customer c WHERE 1=1");
        List<Object> args = new ArrayList<>();
        scope.appendTo(sql, args);
        sql.append(" ORDER BY c.customer_name");

        assertEquals(List.of("历史空字符串", "历史空编号", "编号命中"),
                jdbc.queryForList(sql.toString(), String.class, args.toArray()));
    }

    @Test
    void salesAppWarehouseParticipatesInScopeSignature() {
        grant("U1", "R1", "SALESMAN", "SELF");
        login("U1", "W1");
        String first = service.currentScopeSignature();
        login("U1", "W2");
        String second = service.currentScopeSignature();
        assertNotEquals(first, second);
    }

    private void login(String userId, String warehouseId) {
        CurrentUser.set(CurrentUser.of(userId, "sales", "现名", "EMP1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", warehouseId));
    }

    private void grant(String userId, String roleId, String scopeType, String value) {
        jdbc.update("INSERT INTO sys_role_runtime VALUES (?, 'NORMAL')", roleId);
        jdbc.update("INSERT INTO sys_user_role_rel VALUES (?,?)", userId, roleId);
        jdbc.update("INSERT INTO sys_role_data_scope VALUES (?,?,?)", roleId, scopeType, value);
    }
}
