package com.erp.finance.init;

import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.init.InitSupport;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyBoolean;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 真实 H2 验证应收期初过账同步业务员编号，不对重名或缺档人员猜测归属。 */
class ArInitOwnershipTest {

    @Test
    void postResolvesUniqueSalesmanAndKeepsBlankOwnershipBlank() {
        JdbcTemplate jdbc = migratedJdbc("ar_init_ownership");
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','业务员一','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name) "
                + "VALUES('C1','C001','客户一'),('C2','C002','客户二')");
        ArInitService service = service(jdbc);
        service.saveLine(line("C001", "业务员一", "10"));
        service.saveLine(line("C002", "", "20"));

        Map<String, Object> result = service.post();

        assertThat(result.get("lineCount")).isEqualTo(2);
        assertThat((BigDecimal) result.get("totalAmount")).isEqualByComparingTo("30.00");
        Map<String, Object> owned = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_ar WHERE customer='客户一'");
        assertThat(owned.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(owned.get("SALESMAN_CODE")).isEqualTo("S001");
        Map<String, Object> blank = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM fin_ar WHERE customer='客户二'");
        assertThat(blank.get("SALESMAN")).isNull();
        assertThat(blank.get("SALESMAN_CODE")).isNull();
    }

    @Test
    void postRejectsDuplicateSalesmanNamesBeforeGeneratingAr() {
        JdbcTemplate jdbc = migratedJdbc("ar_init_duplicate_ownership");
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','业务员一','NORMAL'),('E2','S002','业务员一','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name) "
                + "VALUES('C1','C001','客户一')");
        ArInitService service = service(jdbc);
        service.saveLine(line("C001", "业务员一", "10"));

        assertThatThrownBy(service::post)
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("应收期初业务员姓名不唯一，请先按工号核对：业务员一");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar", Integer.class)).isZero();
    }

    private static ArInitService service(JdbcTemplate jdbc) {
        SysParamService params = mock(SysParamService.class);
        when(params.getBool(anyString(), anyBoolean())).thenReturn(false);
        InitSupport support = new InitSupport(jdbc, params,
                mock(BizDayCloseGuard.class), mock(OperationLogService.class));
        return new ArInitService(jdbc, support, new BillNoGenerator(jdbc),
                new com.erp.finance.account.CustomerAccountService(jdbc, mock(OperationLogService.class)));
    }

    private static Map<String, Object> line(String customerCode, String salesman, String amount) {
        return Map.of("customerCode", customerCode, "customerName", "导入名称",
                "arAmount", amount, "salesman", salesman);
    }

    private static JdbcTemplate migratedJdbc(String name) {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:" + name + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        return new JdbcTemplate(dataSource);
    }
}
