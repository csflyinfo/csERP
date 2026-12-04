package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import com.erp.tms.service.GetuiPushClient;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyList;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** V150 本人推送偏好：默认、部分更新、员工隔离与站内消息保留。 */
class SalesAppPushPreferenceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesAppNotificationService service;
    private GetuiPushClient getui;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_push_pref_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").target("150").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        getui = mock(GetuiPushClient.class);
        service = new SalesAppNotificationService(jdbc, getui);
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void defaultsAreEnabledWithoutInsertingPreferenceRow() {
        login("E1");
        Map<String, Object> settings = service.pushSettings();

        assertThat(settings).containsEntry("pushEnabled", true).containsEntry("providerReady", false);
        assertThat(types(settings)).containsOnlyKeys(SalesAppNotificationService.MESSAGE_TYPES)
                .allSatisfy((type, enabled) -> assertThat(enabled).isEqualTo(true));
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_preference")).isZero();
    }

    @Test
    void partialUpdatePersistsAndRejectsNonBooleanValues() {
        login("E1");
        Map<String, Object> saved = service.updatePushSettings(Map.of("pushEnabled", false));
        assertThat(saved).containsEntry("pushEnabled", false);
        assertThat(types(saved)).allSatisfy((type, enabled) -> assertThat(enabled).isEqualTo(true));

        saved = service.updatePushSettings(Map.of(
                "typeSettings", Map.of("ORDER", false, "RECEIPT", false)));
        assertThat(saved).containsEntry("pushEnabled", false);
        assertThat(types(saved)).containsEntry("ORDER", false).containsEntry("RECEIPT", false)
                .containsEntry("HANDOVER", true).containsEntry("SYSTEM", true);
        assertThat(jdbc.queryForObject(
                "SELECT push_enabled FROM sales_app_push_preference WHERE employee_id='E1'",
                Boolean.class)).isFalse();
        assertThat(jdbc.queryForObject(
                "SELECT order_enabled FROM sales_app_push_preference WHERE employee_id='E1'",
                Boolean.class)).isFalse();

        assertThatThrownBy(() -> service.updatePushSettings(Map.of("pushEnabled", "false")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("必须是布尔值");
        assertThatThrownBy(() -> service.updatePushSettings(Map.of(
                "typeSettings", Map.of("ORDER", 1))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("必须是布尔值");
        assertThatThrownBy(() -> service.updatePushSettings(Map.of("typeSettings", "bad")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("分类设置格式不正确");
        assertThatThrownBy(() -> service.updatePushSettings(Map.of(
                "typeSettings", Map.of("UNKNOWN", true))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的消息类型");
        assertThatThrownBy(() -> service.updatePushSettings(Map.of()))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("没有可保存");
        assertThat(service.pushSettings()).containsEntry("pushEnabled", false);
        assertThat(types(service.pushSettings())).containsEntry("ORDER", false);
    }

    @Test
    void preferencesAreIsolatedByJwtEmployeeAndIgnoreForgedEmployeeId() {
        login("E1");
        service.updatePushSettings(Map.of(
                "employeeId", "E2",
                "pushEnabled", false,
                "typeSettings", Map.of("SYSTEM", false)));

        login("E2");
        assertThat(service.pushSettings()).containsEntry("pushEnabled", true);
        assertThat(types(service.pushSettings())).containsEntry("SYSTEM", true);
        service.updatePushSettings(Map.of("typeSettings", Map.of("ORDER", false)));

        login("E1");
        assertThat(service.pushSettings()).containsEntry("pushEnabled", false);
        assertThat(types(service.pushSettings()))
                .containsEntry("SYSTEM", false).containsEntry("ORDER", true);
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_preference")).isEqualTo(2);
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_preference WHERE employee_id='E2'"))
                .isEqualTo(1);
    }

    @Test
    void disabledMasterOrTypeSkipsOnlyDevicePushAndKeepsInAppMessages() {
        login("E1");
        enablePush();
        service.registerToken("DEV-E1", "ANDROID", "CID-TOKEN-E1");

        service.updatePushSettings(Map.of("pushEnabled", false));
        String masterOff = service.notify("E1", "ORDER", "总开关关闭", "仍保留站内", "ORDER", "SO-1");
        assertThat(masterOff).isNotNull();
        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + masterOff + "'"))
                .isEqualTo("SKIPPED");
        assertThat(string("SELECT push_error FROM sales_app_notification WHERE message_id='" + masterOff + "'"))
                .contains("本人已关闭");

        service.updatePushSettings(Map.of(
                "pushEnabled", true, "typeSettings", Map.of("ORDER", false)));
        String typeOff = service.notify("E1", "ORDER", "分类关闭", "仍保留站内", "ORDER", "SO-2");
        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + typeOff + "'"))
                .isEqualTo("SKIPPED");
        when(getui.pushTransmissionBatch(any(), anyList(), anyString())).thenReturn(1);
        String systemOn = service.notify("E1", "SYSTEM", "系统消息", "正常推送");

        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + systemOn + "'"))
                .isEqualTo("SENT");
        assertThat(service.unreadCount()).isEqualTo(3L);
        verify(getui, times(1)).pushTransmissionBatch(any(), anyList(), anyString());
    }

    @Test
    void companySwitchAndCredentialsStillGatePushAfterPersonalOptIn() {
        login("E1");
        service.registerToken("DEV-E1", "ANDROID", "CID-TOKEN-E1");
        assertThat(service.pushSettings()).containsEntry("providerReady", false);

        enablePush();
        assertThat(service.pushSettings()).containsEntry("providerReady", true);
        jdbc.update("UPDATE sys_param_runtime SET param_value='' WHERE param_key='SALES_APP_PUSH_GETUI_APP_KEY'");
        assertThat(service.pushSettings()).containsEntry("providerReady", false);
        String noCredential = service.notify("E1", "SYSTEM", "凭据缺失", "站内保留");
        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + noCredential + "'"))
                .isEqualTo("SKIPPED");

        enablePush();
        jdbc.update("UPDATE sys_param_runtime SET param_value='false' WHERE param_key='SALES_APP_PUSH_ENABLED'");
        String companyOff = service.notify("E1", "SYSTEM", "公司关闭", "站内保留");
        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + companyOff + "'"))
                .isEqualTo("SKIPPED");
        assertThat(service.unreadCount()).isEqualTo(2L);
        verify(getui, never()).pushTransmissionBatch(any(), anyList(), anyString());
    }

    private void login(String employeeId) {
        CurrentUser.set(CurrentUser.of("U", "sales", "业务员", employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private void enablePush() {
        jdbc.update("UPDATE sys_param_runtime SET param_value='true' WHERE param_key='SALES_APP_PUSH_ENABLED'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='GETUI' WHERE param_key='SALES_APP_PUSH_CHANNEL'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='app-id' WHERE param_key='SALES_APP_PUSH_GETUI_APP_ID'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='app-key' WHERE param_key='SALES_APP_PUSH_GETUI_APP_KEY'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='master-secret' WHERE param_key='SALES_APP_PUSH_GETUI_MASTER_SECRET'");
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> types(Map<String, Object> settings) {
        return (Map<String, Object>) settings.get("typeSettings");
    }

    private int count(String sql) {
        Integer value = jdbc.queryForObject(sql, Integer.class);
        return value == null ? 0 : value;
    }

    private String string(String sql) {
        return jdbc.queryForObject(sql, String.class);
    }
}
