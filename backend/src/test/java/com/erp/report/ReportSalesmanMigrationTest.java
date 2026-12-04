package com.erp.report;

import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import static org.assertj.core.api.Assertions.assertThat;

/** 受控 V136→V137 升级：只补可唯一证明的历史编号，并把 DWS 主键切换到人员编号。 */
class ReportSalesmanMigrationTest {

    @Test
    void upgradeBackfillsOnlyUniqueNamesAndAllowsSameNameDifferentCodes() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:rpt_sales_owner_migration;MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        migrate(dataSource, "136");
        JdbcTemplate jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','E001','唯一历史','NORMAL'),('E2','E002','重名历史','NORMAL'),"
                + "('E3','E003','重名历史','NORMAL')");
        jdbc.update("INSERT INTO rpt_dws_sales_d(bill_date,customer_code,salesman,goods_code,warehouse,signed_amount) "
                + "VALUES('2026-09-10','C001','唯一历史','G001','一仓',100),"
                + "('2026-09-11','C002','重名历史','G001','一仓',200)");
        jdbc.update("INSERT INTO rpt_dws_sales_bill_d(bill_date,bill_no,bill_type,customer_code,salesman,signed_amount) "
                + "VALUES('2026-09-10','SR1','SIGN','C001','唯一历史',100),"
                + "('2026-09-11','SR2','SIGN','C002','重名历史',200)");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code) "
                + "VALUES('C1','C001','客户一','现任业务员','E002')");
        jdbc.update("INSERT INTO fin_customer_account(customer_code,customer_name,salesman,ar_balance,advance_balance) "
                + "VALUES('C001','客户一','历史业务员',88,22)");

        migrate(dataSource, null);

        assertThat(jdbc.queryForObject("SELECT salesman_code FROM rpt_dws_sales_d WHERE customer_code='C001'",
                String.class)).isEqualTo("E001");
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM rpt_dws_sales_d WHERE customer_code='C002'",
                String.class)).isEmpty();
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM rpt_dws_sales_bill_d WHERE bill_no='SR1'",
                String.class)).isEqualTo("E001");
        assertThat(jdbc.queryForObject("SELECT salesman_code FROM rpt_dws_sales_bill_d WHERE bill_no='SR2'",
                String.class)).isEmpty();

        // 旧主键按姓名会冲突；新主键按编号必须允许同名不同人的同粒度汇总行。
        jdbc.update("INSERT INTO rpt_dws_sales_d(bill_date,customer_code,salesman,salesman_code,goods_code,"
                + "warehouse,biz_type,signed_amount) VALUES('2026-09-10','C001','唯一历史','E002','G001','一仓',"
                + "'NORMAL',50)");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM rpt_dws_sales_d WHERE customer_code='C001'",
                Integer.class)).isEqualTo(2);

        assertThat(jdbc.queryForObject("SELECT salesman_code FROM fin_customer_account WHERE customer_code='C001'",
                String.class)).isEqualTo("E002");
        assertThat(jdbc.queryForObject("SELECT ar_balance FROM fin_customer_account WHERE customer_code='C001'",
                java.math.BigDecimal.class)).isEqualByComparingTo("88");
        assertThat(jdbc.queryForObject("SELECT advance_balance FROM fin_customer_account WHERE customer_code='C001'",
                java.math.BigDecimal.class)).isEqualByComparingTo("22");
    }

    private static void migrate(DriverManagerDataSource dataSource, String target) {
        var configured = Flyway.configure().dataSource(dataSource)
                .locations("classpath:db/migration").baselineOnMigrate(true).baselineVersion("0");
        if (target != null) configured.target(target);
        configured.load().migrate();
    }
}
