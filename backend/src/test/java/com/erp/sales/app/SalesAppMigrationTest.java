package com.erp.sales.app;

import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

/** 在 V133 历史库植入归属异常，再真实执行 V134～V136，验证回填不靠猜测。 */
class SalesAppMigrationTest {

    @Test
    void backfillsOnlyUniqueNamesAndPropagatesDeterministicSources() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_migration;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        migrate(dataSource, "133");
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);

        insertEmployee(jdbc, "EMP1", "E001", "唯一业务员", "NORMAL");
        insertEmployee(jdbc, "EMP2", "E002", "重名业务员", "NORMAL");
        insertEmployee(jdbc, "EMP3", "E003", "重名业务员", "NORMAL");
        insertEmployee(jdbc, "EMP4", "E004", "离职业务员", "DISABLED");

        insertCustomer(jdbc, "C001", "唯一业务员");
        insertCustomer(jdbc, "C002", "重名业务员");
        insertCustomer(jdbc, "C003", "缺档业务员");
        insertOrder(jdbc, "O001", "SO001", "唯一业务员");
        insertOrder(jdbc, "O002", "SO002", "重名业务员");
        insertOrder(jdbc, "O003", "SO003", "缺档业务员");
        insertOrder(jdbc, "O004", "SO004", "离职业务员");
        insertOutbound(jdbc, "B001", "OB001", "SO001", "唯一业务员");
        insertOutbound(jdbc, "B002", "OB002", null, "唯一业务员");
        insertOutbound(jdbc, "B003", "OB003", "SO002", "重名业务员");
        insertReceipt(jdbc, "R001", "SR001", "OB001", "SO001");
        insertReceipt(jdbc, "R002", "SR002", "OB002", null);
        insertReceipt(jdbc, "R003", "SR003", "OB003", "SO002");

        jdbc.update("INSERT INTO sales_return_apply (apply_id,apply_no,source_outbound_no,bill_date) VALUES ('A001','RA001','OB001','2026-01-01')");
        jdbc.update("INSERT INTO sales_return_inbound (inbound_id,inbound_no,source_apply_no,bill_date) VALUES ('I001','RI001','RA001','2026-01-02')");
        jdbc.update("INSERT INTO fin_ar (ar_id,ar_no,source_bill,customer,salesman) VALUES ('AR001','AR202601001','SR001','客户一','唯一业务员')");
        jdbc.update("INSERT INTO fin_receipt_bill (receipt_id,receipt_no,object_name,fund_account,source_ar_no) VALUES ('FB001','SK001','客户一','现金','AR202601001')");

        migrate(dataSource, null);

        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM base_customer WHERE customer_code='C001'"));
        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM sales_order WHERE order_id='O001'"));
        assertEquals("E004", string(jdbc, "SELECT salesman_code FROM sales_order WHERE order_id='O004'"));
        assertNull(string(jdbc, "SELECT salesman_code FROM sales_order WHERE order_id='O002'"));
        assertNull(string(jdbc, "SELECT salesman_code FROM sales_order WHERE order_id='O003'"));

        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM sales_receipt WHERE receipt_id='R001'"));
        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM sales_receipt WHERE receipt_id='R002'"));
        assertEquals("唯一业务员", string(jdbc, "SELECT salesman FROM sales_receipt WHERE receipt_id='R001'"));
        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM sales_return_apply WHERE apply_id='A001'"));
        assertEquals("唯一业务员", string(jdbc, "SELECT salesman FROM sales_return_apply WHERE apply_id='A001'"));
        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM sales_return_inbound WHERE inbound_id='I001'"));
        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM fin_ar WHERE ar_id='AR001'"));
        assertEquals("E001", string(jdbc, "SELECT salesman_code FROM fin_receipt_bill WHERE receipt_id='FB001'"));
        assertEquals("唯一业务员", string(jdbc, "SELECT salesman FROM fin_receipt_bill WHERE receipt_id='FB001'"));
        assertEquals("DELIVERY", string(jdbc, "SELECT delivery_type FROM sales_order WHERE order_id='O001'"));

        assertEquals(List.of("AMBIGUOUS_NAME", "NO_MATCH"), jdbc.queryForList(
                "SELECT reason FROM sales_ownership_backfill_exception WHERE table_name='sales_order' ORDER BY reason",
                String.class));
        assertEquals(32, jdbc.queryForObject(
                "SELECT MAX(LENGTH(exception_id)) FROM sales_ownership_backfill_exception", Integer.class));
    }

    private static void migrate(DriverManagerDataSource dataSource, String target) {
        var configured = Flyway.configure().dataSource(dataSource)
                .locations("classpath:db/migration").baselineOnMigrate(true).baselineVersion("0");
        if (target != null) configured.target(target);
        configured.load().migrate();
    }

    private static String string(JdbcTemplate jdbc, String sql) {
        return jdbc.queryForObject(sql, String.class);
    }

    private static void insertEmployee(JdbcTemplate jdbc, String id, String code, String name, String status) {
        jdbc.update("INSERT INTO base_employee (employee_id,employee_code,employee_name,status) VALUES (?,?,?,?)",
                id, code, name, status);
    }

    private static void insertCustomer(JdbcTemplate jdbc, String code, String salesman) {
        jdbc.update("INSERT INTO base_customer (customer_id,customer_code,customer_name,salesman) VALUES (?,?,?,?)",
                "ID_" + code, code, "客户" + code, salesman);
    }

    private static void insertOrder(JdbcTemplate jdbc, String id, String no, String salesman) {
        jdbc.update("INSERT INTO sales_order (order_id,order_no,customer,salesman,bill_date) VALUES (?,?,?,?,'2026-01-01')",
                id, no, "客户一", salesman);
    }

    private static void insertOutbound(JdbcTemplate jdbc, String id, String no, String sourceOrder, String salesman) {
        jdbc.update("INSERT INTO sales_outbound (outbound_id,outbound_no,source_order,customer,salesman,bill_date) VALUES (?,?,?,?,?,'2026-01-01')",
                id, no, sourceOrder, "客户一", salesman);
    }

    private static void insertReceipt(JdbcTemplate jdbc, String id, String no, String outboundNo, String orderNo) {
        jdbc.update("INSERT INTO sales_receipt (receipt_id,receipt_no,source_outbound_no,source_order_no,receipt_date) VALUES (?,?,?,?,'2026-01-01')",
                id, no, outboundNo, orderNo);
    }
}
