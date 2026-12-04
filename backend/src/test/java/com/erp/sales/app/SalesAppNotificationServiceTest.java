package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import com.erp.tms.service.GetuiPushClient;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.List;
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
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/**
 * V146 消息底座专项：全新 H2 迁移、真实写入/分页筛选/未读/已读/read-all、
 * 员工隔离与伪造 receiverId、深链白名单拒绝任意 URL、推送失败站内保留、
 * 令牌注册换绑禁用、同员工司机消息不串端。
 */
class SalesAppNotificationServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesAppNotificationService service;
    private GetuiPushClient getui;
    private TransactionTemplate transactions;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_msg_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        // 固定 target 146：本专项只验证 V146 底座，不受并行分支 V143~145/V147 内容影响
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").target("146").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        DataSourceTransactionManager txManager = new DataSourceTransactionManager(dataSource);
        transactions = new TransactionTemplate(txManager);
        getui = mock(GetuiPushClient.class);
        service = new SalesAppNotificationService(jdbc, getui);
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    // ========================================================================
    // 迁移
    // ========================================================================

    @Test
    void freshDatabaseMigratesTablesAndPushParams() {
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isZero();
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_token")).isZero();
        assertThat(string("SELECT param_value FROM sys_param_runtime WHERE param_key='SALES_APP_PUSH_ENABLED'"))
                .isEqualTo("false");
        assertThat(string("SELECT param_value FROM sys_param_runtime WHERE param_key='SALES_APP_PUSH_CHANNEL'"))
                .isEqualTo("GETUI");
        assertThat(string("SELECT param_value FROM sys_param_runtime WHERE param_key='SALES_APP_PUSH_GETUI_APP_ID'"))
                .isEqualTo("");
    }

    /** 与磁盘上已存在的全部迁移一起跑（V1~V146），验证无 Flyway 版本冲突。 */
    @Test
    void freshDatabaseMigratesFullChain() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_msg_full_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        JdbcTemplate full = new JdbcTemplate(dataSource);
        assertThat(full.queryForObject("SELECT COUNT(*) FROM sales_app_notification", Integer.class)).isZero();
        assertThat(full.queryForObject("SELECT COUNT(*) FROM sales_app_push_token", Integer.class)).isZero();
    }

    // ========================================================================
    // 生产端：真实写入 / 分页 / 未读
    // ========================================================================

    @Test
    void notifyWritesRealMessageAndPageReturnsRealTotalsWithFilters() {
        login("E1");
        String m1 = service.notify("E1", "ORDER", "订单审核通过", "订单 SO-001 已审核", "ORDER", "SO-001");
        String m2 = service.notify("E1", "HANDOVER", "交账已确认", "交账 JH-001 已确认", "HANDOVER", "JH-001");
        String m3 = service.notify("E1", "SYSTEM", "系统公告", "今晚维护");
        assertThat(m1).isNotNull();
        // 固定时间保证「未读置顶 + 时间倒序」断言稳定：m1 最早、m3 最新
        jdbc.update("UPDATE sales_app_notification SET create_time='2026-10-30 08:00:00' WHERE message_id=?", m1);
        jdbc.update("UPDATE sales_app_notification SET create_time='2026-10-30 09:00:00' WHERE message_id=?", m2);

        Map<String, Object> all = service.page(1, 20, Map.of());
        assertThat(all.get("total")).isEqualTo(3L);
        assertThat(all.get("unreadCount")).isEqualTo(3L);
        List<Map<String, Object>> records = records(all);
        assertThat(records).hasSize(3);
        // 未读置顶 + 时间倒序：m3 最后写入排最前
        assertThat(records.get(0).get("messageId")).isEqualTo(m3);
        assertThat(records.get(0)).containsEntry("notifyType", "SYSTEM")
                .containsEntry("title", "系统公告")
                .containsEntry("isRead", false)
                .containsEntry("linkType", null)
                .containsEntry("linkId", null);

        Map<String, Object> unreadOnly = service.page(1, 20, Map.of("unreadOnly", true));
        assertThat(unreadOnly.get("total")).isEqualTo(3L);
        assertThat(unreadOnly.get("unreadCount")).isEqualTo(3L);
        assertThat(records(unreadOnly)).hasSize(3);

        Map<String, Object> byType = service.page(1, 20, Map.of("type", "order"));
        assertThat(byType.get("total")).isEqualTo(1L);
        assertThat(records(byType)).extracting(r -> r.get("messageId")).containsExactly(m1);

        // 分页：pageSize=2 时第三页无数据、total 仍是 3
        Map<String, Object> second = service.page(2, 2, Map.of());
        assertThat(second.get("total")).isEqualTo(3L);
        assertThat(records(second)).hasSize(1);
        Map<String, Object> third = service.page(3, 2, Map.of());
        assertThat(records(third)).isEmpty();
        assertThat(third.get("unreadCount")).isEqualTo(3L);

        // 真实未读数
        assertThat(service.unreadCount()).isEqualTo(3L);
    }

    @Test
    void notifySkipsBlankEmployeeAndRejectsInvalidType() {
        assertThat(service.notify(null, "ORDER", "t", "c", "ORDER", "x")).isNull();
        assertThatThrownBy(() -> service.notify("E1", "FANCY_EVENT", "t", "c", null, null))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的消息类型");
        assertThatThrownBy(() -> service.notify("E1", null, "t", "c", null, null))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("消息类型不能为空");
        assertThatThrownBy(() -> service.notify("E1", "ORDER", null, "c", null, null))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("标题不能为空");
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isZero();
    }

    // ========================================================================
    // 事务语义：notifyAfterCommit 提交才通知、回滚不通知
    // ========================================================================

    @Test
    void notifyAfterCommitOutsideTransactionSendsImmediately() {
        login("E1");
        String m = service.notifyAfterCommit("E1", "ORDER", "订单已审核", "正文", "ORDER", "SO-1");
        // 无事务：与 notify 一致，立即落库并返回真实消息 ID
        assertThat(m).isNotNull();
        assertThat(string("SELECT notify_type FROM sales_app_notification WHERE message_id='" + m + "'"))
                .isEqualTo("ORDER");
        assertThat(service.unreadCount()).isEqualTo(1L);
    }

    @Test
    void notifyAfterCommitInsideTransactionCommitsAfterMainTx() {
        login("E1");
        // 事务内：注册 afterCommit 回调，返回 null（消息提交后才产生）
        String m = transactions.execute(status -> {
            String mid = service.notifyAfterCommit("E1", "ORDER", "订单已审核", "正文", "ORDER", "SO-1");
            assertThat(mid).isNull();
            // 事务内尚未落库（直读连接看不到未提交数据）
            assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isZero();
            return mid;
        });
        assertThat(m).isNull();

        // 提交后 afterCommit 才落库：消息真实存在
        assertThat(service.unreadCount()).isEqualTo(1L);
        String messageId = string("SELECT message_id FROM sales_app_notification WHERE notify_type='ORDER'");
        assertThat(messageId).startsWith("SN");
        assertThat(string("SELECT title FROM sales_app_notification WHERE message_id='" + messageId + "'"))
                .isEqualTo("订单已审核");
        assertThat(string("SELECT link_id FROM sales_app_notification WHERE message_id='" + messageId + "'"))
                .isEqualTo("SO-1");
    }

    @Test
    void notifyAfterCommitInsideRollbackLeavesNoMessage() {
        login("E1");
        // 主事务回滚：afterCommit 不执行，站内消息必须一条都不留
        assertThatThrownBy(() -> transactions.executeWithoutResult(status -> {
            service.notifyAfterCommit("E1", "ORDER", "订单已审核", "正文", "ORDER", "SO-1");
            throw new IllegalStateException("主业务失败，整体回滚");
        })).isInstanceOf(IllegalStateException.class);
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isZero();
        assertThat(service.unreadCount()).isZero();
    }

    @Test
    void notifyAfterCommitValidatesEagerlyEvenInsideTransaction() {
        login("E1");
        // 非法契约在业务事务内立刻暴露，而不是提交后才炸
        assertThatThrownBy(() -> transactions.executeWithoutResult(status ->
                service.notifyAfterCommit("E1", "FANCY_EVENT", "t", "c", null, null)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的消息类型");
        assertThatThrownBy(() -> transactions.executeWithoutResult(status ->
                service.notifyAfterCommit("E1", "ORDER", null, "c", "ORDER", "x")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("标题不能为空");
        // 空收件人：静默跳过，不注册回调
        assertThat(service.notifyAfterCommit("", "ORDER", "t", "c", "ORDER", "x")).isNull();
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isZero();
    }

    // ========================================================================
    // 消费端：已读 / read-all / 幂等
    // ========================================================================

    @Test
    void readSingleIsIdempotentAndReadAllMakesUnreadZero() {
        login("E1");
        String m1 = service.notify("E1", "ORDER", "t1", "c1", "ORDER", "SO-1");
        String m2 = service.notify("E1", "RETURN", "t2", "c2", "RETURN", "RT-1");

        int first = service.markRead(List.of(m1));
        assertThat(first).isEqualTo(1);
        assertThat(jdbc.queryForObject(
                "SELECT is_read FROM sales_app_notification WHERE message_id=?", Boolean.class, m1)).isTrue();
        assertThat(jdbc.queryForObject(
                "SELECT read_at FROM sales_app_notification WHERE message_id=?", Object.class, m1)).isNotNull();
        assertThat(service.unreadCount()).isEqualTo(1L);

        // 重复已读幂等：不再覆盖 read_at
        int again = service.markRead(List.of(m1));
        assertThat(again).isZero();

        int all = service.markReadAll();
        assertThat(all).isEqualTo(1);
        assertThat(service.unreadCount()).isZero();
        assertThat(jdbc.queryForObject(
                "SELECT is_read FROM sales_app_notification WHERE message_id=?", Boolean.class, m2)).isTrue();

        // 未读 0 真实：全部已读后再 read-all 返回 0
        assertThat(service.markReadAll()).isZero();
    }

    @Test
    void detailMarksReadFirstThenReturnsRealMessage() {
        login("E1");
        String m1 = service.notify("E1", "ORDER", "订单已审核", "正文内容", "ORDER", "SO-1");
        Map<String, Object> detail = service.detail(m1);
        assertThat(detail).containsEntry("messageId", m1)
                .containsEntry("title", "订单已审核")
                .containsEntry("content", "正文内容")
                .containsEntry("linkType", "ORDER")
                .containsEntry("linkId", "SO-1")
                .containsEntry("isRead", true);
        assertThat(detail.get("readAt")).isNotNull();
        assertThat(service.unreadCount()).isZero();
    }

    // ========================================================================
    // 员工隔离 / 伪造 receiverId
    // ========================================================================

    @Test
    void employeeIsolationBlocksReadOfOthersAndForgedReceiverIdIsNeverRead() {
        login("E1");
        service.notify("E1", "ORDER", "A的消息", "内容", "ORDER", "SO-A");
        service.notify("E2", "RECEIPT", "B的消息", "内容", "RECEIPT", "SR-B");
        String bMsg = string("SELECT message_id FROM sales_app_notification WHERE title='B的消息'");

        // A 只能看到自己的消息
        Map<String, Object> page = service.page(1, 20, Map.of());
        assertThat(page.get("total")).isEqualTo(1L);
        assertThat(records(page)).extracting(r -> r.get("title")).containsExactly("A的消息");
        assertThat(service.unreadCount()).isEqualTo(1L);

        // A 用 B 的 messageId 置已读：0 行更新，B 的消息保持未读
        int updated = service.markRead(List.of(bMsg));
        assertThat(updated).isZero();
        assertThat(jdbc.queryForObject(
                "SELECT is_read FROM sales_app_notification WHERE message_id=?", Boolean.class, bMsg)).isFalse();

        // A 读 B 的详情：报「消息不存在」，不伪造目标存在
        assertThatThrownBy(() -> service.detail(bMsg))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("消息不存在");

        // A 的 read-all 不动 B 的消息
        service.markReadAll();
        assertThat(jdbc.queryForObject(
                "SELECT is_read FROM sales_app_notification WHERE message_id=?", Boolean.class, bMsg)).isFalse();

        // 未登录/异端身份拒绝（guard 之外的纵深防御）
        CurrentUser.clear();
        assertThatThrownBy(() -> service.unreadCount())
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请使用业务员端重新登录");
        CurrentUser.set(CurrentUser.of("U", "driver", "司机", "E1",
                Set.of("DRIVER_ROLE"), "DRIVER_ROLE", "DRIVER", "W1"));
        assertThatThrownBy(() -> service.page(1, 20, Map.of()))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请使用业务员端重新登录");
    }

    // ========================================================================
    // 深链白名单
    // ========================================================================

    @Test
    void deepLinkOnlyAcceptsWhitelistEnumAndRejectsArbitraryUrl() {
        login("E1");
        // 任意 URL/未知类型一律拒绝：服务端只存白名单枚举
        assertThatThrownBy(() -> service.notify("E1", "ORDER", "t", "c",
                "http://evil.example/x?a=1", "SO-1"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的消息跳转类型");
        assertThatThrownBy(() -> service.notify("E1", "ORDER", "t", "c", "DEEPLINK", "SO-1"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的消息跳转类型");
        assertThatThrownBy(() -> service.notify("E1", "ORDER", "t", "c", "javascript:alert(1)", "SO-1"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的消息跳转类型");

        // 白名单枚举大小写不敏感，落库统一大写
        String m1 = service.notify("E1", "order", "t1", "c1", "order", "SO-1");
        assertThat(string("SELECT notify_type FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("ORDER");
        assertThat(string("SELECT link_type FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("ORDER");
        assertThat(string("SELECT link_id FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("SO-1");
        // 无深链：link_type/link_id 为 NULL
        String m2 = service.notify("E1", "SYSTEM", "t2", "c2", null, null);
        assertThat(jdbc.queryForObject(
                "SELECT link_type FROM sales_app_notification WHERE message_id=?", Object.class, m2)).isNull();

        // 全部白名单枚举可写
        for (String lt : List.of("HANDOVER", "RECEIPT", "RETURN", "CUSTOMER_APPLICATION", "VISIT")) {
            assertThat(service.notify("E1", lt, "t", "c", lt, "BIZ-1")).isNotNull();
        }
        // 档案变更沿用客户申请消息分类，但深链类型独立，不能误跳拓店进度。
        assertThat(service.notify("E1", "CUSTOMER_APPLICATION", "t", "c", "CUSTOMER_CHANGE", "CC-1")).isNotNull();
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isEqualTo(8);
    }

    // ========================================================================
    // 推送：站内保留优先，失败不回滚
    // ========================================================================

    @Test
    void pushDisabledKeepsMessageAndMarksSkipped() {
        login("E1");
        String m1 = service.notify("E1", "ORDER", "t", "c", "ORDER", "SO-1");
        assertThat(m1).isNotNull();
        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("SKIPPED");
        assertThat(string("SELECT push_channel FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("INAPP");
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isEqualTo(1);
        // 未开启推送时不得调用个推客户端
        verify(getui, never()).pushTransmissionBatch(any(), anyList(), anyString());
    }

    @Test
    void pushFailureKeepsInAppMessageAndMarksFailed() {
        login("E1");
        enablePush();
        registerToken("E1", "DEV-A", "ANDROID", "CID-TOKEN-A");
        when(getui.pushTransmissionBatch(any(), anyList(), anyString())).thenReturn(0);

        String m1 = service.notify("E1", "ORDER", "t", "c", "ORDER", "SO-1");

        // 推送失败：站内消息保留，notify 仍返回消息 ID（不回滚、不抛错）
        assertThat(m1).isNotNull();
        assertThat(count("SELECT COUNT(*) FROM sales_app_notification")).isEqualTo(1);
        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("FAILED");
        assertThat(string("SELECT push_error FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .contains("全部设备推送失败");
        // 分页仍能读到这条消息
        assertThat(service.page(1, 20, Map.of()).get("total")).isEqualTo(1L);
    }

    @Test
    void pushSuccessMarksSentAndPayloadIsNeutralContractWithoutToken() {
        login("E1");
        enablePush();
        registerToken("E1", "DEV-A", "ANDROID", "CID-TOKEN-A");
        registerToken("E1", "DEV-B", "IOS", "APNS-TOKEN-B");
        when(getui.pushTransmissionBatch(any(), anyList(), anyString())).thenReturn(2);

        String m1 = service.notify("E1", "RETURN", "退货已审核", "详情", "RETURN", "RT-1");

        assertThat(string("SELECT push_status FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("SENT");
        assertThat(string("SELECT push_channel FROM sales_app_notification WHERE message_id='" + m1 + "'"))
                .isEqualTo("GETUI");

        ArgumentCaptor<String> payload = ArgumentCaptor.forClass(String.class);
        ArgumentCaptor<List<String>> tokens = ArgumentCaptor.forClass(List.class);
        verify(getui).pushTransmissionBatch(any(), tokens.capture(), payload.capture());
        assertThat(tokens.getValue()).containsExactlyInAnyOrder("CID-TOKEN-A", "APNS-TOKEN-B");
        assertThat(payload.getValue()).contains("\"messageId\":\"" + m1 + "\"")
                .contains("\"notifyType\":\"RETURN\"")
                .contains("\"title\":\"退货已审核\"")
                .contains("\"linkType\":\"RETURN\"")
                .contains("\"linkId\":\"RT-1\"")
                // Token 值绝不进推送载荷（属设备标识，不下发）
                .doesNotContain("CID-TOKEN-A");
    }

    // ========================================================================
    // 设备令牌：注册 / 换绑 / 禁用 / 白名单
    // ========================================================================

    @Test
    void tokenRegisterRebindDisableAndWhitelists() {
        login("E1");
        Map<String, Object> first = service.registerToken("DEV-1", "android", "CID-TOKEN-1");
        String tokenId = String.valueOf(first.get("tokenId"));
        assertThat(tokenId).isNotBlank();
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_token")).isEqualTo(1);
        assertThat(string("SELECT employee_id FROM sales_app_push_token WHERE device_id='DEV-1'")).isEqualTo("E1");
        assertThat(string("SELECT platform FROM sales_app_push_token WHERE device_id='DEV-1'")).isEqualTo("ANDROID");
        assertThat(string("SELECT device_token FROM sales_app_push_token WHERE device_id='DEV-1'"))
                .isEqualTo("CID-TOKEN-1");

        // 同设备重复注册：更新不新增
        service.registerToken("DEV-1", "IOS", "APNS-TOKEN-1");
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_token")).isEqualTo(1);
        assertThat(string("SELECT device_token FROM sales_app_push_token WHERE device_id='DEV-1'"))
                .isEqualTo("APNS-TOKEN-1");

        // 同设备换员工：同事务改绑 employee_id，旧员工不再持有这台设备
        login("E2");
        service.registerToken("DEV-1", "ANDROID", "CID-TOKEN-E2");
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_token")).isEqualTo(1);
        assertThat(string("SELECT token_id FROM sales_app_push_token WHERE device_id='DEV-1'")).isEqualTo(tokenId);
        assertThat(string("SELECT employee_id FROM sales_app_push_token WHERE device_id='DEV-1'")).isEqualTo("E2");

        // E2 禁用自己的设备
        service.disableToken("DEV-1");
        assertThat(jdbc.queryForObject(
                "SELECT enabled FROM sales_app_push_token WHERE device_id='DEV-1'", Boolean.class)).isFalse();
        // 再次禁用幂等
        service.disableToken("DEV-1");
        // 重新注册即重新启用
        service.registerToken("DEV-1", "ANDROID", "CID-TOKEN-E2");
        assertThat(jdbc.queryForObject(
                "SELECT enabled FROM sales_app_push_token WHERE device_id='DEV-1'", Boolean.class)).isTrue();

        // 旧员工 E1 已改绑，无权禁用这台设备
        login("E1");
        assertThatThrownBy(() -> service.disableToken("DEV-1"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("设备已绑定其他账号");
        // 未注册设备拒绝
        assertThatThrownBy(() -> service.disableToken("DEV-NOPE"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("设备未注册");

        // 平台/长度白名单
        login("E3");
        assertThatThrownBy(() -> service.registerToken("DEV-2", "WINDOWS", "TOKEN-123"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的设备平台");
        assertThatThrownBy(() -> service.registerToken("DEV-2", "ANDROID", "TOK")) // 过短
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("设备令牌不合法");
        assertThatThrownBy(() -> service.registerToken("DEV-2", "ANDROID",
                "T".repeat(501)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("设备令牌不合法");
        assertThatThrownBy(() -> service.registerToken("DEV-2", "ANDROID", "BAD<TOKEN>"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("设备令牌不合法");
        assertThatThrownBy(() -> service.registerToken("DEV/2", "ANDROID", "TOKEN-123"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("设备标识不合法");
        assertThat(count("SELECT COUNT(*) FROM sales_app_push_token")).isEqualTo(1);
    }

    // ========================================================================
    // 与 TMS 隔离：同员工司机消息不串端
    // ========================================================================

    @Test
    void driverMessagesDoNotCrossIntoSalesAppAndViceVersa() {
        login("E1");
        // 同员工在 TMS 有司机消息与令牌（模拟并行存在的司机端数据）
        jdbc.update("""
                INSERT INTO tms_notification
                  (notify_id, receiver_type, receiver_id, notify_type, title, is_read, create_time)
                VALUES ('NT-DRIVER-1','DRIVER','E1','NEW_TASK','司机派单',FALSE,CURRENT_TIMESTAMP)
                """);
        jdbc.update("""
                INSERT INTO tms_push_token
                  (token_id, driver_id, device_token, enabled, create_time)
                VALUES ('PT-DRIVER-1','E1','DRIVER-CID',TRUE,CURRENT_TIMESTAMP)
                """);

        // 业务员端未读/分页只统计 sales_app_notification：司机消息进不来
        assertThat(service.unreadCount()).isZero();
        assertThat(service.page(1, 20, Map.of()).get("total")).isEqualTo(0L);

        // 业务员消息/令牌只落 sales_app 表：不写 tms_notification/tms_push_token
        String m1 = service.notify("E1", "ORDER", "业务员消息", "内容", "ORDER", "SO-1");
        assertThat(m1).isNotNull();
        service.registerToken("E1", "ANDROID", "SALES-CID");
        assertThat(count("SELECT COUNT(*) FROM tms_notification")).isEqualTo(1);
        assertThat(count("SELECT COUNT(*) FROM tms_push_token")).isEqualTo(1);
        assertThat(string("SELECT title FROM tms_notification WHERE notify_id='NT-DRIVER-1'")).isEqualTo("司机派单");

        // 业务员未读数不受 TMS 影响：仍是 1
        assertThat(service.unreadCount()).isEqualTo(1L);
    }

    // ========================================================================
    // 工具
    // ========================================================================

    private void login(String employeeId) {
        CurrentUser.set(CurrentUser.of("U", "sales", "业务员", employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private void registerToken(String employeeId, String deviceId, String platform, String token) {
        CurrentUser.set(CurrentUser.of("U", "sales", "业务员", employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        service.registerToken(deviceId, platform, token);
    }

    private void enablePush() {
        jdbc.update("UPDATE sys_param_runtime SET param_value='true' WHERE param_key='SALES_APP_PUSH_ENABLED'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='GETUI' WHERE param_key='SALES_APP_PUSH_CHANNEL'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='app-id' WHERE param_key='SALES_APP_PUSH_GETUI_APP_ID'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='app-key' WHERE param_key='SALES_APP_PUSH_GETUI_APP_KEY'");
        jdbc.update("UPDATE sys_param_runtime SET param_value='master-secret' WHERE param_key='SALES_APP_PUSH_GETUI_MASTER_SECRET'");
    }

    @SuppressWarnings("unchecked")
    private static List<Map<String, Object>> records(Map<String, Object> page) {
        return (List<Map<String, Object>>) page.get("records");
    }

    private int count(String sql) {
        Integer n = jdbc.queryForObject(sql, Integer.class);
        return n == null ? 0 : n;
    }

    private String string(String sql) {
        return jdbc.queryForObject(sql, String.class);
    }
}
