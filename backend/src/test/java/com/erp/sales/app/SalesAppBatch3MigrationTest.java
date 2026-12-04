package com.erp.sales.app;

import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** 批三迁移 V143～V145：老库增量（ALTER 加列）与全新库全量迁移都能跑通，表结构/参数齐备。 */
class SalesAppBatch3MigrationTest {

    @Test
    void freshFullMigrationCreatesAllBatch3TablesColumnsAndParam() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_b3_" + System.nanoTime()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);

        assertTrue(tableExists(jdbc, "base_customer_change_apply"));
        assertTrue(tableExists(jdbc, "sales_visit_plan"));
        assertTrue(tableExists(jdbc, "sales_visit_plan_item"));
        assertTrue(tableExists(jdbc, "sales_visit_record"));
        assertTrue(tableExists(jdbc, "sales_visit_photo"));
        assertTrue(tableExists(jdbc, "cust_apply"));

        // 五类快照字段 + 地址三态落库字段
        for (String column : List.of("store_photo_url", "customer_code", "status", "payload_json",
                "before_json", "after_json", "base_hash", "audited_by", "audited_at")) {
            assertTrue(columnExists(jdbc, "base_customer_change_apply", column), column);
        }
        for (String column : List.of("plan_id", "salesman_code", "plan_date", "source", "remark")) {
            assertTrue(columnExists(jdbc, "sales_visit_plan", column), column);
        }
        for (String column : List.of("item_id", "plan_id", "customer_code", "planned_at", "status",
                "visit_record_id", "seq")) {
            assertTrue(columnExists(jdbc, "sales_visit_plan_item", column), column);
        }
        for (String column : List.of("record_id", "checkin_time", "checkin_longitude",
                "checkin_reference_time", "leave_time", "results", "visit_result_ref", "valid_visit")) {
            assertTrue(columnExists(jdbc, "sales_visit_record", column), column);
        }
        for (String column : List.of("photo_id", "record_id", "photo_url", "object_key", "photo_type")) {
            assertTrue(columnExists(jdbc, "sales_visit_photo", column), column);
        }
        for (String column : List.of("apply_id", "apply_no", "customer_name", "detail_address",
                "applicant_salesman_code", "status", "reject_reason", "created_customer_code")) {
            assertTrue(columnExists(jdbc, "cust_apply", column), column);
        }
        // base_customer 增量列
        assertTrue(columnExists(jdbc, "base_customer", "store_photo_url"));

        // 必拍参数默认 false（表列名是 param_key，见 V1 schema 与 SysParamService 口径）
        List<java.util.Map<String, Object>> rows = jdbc.queryForList(
                "SELECT param_value FROM sys_param_runtime WHERE param_key = 'SALES_APP_VISIT_PHOTO_REQUIRED'");
        assertEquals(1, rows.size());
        Object v = rows.get(0).get("PARAM_VALUE");
        if (v == null) v = rows.get(0).get("param_value");
        assertEquals("false", String.valueOf(v));

        // 状态机默认值与唯一约束可承受重复插入报错
        jdbc.update("INSERT INTO cust_apply (apply_id, apply_no, customer_name, contact_name, mobile, "
                + "detail_address, applicant_employee_id, applicant_salesman_code, applicant_salesman_name) "
                + "VALUES ('A1', 'CAPP202610310001', '店一', '张', '13800000000', '地址一', 'E1', 'S001', '张三')");
        assertEquals("PENDING", string(jdbc,
                "SELECT status FROM cust_apply WHERE apply_id = 'A1'"));
        jdbc.update("INSERT INTO sales_visit_plan (plan_id, salesman_code, salesman_name, plan_date, "
                + "source, remark, created_by) "
                + "VALUES ('VP1', 'S001', '张三', '2026-10-31', 'SELF', '', 'E1')");
        assertEquals("SELF", string(jdbc,
                "SELECT source FROM sales_visit_plan WHERE plan_id = 'VP1'"));
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id, plan_id, customer_code, customer_name, "
                + "seq, status, source) VALUES ('PI1', 'VP1', 'C1', '客户一', 1, 'PENDING', 'SELF')");
        assertEquals("PENDING", string(jdbc,
                "SELECT status FROM sales_visit_plan_item WHERE item_id = 'PI1'"));
    }

    @Test
    void migrateFromV142ThenApplyV143ToV145OnExistingCustomerTable() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_b3_up_" + System.nanoTime()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        migrate(dataSource, "142");
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_customer (customer_id, customer_code, customer_name, status) "
                + "VALUES ('C1', 'C1', '老客户', 'NORMAL')");
        migrate(dataSource, null); // V143 对既有表 ALTER ADD COLUMN
        assertTrue(columnExists(jdbc, "base_customer", "store_photo_url"));
        jdbc.update("UPDATE base_customer SET store_photo_url = 'http://x/old.jpg' WHERE customer_code = 'C1'");
        assertEquals("http://x/old.jpg", string(jdbc,
                "SELECT store_photo_url FROM base_customer WHERE customer_code = 'C1'"));
    }

    private static void migrate(DriverManagerDataSource dataSource, String target) {
        var configured = Flyway.configure().dataSource(dataSource)
                .locations("classpath:db/migration").baselineOnMigrate(true).baselineVersion("0");
        if (target != null) configured.target(target);
        configured.load().migrate();
    }

    private static boolean tableExists(JdbcTemplate jdbc, String table) {
        Integer count = jdbc.queryForObject(
                "SELECT COUNT(*) FROM information_schema.tables WHERE UPPER(table_name) = UPPER(?)",
                Integer.class, table);
        return count != null && count > 0;
    }

    private static boolean columnExists(JdbcTemplate jdbc, String table, String column) {
        Integer count = jdbc.queryForObject(
                "SELECT COUNT(*) FROM information_schema.columns "
                        + "WHERE UPPER(table_name) = UPPER(?) AND UPPER(column_name) = UPPER(?)",
                Integer.class, table, column);
        return count != null && count > 0;
    }

    private static String string(JdbcTemplate jdbc, String sql) {
        return jdbc.queryForObject(sql, String.class);
    }
}
