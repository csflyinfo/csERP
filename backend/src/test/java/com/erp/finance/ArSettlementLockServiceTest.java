package com.erp.finance;

import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/** 真实 H2 验证应收结算锁的占用、释放与并发竞争。 */
class ArSettlementLockServiceTest {

    @Test
    void lockIsDirectedAndOnlySourceReceiptCanUnlock() {
        JdbcTemplate jdbc = migrated("ar_lock_lifecycle");
        ArSettlementLockService locks = new ArSettlementLockService(jdbc);
        insertAr(jdbc, "A1", "AR1", "UNVERIFIED", "15");

        Map<String, Object> initial = jdbc.queryForMap(
                "SELECT settle_status,settling_receipt_no FROM fin_ar WHERE ar_no='AR1'");
        assertThat(initial.get("SETTLE_STATUS")).isEqualTo("NORMAL");
        assertThat(initial.get("SETTLING_RECEIPT_NO")).isNull();

        locks.lock("AR1", "SK-APP-1");
        assertThat(lockOwner(jdbc, "AR1")).isEqualTo("SK-APP-1");
        assertThat(locks.lockedArNos("SK-APP-1")).containsExactly("AR1");
        assertThat(locks.lockedArNos("SK-APP-2")).isEmpty();

        assertThatThrownBy(() -> locks.lock("AR1", "SK-APP-1"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("正在结算中")
                .hasMessageContaining("SK-APP-1");
        assertThatThrownBy(() -> locks.lock("AR1", "SK-APP-2"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("SK-APP-1");

        assertThat(locks.unlockReceipt("SK-APP-2")).isZero();
        assertThat(lockOwner(jdbc, "AR1")).isEqualTo("SK-APP-1");
        assertThat(locks.unlockReceipt("SK-APP-1")).isEqualTo(1);
        assertThat(locks.lockedArNos("SK-APP-1")).isEmpty();
        assertThat(jdbc.queryForObject(
                "SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("NORMAL");
        assertThat(lockOwner(jdbc, "AR1")).isNull();
        assertThat(locks.unlockReceipt("SK-APP-1")).isZero();

        locks.lock("AR1", "SK-APP-2");
        assertThat(lockOwner(jdbc, "AR1")).isEqualTo("SK-APP-2");
    }

    @Test
    void settledCancelledAndBalanceFreeReceivablesCannotBeLocked() {
        JdbcTemplate jdbc = migrated("ar_lock_unavailable");
        ArSettlementLockService locks = new ArSettlementLockService(jdbc);
        insertAr(jdbc, "A1", "AR-VERIFIED", "VERIFIED", "0");
        insertAr(jdbc, "A2", "AR-CANCELLED", "CANCELLED", "15");
        insertAr(jdbc, "A3", "AR-ZERO", "UNVERIFIED", "0");

        for (String arNo : List.of("AR-VERIFIED", "AR-CANCELLED", "AR-ZERO", "AR-MISSING")) {
            assertThatThrownBy(() -> locks.lock(arNo, "SK-APP-1"))
                    .isInstanceOf(IllegalArgumentException.class)
                    .hasMessageContaining("不存在、已核销或当前不可收款");
        }
        assertThat(jdbc.queryForObject(
                "SELECT COUNT(*) FROM fin_ar WHERE settle_status='SETTLING'", Integer.class))
                .isZero();
        assertThatThrownBy(() -> locks.lock(" ", "SK-APP-1"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("应收单号和收款单号不能为空");
    }

    @Test
    void concurrentRegistrationHasExactlyOneLockOwner() throws Exception {
        JdbcTemplate jdbc = migrated("ar_lock_concurrent");
        ArSettlementLockService locks = new ArSettlementLockService(jdbc);
        insertAr(jdbc, "A1", "AR1", "UNVERIFIED", "15");
        ExecutorService pool = Executors.newFixedThreadPool(2);
        CountDownLatch ready = new CountDownLatch(2);
        CountDownLatch start = new CountDownLatch(1);
        try {
            Future<String> first = pool.submit(() -> compete(locks, "SK-APP-1", ready, start));
            Future<String> second = pool.submit(() -> compete(locks, "SK-APP-2", ready, start));
            assertThat(ready.await(5, TimeUnit.SECONDS)).isTrue();
            start.countDown();
            List<String> outcomes = List.of(first.get(15, TimeUnit.SECONDS),
                    second.get(15, TimeUnit.SECONDS));

            assertThat(outcomes.stream().filter(o -> o.startsWith("LOCKED:")).count()).isEqualTo(1);
            String winner = lockOwner(jdbc, "AR1");
            assertThat(winner).isIn("SK-APP-1", "SK-APP-2");
            assertThat(outcomes).anySatisfy(outcome -> assertThat(outcome)
                    .startsWith("REJECTED:").contains(winner));
            assertThat(locks.lockedArNos(winner)).containsExactly("AR1");
        } finally {
            start.countDown();
            pool.shutdownNow();
        }
    }

    private static String compete(ArSettlementLockService locks, String receiptNo,
                                  CountDownLatch ready, CountDownLatch start) throws Exception {
        ready.countDown();
        start.await();
        try {
            locks.lock("AR1", receiptNo);
            return "LOCKED:" + receiptNo;
        } catch (IllegalArgumentException ex) {
            return "REJECTED:" + ex.getMessage();
        }
    }

    private static String lockOwner(JdbcTemplate jdbc, String arNo) {
        return jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no=?",
                String.class, arNo);
    }

    private static void insertAr(JdbcTemplate jdbc, String id, String no,
                                 String status, String unreceived) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,ar_amount,"
                        + "received_amount,unreceived_amount,due_date,status) "
                        + "VALUES(?,?,?,?,15,0,?,CURRENT_DATE,?)",
                id, no, "FH" + id, "客户一", new BigDecimal(unreceived), status);
    }

    private static JdbcTemplate migrated(String name) {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:" + name + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;"
                        + "LOCK_TIMEOUT=10000;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        return new JdbcTemplate(dataSource);
    }
}
