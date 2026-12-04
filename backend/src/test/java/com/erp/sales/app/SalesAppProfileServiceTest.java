package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import com.erp.system.OperationLogService;
import com.erp.system.PasswordService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.contains;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;

/** 个人资料（屏30）与只读收款账户（屏31）真实迁移 + H2 行为验证。 */
class SalesAppProfileServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesAppProfileService profile;
    private PasswordService passwordService;
    private OperationLogService opLog;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_profile_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,mobile,department,"
                        + "position,parent_salesman,status) VALUES"
                        + "('E1','S001','张三','13800112233','销售一部','业务员','王海','NORMAL'),"
                        + "('E2','S002','李四',NULL,'销售二部','业务员',NULL,'NORMAL'),"
                        + "('E3','S003','王海',NULL,'销售一部','主管',NULL,'NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL')");
        passwordService = new PasswordService(jdbc);
        opLog = mock(OperationLogService.class);
        profile = new SalesAppProfileService(jdbc, new SalesAppContext(jdbc),
                passwordService, opLog);
        login("E1", "W1");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void detailReturnsIdentityWarehouseRolesAndReliableSupervisor() {
        Map<String, Object> out = profile.detail();

        assertThat(out).containsEntry("employeeId", "E1")
                .containsEntry("employeeCode", "S001")
                .containsEntry("employeeName", "张三")
                .containsEntry("mobile", "13800112233")
                .containsEntry("department", "销售一部")
                .containsEntry("position", "业务员")
                .containsEntry("warehouseId", "W1")
                .containsEntry("warehouseName", "华东仓");
        assertThat(out).containsEntry("roleCodes", List.of("SALES_APP_ROLE"))
                .containsEntry("primaryRoleCode", "SALES_APP_ROLE");
        @SuppressWarnings("unchecked")
        Map<String, Object> supervisor = (Map<String, Object>) out.get("supervisor");
        assertThat(supervisor).containsEntry("name", "王海").containsEntry("code", "S003");
        // 人员档案无可靠片区字段，不返回伪片区
        assertThat(out).doesNotContainKey("territory");
    }

    @Test
    void detailNullsMissingOrAmbiguousSupervisor() {
        // 王海唯一 → S003；再加一个同名王海 → 重名不猜
        Map<String, Object> single = profile.detail();
        assertThat(single.get("supervisor")).isNotNull();

        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E4','S004','王海','NORMAL')");
        Map<String, Object> ambiguous = profile.detail();
        assertThat(ambiguous.get("supervisor")).isNull();

        // 空主管档案：parent_salesman 为 NULL → null
        login("E2", "W1");
        Map<String, Object> empty = profile.detail();
        assertThat(empty).containsEntry("employeeCode", "S002")
                .containsEntry("mobile", null);
        assertThat(empty.get("supervisor")).isNull();
    }

    @Test
    void changePasswordRejectsWrongOldPassword() {
        userFixture();
        assertThatThrownBy(() -> profile.changePassword("Wrong123!", "NewPass456!"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("原密码不正确");
        verify(opLog).logFail(eq("system.user"), eq("CHANGE_PASSWORD"), eq("sales01"), eq("原密码错误"));
    }

    @Test
    void changePasswordRejectsWeakAndSamePasswords() {
        userFixture();
        assertThatThrownBy(() -> profile.changePassword("OldPass123!", "abc12345"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("至少 3 种");
        assertThatThrownBy(() -> profile.changePassword("OldPass123!", "OldPass123!"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不能与原密码相同");
        assertThatThrownBy(() -> profile.changePassword("OldPass123!", "  "))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("新密码不能为空");
    }

    @Test
    void changePasswordRejectsReuseWithinRecentThree() {
        userFixture();
        String current = currentHash();
        passwordService.recordHistory("U1", current);
        passwordService.recordHistory("U1", passwordService.encode("UsedPass456!"));
        passwordService.recordHistory("U1", passwordService.encode("OldPass456!"));

        assertThatThrownBy(() -> profile.changePassword("OldPass123!", "UsedPass456!"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("最近 3 次");
        assertThatThrownBy(() -> profile.changePassword("OldPass123!", "OldPass123!"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不能与原密码相同");
    }

    @Test
    void changePasswordSuccessUpdatesHashHistoryAndAuditsWithoutPassword() {
        userFixture();
        String current = currentHash();
        passwordService.recordHistory("U1", current);
        passwordService.recordHistory("U1", passwordService.encode("UsedPass456!"));
        passwordService.recordHistory("U1", passwordService.encode("OldPass456!"));

        profile.changePassword("OldPass123!", "NewPass456!");

        String stored = jdbc.queryForObject(
                "SELECT password FROM sys_user_runtime WHERE user_id='U1'", String.class);
        assertThat(passwordService.matches("NewPass456!", stored)).isTrue();
        assertThat(jdbc.queryForObject(
                "SELECT must_change_pwd FROM sys_user_runtime WHERE user_id='U1'", Boolean.class))
                .isFalse();
        // 历史裁剪到最近 3 条，且新哈希已入历史（换密后旧密码即入近 3 次）
        List<Map<String, Object>> history = jdbc.queryForList(
                "SELECT password_hash FROM sys_pwd_history WHERE user_id='U1'");
        assertThat(history).hasSize(3);
        assertThat(history).anyMatch(row -> passwordService
                .matches("NewPass456!", String.valueOf(row.get("PASSWORD_HASH"))));
        // 审计日志记录本人，且绝不携带任何密码
        verify(opLog).logSensitive(eq("system.user"), eq("CHANGE_PASSWORD"), eq("用户"),
                eq("U1"), eq("sales01"), contains("张三"));
        verify(opLog, never()).logSensitive(org.mockito.ArgumentMatchers.any(),
                org.mockito.ArgumentMatchers.any(), org.mockito.ArgumentMatchers.any(),
                org.mockito.ArgumentMatchers.any(), org.mockito.ArgumentMatchers.contains("NewPass456!"),
                org.mockito.ArgumentMatchers.any());
    }

    @Test
    void accountsReturnsOnlyOwnNormalEnabledBindingsWithoutBalance() {
        fundAccount("FA1", "FA-APP-1", "微信账户", "WECHAT", true, "NORMAL", "WECHAT", 10,
                "wx_8821@glt", "公司微信户", "900.00", null, new BigDecimal("50000.00"));
        fundAccount("FA2", "FA-APP-2", "支付宝账户", "ALIPAY", false, "NORMAL", "ALIPAY", 20,
                "glt@alipay.com", "公司支付宝", "800.00", null, null);
        fundAccount("FA3", "FA-APP-3", "停用账户", "BANK", true, "DISABLED", "BANK", 30,
                "3301882188821", "停用户", "700.00", null, new BigDecimal("100000.00"));
        fundAccount("FA4", "FA-APP-4", "绑定停用账户", "CASH", true, "NORMAL", "CASH", 40,
                "cash-1", "绑定停用户", "600.00", null, null);
        fundAccount("FA5", "FA-APP-5", "他人账户", "WECHAT", true, "NORMAL", "WECHAT", 50,
                "wx-other", "他人户", "500.00", null, null);
        fundAccount("FA6", "FA-APP-6", "银行卡账户", "BANK", true, "NORMAL", "BANK", 60,
                "3301 8821 8821", "公司收款户", "400.00", "建设银行 城东支行", new BigDecimal("100000.00"));
        bind("B1", "E1", "FA1", "NORMAL");
        bind("B2", "E1", "FA2", "NORMAL");
        bind("B3", "E1", "FA3", "NORMAL");
        bind("B4", "E1", "FA4", "DISABLED");
        bind("B5", "E2", "FA5", "NORMAL");
        bind("B6", "E1", "FA6", "NORMAL");

        List<Map<String, Object>> accounts = profile.accounts();

        assertThat(accounts).hasSize(2);
        Map<String, Object> first = accounts.get(0);
        assertThat(first).containsEntry("fundAccountId", "FA1")
                .containsEntry("paymentMethod", "WECHAT")
                .containsEntry("paymentMethodText", "微信")
                .containsEntry("accountName", "公司微信户")
                .containsEntry("accountNo", "wx_8821@glt")
                .containsEntry("bankName", null)
                .containsEntry("perSingleLimit", new BigDecimal("50000.00"));
        assertThat(first).doesNotContainKey("balance").doesNotContainKey("accountBalance");
        Map<String, Object> bank = accounts.get(1);
        assertThat(bank).containsEntry("fundAccountId", "FA6")
                .containsEntry("paymentMethod", "BANK")
                .containsEntry("paymentMethodText", "银行卡")
                .containsEntry("bankName", "建设银行 城东支行")
                .containsEntry("perSingleLimit", new BigDecimal("100000.00"));
        assertThat(accounts).extracting(a -> a.get("fundAccountId"))
                .containsExactly("FA1", "FA6");
    }

    private void fundAccount(String id, String code, String name, String accountType,
                             boolean enabled, String status, String method, int sortOrder,
                             String accountNo, String accountName, String balance,
                             String bankName, BigDecimal limit) {
        jdbc.update("INSERT INTO base_fund_account(fund_account_id,fund_account_code,fund_account_name,"
                        + "account_type,balance,status,sales_app_enabled,sales_app_payment_method,"
                        + "sales_app_sort_order,sales_app_account_no,sales_app_account_name,"
                        + "bank_name,per_single_limit) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                id, code, name, accountType, new BigDecimal(balance), status, enabled, method,
                sortOrder, accountNo, accountName, bankName, limit);
    }

    private void bind(String id, String employeeId, String fundAccountId, String status) {
        jdbc.update("INSERT INTO sales_app_employee_fund_account(binding_id,employee_id,"
                + "fund_account_id,status) VALUES(?,?,?,?)", id, employeeId, fundAccountId, status);
    }

    private void userFixture() {
        jdbc.update("INSERT INTO sys_user_runtime(user_id,username,display_name,password,status) "
                + "VALUES('U1','sales01','张三',?, 'NORMAL')", currentHash());
    }

    private String currentHash() {
        return passwordService.encode("OldPass123!");
    }

    private void login(String employeeId, String warehouseId) {
        CurrentUser.set(CurrentUser.of("U1", "sales01", "张三", employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", warehouseId));
    }
}
