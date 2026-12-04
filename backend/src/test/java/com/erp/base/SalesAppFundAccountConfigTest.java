package com.erp.base;

import com.erp.base.service.BaseCustomerService;
import com.erp.base.service.BaseSupplierService;
import com.erp.common.api.PageRequest;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.storage.StorageService;
import com.erp.system.OperationLogService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.transaction.support.TransactionTemplate;

import java.math.BigDecimal;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** 资金账户 APP 配置、业务员绑定及二维码对象路径的真实迁移/事务测试。 */
class SalesAppFundAccountConfigTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private BaseMasterController controller;
    private SalesAppFundAccountQrController qrController;
    private StorageService storage;
    private TransactionTemplate transaction;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_fund_config_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        transaction = new TransactionTemplate(new DataSourceTransactionManager(dataSource));
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.hasFunc(anyString())).thenReturn(true);
        controller = new BaseMasterController(jdbc, mock(BaseCustomerService.class),
                mock(BaseSupplierService.class), mock(OperationLogService.class), permissions,
                mock(FieldMasker.class));
        storage = mock(StorageService.class);
        qrController = new SalesAppFundAccountQrController(jdbc, storage);
        jdbc.update("INSERT INTO base_fund_account(fund_account_id,fund_account_code,fund_account_name,"
                + "account_type,balance,status,is_system) VALUES('FA-PARENT','PARENT-TEST','测试总账户',"
                + "'CASH',0,'NORMAL',TRUE)");
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status,is_salesman) "
                + "VALUES('E1','S001','业务员一','NORMAL',TRUE),('E2','S002','业务员二','NORMAL',TRUE),"
                + "('E3','S003','停用业务员','DISABLED',TRUE),('E4','S004','内勤','NORMAL',FALSE)");
    }

    @Test
    void savePersistsConfigurationAndReplacesBindingsWithEmployeeIds() {
        Map<String, Object> request = validRequest();
        request.put("salesAppEmployeeIds", List.of("E1", "E1", "E2"));
        assertThat(controller.save(request).code()).isEqualTo("0");

        Map<String, Object> saved = jdbc.queryForMap(
                "SELECT * FROM base_fund_account WHERE fund_account_code='FA-APP'");
        assertThat(saved.get("SALES_APP_ENABLED")).isEqualTo(true);
        assertThat(saved.get("SALES_APP_PAYMENT_METHOD")).isEqualTo("WECHAT");
        assertThat(saved.get("SALES_APP_QR_OBJECT_KEY")).isEqualTo("SALES_APP_CONFIG/FA-APP/qr.png");
        assertThat(jdbc.queryForList("SELECT employee_id FROM sales_app_employee_fund_account "
                        + "WHERE fund_account_id=? ORDER BY employee_id", saved.get("FUND_ACCOUNT_ID")))
                .extracting(row -> row.get("EMPLOYEE_ID")).containsExactly("E1", "E2");

        Map<String, Object> update = new HashMap<>();
        update.put("moduleCode", "fundAccount");
        update.put("mode", "edit");
        update.put("fundAccountCode", "FA-APP");
        update.put("salesAppEnabled", true);
        update.put("salesAppPaymentMethod", "CASH");
        update.put("salesAppEmployeeIds", List.of("E2"));
        assertThat(controller.save(update).code()).isEqualTo("0");
        assertThat(jdbc.queryForList("SELECT employee_id FROM sales_app_employee_fund_account "
                        + "WHERE fund_account_id=?", saved.get("FUND_ACCOUNT_ID")))
                .extracting(row -> row.get("EMPLOYEE_ID")).containsExactly("E2");

        var page = controller.fundAccountPage(new PageRequest(1, 200, null, null, Map.of()));
        Map<String, Object> row = page.data().records().stream()
                .filter(item -> "FA-APP".equals(item.get("fundAccountCode"))).findFirst().orElseThrow();
        assertThat(row.get("salesAppEmployeeIds")).isEqualTo(List.of("E2"));
    }

    @Test
    void enabledAccountRequiresMethodAndAtLeastOneActiveSalesman() {
        Map<String, Object> noEmployee = validRequest();
        noEmployee.put("salesAppEmployeeIds", List.of());
        assertThatThrownBy(() -> controller.save(noEmployee)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("至少绑定一名业务员");

        Map<String, Object> badMethod = validRequest();
        badMethod.put("salesAppPaymentMethod", "OTHER");
        assertThatThrownBy(() -> controller.save(badMethod)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("收款方式");

        Map<String, Object> disabledSalesman = validRequest();
        disabledSalesman.put("salesAppEnabled", false);
        disabledSalesman.put("salesAppEmployeeIds", List.of("E3"));
        assertThatThrownBy(() -> transaction.executeWithoutResult(status -> controller.save(disabledSalesman)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已停用");
        assertThat(count("base_fund_account", "fund_account_code='FA-APP'")).isZero();
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sales_app_employee_fund_account", Integer.class))
                .isZero();
    }

    @Test
    void systemFundAccountAllowsOnlySalesAppConfiguration() {
        Map<String, Object> request = validRequest();
        request.put("mode", "edit");
        request.put("fundAccountCode", "PARENT-TEST");
        request.put("fundAccountName", "不应修改内置账户名");
        request.put("parentCode", "FA-OTHER");
        request.put("accountType", "BANK");
        request.put("balance", new BigDecimal("999"));
        request.put("status", "DISABLED");
        request.put("isSystem", false);
        request.put("glAccountCode", "HACK");
        request.put("salesAppProofRequired", true);
        request.put("salesAppEmployeeIds", List.of("E2"));

        assertThat(controller.save(request).code()).isEqualTo("0");

        Map<String, Object> saved = jdbc.queryForMap(
                "SELECT * FROM base_fund_account WHERE fund_account_code='PARENT-TEST'");
        assertThat(saved.get("FUND_ACCOUNT_NAME")).isEqualTo("测试总账户");
        assertThat(saved.get("PARENT_CODE")).isNull();
        assertThat(saved.get("ACCOUNT_TYPE")).isEqualTo("CASH");
        assertThat((BigDecimal) saved.get("BALANCE")).isEqualByComparingTo("0");
        assertThat(saved.get("STATUS")).isEqualTo("NORMAL");
        assertThat(saved.get("IS_SYSTEM")).isEqualTo(true);
        assertThat(saved.get("GL_ACCOUNT_CODE")).isNull();
        assertThat(saved.get("SALES_APP_ENABLED")).isEqualTo(true);
        assertThat(saved.get("SALES_APP_PAYMENT_METHOD")).isEqualTo("WECHAT");
        assertThat(saved.get("SALES_APP_PROOF_REQUIRED")).isEqualTo(true);
        assertThat(saved.get("SALES_APP_ACCOUNT_NO")).isEqualTo("wx-001");
        assertThat(jdbc.queryForList("SELECT employee_id FROM sales_app_employee_fund_account "
                        + "WHERE fund_account_id='FA-PARENT' AND status='NORMAL'"))
                .extracting(row -> row.get("EMPLOYEE_ID")).containsExactly("E2");
    }

    @Test
    void qrUploadUsesServerControlledAccountObjectPathAndRejectsInvalidInput() throws Exception {
        jdbc.update("INSERT INTO base_fund_account(fund_account_id,fund_account_code,fund_account_name,"
                + "account_type,balance,status,is_system) VALUES('FA-QR','FA-QR','微信账户',"
                + "'WECHAT',0,'NORMAL',FALSE)");
        when(storage.upload(any(), eq("image/png"), anyString())).thenReturn("/uploads/qr.png");
        MockMultipartFile image = new MockMultipartFile("file", "qr.png", "image/png", new byte[]{1, 2});
        var response = qrController.upload("FA-QR", image);
        assertThat(response.code()).isEqualTo("0");
        assertThat(response.data().get("objectKey")).startsWith("SALES_APP_CONFIG/FA-QR/").endsWith(".png");
        assertThat(response.data()).containsEntry("url", "/uploads/qr.png");
        verify(storage).upload(any(), eq("image/png"), eq(response.data().get("objectKey")));

        assertThatThrownBy(() -> qrController.upload("MISSING", image))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不存在");
        assertThatThrownBy(() -> qrController.upload("FA-QR",
                        new MockMultipartFile("file", "a.txt", "text/plain", new byte[]{1})))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("仅支持图片");
        assertThatThrownBy(() -> qrController.upload("FA-QR",
                        new MockMultipartFile("file", "empty.png", "image/png", new byte[0])))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不能为空");
    }

    private Map<String, Object> validRequest() {
        Map<String, Object> request = new HashMap<>();
        request.put("moduleCode", "fundAccount");
        request.put("mode", "add");
        request.put("fundAccountCode", "FA-APP");
        request.put("fundAccountName", "业务员微信");
        request.put("parentCode", "PARENT-TEST");
        request.put("accountType", "WECHAT");
        request.put("balance", new BigDecimal("0"));
        request.put("salesAppEnabled", true);
        request.put("salesAppPaymentMethod", "WECHAT");
        request.put("salesAppSortOrder", 10);
        request.put("salesAppQrUrl", "/uploads/qr.png");
        request.put("salesAppQrObjectKey", "SALES_APP_CONFIG/FA-APP/qr.png");
        request.put("salesAppAccountName", "公司收款户");
        request.put("salesAppAccountNo", "wx-001");
        request.put("salesAppInstruction", "付款后请上传截图");
        request.put("salesAppProofRequired", true);
        request.put("salesAppEmployeeIds", List.of("E1"));
        return request;
    }

    private int count(String table, String where) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table + " WHERE " + where, Integer.class);
        return count == null ? 0 : count;
    }
}
