package com.erp.common.idempotency;

import com.erp.common.security.CurrentUser;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.h2.jdbcx.JdbcDataSource;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class IdempotencyServiceTest {

    private JdbcTemplate jdbc;
    private IdempotencyService service;
    private DataSourceTransactionManager transactionManager;

    @BeforeEach
    void setUp() {
        JdbcDataSource dataSource = new JdbcDataSource();
        dataSource.setURL("jdbc:h2:mem:idem_" + UUID.randomUUID()
                + ";MODE=MySQL;DB_CLOSE_DELAY=-1;DATABASE_TO_UPPER=FALSE");
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("""
                CREATE TABLE sys_idempotency (
                  id VARCHAR(32) PRIMARY KEY,
                  app_type VARCHAR(20) NOT NULL,
                  employee_id VARCHAR(32) NOT NULL,
                  biz_type VARCHAR(50) NOT NULL,
                  client_request_id VARCHAR(100) NOT NULL,
                  request_hash VARCHAR(64) NOT NULL,
                  status VARCHAR(20) NOT NULL,
                  response_body CLOB,
                  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
                  completed_at TIMESTAMP,
                  CONSTRAINT uk_sys_idempotency
                    UNIQUE (app_type, employee_id, biz_type, client_request_id)
                )
                """);
        jdbc.execute("CREATE TABLE idem_action_log (id INT PRIMARY KEY, note VARCHAR(50))");
        transactionManager = new DataSourceTransactionManager(dataSource);
        service = new IdempotencyService(jdbc, new ObjectMapper(), transactionManager);
        setSalesUser("E1");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void sameRequestReplaysFirstResponseAndIgnoresMapOrder() {
        AtomicInteger calls = new AtomicInteger();
        Map<String, Object> firstPayload = new LinkedHashMap<>();
        firstPayload.put("customerId", "C1");
        firstPayload.put("amount", 100);
        Map<String, Object> secondPayload = new LinkedHashMap<>();
        secondPayload.put("amount", 100);
        secondPayload.put("customerId", "C1");

        Map<String, Object> first = service.execute("SALES_ORDER", "REQ-1", firstPayload,
                () -> action(calls));
        Map<String, Object> replay = service.execute("SALES_ORDER", "REQ-1", secondPayload,
                () -> action(calls));

        assertThat(replay).isEqualTo(first);
        assertThat(calls).hasValue(1);
        assertThat(count("idem_action_log")).isEqualTo(1);
        assertThat(jdbc.queryForObject(
                "SELECT status FROM sys_idempotency", String.class)).isEqualTo("COMPLETED");
    }

    @Test
    void sameKeyWithDifferentPayloadIsRejected() {
        AtomicInteger calls = new AtomicInteger();
        service.execute("RECEIPT", "REQ-2", Map.of("amount", 100), () -> action(calls));

        assertThatThrownBy(() -> service.execute("RECEIPT", "REQ-2", Map.of("amount", 101),
                () -> action(calls)))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("相同 clientRequestId 的请求内容不一致");
        assertThat(calls).hasValue(1);
        assertThat(count("idem_action_log")).isEqualTo(1);
    }

    @Test
    void failedBusinessActionRollsBackAndCanBeRetried() {
        AtomicInteger calls = new AtomicInteger();

        assertThatThrownBy(() -> service.execute("RETURN", "REQ-3", Map.of("id", 3), () -> {
            action(calls);
            throw new IllegalArgumentException("库存不足");
        })).hasMessage("库存不足");
        assertThat(count("idem_action_log")).isZero();
        assertThat(count("sys_idempotency")).isZero();

        Map<String, Object> result = service.execute("RETURN", "REQ-3", Map.of("id", 3),
                () -> action(calls));
        assertThat(result).containsEntry("call", 2);
        assertThat(count("idem_action_log")).isEqualTo(1);
    }

    @Test
    void concurrentSameRequestExecutesActionOnlyOnce() throws Exception {
        ExecutorService pool = Executors.newFixedThreadPool(2);
        CountDownLatch ready = new CountDownLatch(2);
        CountDownLatch start = new CountDownLatch(1);
        AtomicInteger calls = new AtomicInteger();
        try {
            Future<String> first = pool.submit(() -> concurrentCall(ready, start, calls));
            Future<String> second = pool.submit(() -> concurrentCall(ready, start, calls));
            assertThat(ready.await(5, TimeUnit.SECONDS)).isTrue();
            start.countDown();

            List<String> outcomes = List.of(first.get(10, TimeUnit.SECONDS), second.get(10, TimeUnit.SECONDS));
            assertThat(outcomes).contains("OK");
            assertThat(calls).hasValue(1);
            assertThat(count("idem_action_log")).isEqualTo(1);
            assertThat(count("sys_idempotency")).isEqualTo(1);
        } finally {
            pool.shutdownNow();
        }
    }

    @Test
    void callerMustNotWrapExecutorInOuterTransaction() {
        TransactionTemplate tx = new TransactionTemplate(transactionManager);
        tx.executeWithoutResult(status -> assertThatThrownBy(() -> service.execute(
                "HANDOVER", "REQ-5", Map.of(), () -> Map.of("unexpected", true)))
                .isInstanceOf(IllegalStateException.class)
                .hasMessage("幂等执行器必须由非事务入口调用"));
        assertThat(count("sys_idempotency")).isZero();
    }

    private String concurrentCall(CountDownLatch ready, CountDownLatch start, AtomicInteger calls)
            throws InterruptedException {
        setSalesUser("E1");
        try {
            ready.countDown();
            start.await();
            service.execute("SALES_ORDER", "REQ-CONCURRENT", Map.of("customerId", "C1"), () -> {
                Map<String, Object> result = action(calls);
                try {
                    Thread.sleep(150);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    throw new IllegalStateException(e);
                }
                return result;
            });
            return "OK";
        } catch (IllegalArgumentException inProgress) {
            return inProgress.getMessage();
        } finally {
            CurrentUser.clear();
        }
    }

    private Map<String, Object> action(AtomicInteger calls) {
        int call = calls.incrementAndGet();
        jdbc.update("INSERT INTO idem_action_log(id, note) VALUES (?, ?)", call, "committed");
        return Map.of("call", call, "billNo", "BILL-1");
    }

    private int count(String table) {
        Integer count = jdbc.queryForObject("SELECT COUNT(1) FROM " + table, Integer.class);
        return count == null ? 0 : count;
    }

    private static void setSalesUser(String employeeId) {
        CurrentUser.set(CurrentUser.of("U1", "sales01", "业务员", employeeId,
                Set.of("SALES_APP_CLERK"), "SALES_APP_CLERK", "SALES_APP", "W1"));
    }
}
