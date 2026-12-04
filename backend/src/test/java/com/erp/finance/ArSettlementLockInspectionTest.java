package com.erp.finance;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.RequirePerm;
import com.erp.system.OperationAction;
import com.erp.system.OperationLogService;
import com.erp.system.OperationModule;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.support.TransactionTemplate;

import java.lang.reflect.Method;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;

/**
 * 应收结算锁双向巡检 + 授权强制解锁：
 * 锁侧/收款侧共 10 类异常全部检出、正常单（含 PENDING_HANDOVER_CONFIRM）不误报、
 * 有效待处理锁主拒绝强解且整批回滚、孤儿锁强解写审计/日志、重复解锁安全、控制器注解与参数映射。
 */
class ArSettlementLockInspectionTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private TransactionTemplate transactions;
    private ArSettlementLockService locks;
    private ArSettlementInspectionService inspection;
    private ArSettlementInspectionController controller;
    private OperationLogService opLog;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:lock_inspect_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        transactions = new TransactionTemplate(new DataSourceTransactionManager(dataSource));
        seed();
        asErp();
        locks = new ArSettlementLockService(jdbc);
        opLog = mock(OperationLogService.class);
        inspection = new ArSettlementInspectionService(jdbc, mock(FieldMasker.class), opLog);
        controller = new ArSettlementInspectionController(inspection);
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void inspectionDetectsAllTenAnomalyTypes() {
        // ---- 锁侧（a）：7 类 ----
        jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no=NULL WHERE ar_no='AR1'");
        locks.lock("AR2", "RCPT-MISSING");              // 锁主收款单不存在
        locks.lock("AR3", "RCPT-BACK");                 // 锁主非业务员端
        locks.lock("AR4", "RCPT-AUDITED");              // 锁主已审核
        locks.lock("AR5", "RCPT-RECONCILED");           // 锁主财务 PENDING 但业务员状态已核销
        receipt("RCPT-M1", "PENDING", "PENDING_HANDOVER", null);
        locks.lock("AR6", "RCPT-M1");                   // 先登记锁（锁守卫拒绝锁已核销应收）
        jdbc.update("UPDATE fin_ar SET status='VERIFIED' WHERE ar_no='AR6'"); // 应收已关闭仍带锁（锁主有效）
        receipt("RCPT-M2", "PENDING", "PENDING_HANDOVER", "AR8");
        locks.lock("AR7", "RCPT-M2");                   // 锁主快照未包含 AR7（锁主有效）
        locks.lock("AR8", "RCPT-M2");                   // AR8 由 RCPT-M2 持有：快照一致，正常
        // ---- 收款侧（b）：3 类 ----
        receipt("RCPT-B1", "PENDING", "PENDING_CONFIRM", "ARX-NOEXIST"); // 分配应收不存在
        receipt("RCPT-B2", "PENDING", "PENDING_HANDOVER", "AR9");        // 应收未被锁定
        receipt("RCPT-B3", "PENDING", "PENDING_HANDOVER", "AR10");       // 应收被其他单占用
        receipt("RCPT-B4", "PENDING", "PENDING_HANDOVER", "AR10");
        locks.lock("AR10", "RCPT-B4");                  // RCPT-B4 本身正常

        Map<String, Object> result = inspection.inspect(Map.of());
        List<Map<String, Object>> records = (List<Map<String, Object>>) result.get("records");
        Map<String, Object> summary = (Map<String, Object>) result.get("summary");
        Map<String, Long> byType = (Map<String, Long>) summary.get("byType");

        assertThat(summary.get("total")).isEqualTo(10);
        assertThat(byType).containsEntry(ArSettlementInspectionService.LOCK_RECEIPT_NO_EMPTY, 1L)
                .containsEntry(ArSettlementInspectionService.LOCK_RECEIPT_NOT_FOUND, 1L)
                .containsEntry(ArSettlementInspectionService.LOCK_RECEIPT_NOT_SALES_APP, 1L)
                .containsEntry(ArSettlementInspectionService.LOCK_RECEIPT_AUDITED, 1L)
                .containsEntry(ArSettlementInspectionService.LOCK_RECEIPT_NOT_PENDING, 1L)
                .containsEntry(ArSettlementInspectionService.LOCK_AR_CLOSED, 1L)
                .containsEntry(ArSettlementInspectionService.LOCK_ALLOCATION_MISMATCH, 1L)
                .containsEntry(ArSettlementInspectionService.ALLOC_AR_MISSING, 1L)
                .containsEntry(ArSettlementInspectionService.ALLOC_LOCK_MISSING, 1L)
                .containsEntry(ArSettlementInspectionService.ALLOC_LOCK_TAKEN, 1L);

        assertThat(records).hasSize(10);
        Set<String> unlockable = Set.of(ArSettlementInspectionService.LOCK_RECEIPT_NO_EMPTY,
                ArSettlementInspectionService.LOCK_RECEIPT_NOT_FOUND,
                ArSettlementInspectionService.LOCK_RECEIPT_NOT_SALES_APP,
                ArSettlementInspectionService.LOCK_RECEIPT_AUDITED,
                ArSettlementInspectionService.LOCK_RECEIPT_NOT_PENDING);
        for (Map<String, Object> row : records) {
            assertThat(String.valueOf(row.get("typeText"))).isNotBlank();
            assertThat(String.valueOf(row.get("arNo"))).isNotBlank();
            assertThat(String.valueOf(row.get("description"))).isNotBlank();
            assertThat(String.valueOf(row.get("suggestion"))).isNotBlank();
            assertThat(row.get("unlockable"))
                    .isEqualTo(unlockable.contains(String.valueOf(row.get("type"))));
        }

        // 扫描范围统计与真实 SQL 一致
        assertThat(result.get("scannedSettlingArs")).isEqualTo(
                queryCount("SELECT COUNT(*) FROM fin_ar WHERE settle_status='SETTLING'"));
        assertThat(result.get("scannedPendingReceipts")).isEqualTo(queryCount(
                "SELECT COUNT(*) FROM fin_receipt_bill WHERE business_source='SALES_APP' "
                + "AND status='PENDING' AND sales_app_status IN "
                + "('PENDING_HANDOVER','PENDING_HANDOVER_CONFIRM','PENDING_CONFIRM')"));

        // 类型/关键字过滤
        Map<String, Object> filtered = inspection.inspect(Map.of("type", "LOCK_RECEIPT_NOT_FOUND"));
        assertThat((List<?>) filtered.get("records")).hasSize(1);
        Map<String, Object> keywordHit = inspection.inspect(Map.of("keyword", "AR10"));
        assertThat((List<?>) keywordHit.get("records")).hasSize(1);
        assertThat(((List<Map<String, Object>>) keywordHit.get("records")).get(0).get("type"))
                .isEqualTo(ArSettlementInspectionService.ALLOC_LOCK_TAKEN);
    }

    @Test
    void normalPendingReceiptsIncludingHandoverConfirmAreNotFlagged() {
        // PENDING_HANDOVER_CONFIRM（交账中）与 PENDING_HANDOVER 都是有效待处理，绝不误判为「无待审」
        locks.lock("AR-N1", "RCPT-N1");
        receipt("RCPT-N1", "PENDING", "PENDING_HANDOVER_CONFIRM", "AR-N1");
        locks.lock("AR-N2", "RCPT-N2");
        receipt("RCPT-N2", "PENDING", "PENDING_HANDOVER", "AR-N2");

        Map<String, Object> result = inspection.inspect(Map.of());
        assertThat(((Map<String, Object>) result.get("summary")).get("total")).isEqualTo(0);
        assertThat(result.get("scannedPendingReceipts")).isEqualTo(2L);
        // 后台/TMS 收款（非 SALES_APP、已审核）不进入扫描范围、不误报
        receipt("RCPT-BACK-N", "APPROVED", null, null);
        jdbc.update("UPDATE fin_receipt_bill SET business_source='BACKOFFICE' "
                + "WHERE receipt_no='RCPT-BACK-N'");
        assertThat(((Map<String, Object>) inspection.inspect(Map.of()).get("summary")).get("total"))
                .isEqualTo(0);
    }

    @Test
    void forceUnlockRefusesValidPendingOwnerAndKeepsLock() {
        receipt("RCPT-M1", "PENDING", "PENDING_HANDOVER", null);
        locks.lock("AR6", "RCPT-M1");   // 锁主 PENDING_HANDOVER 有效
        receipt("RCPT-B4", "PENDING", "PENDING_HANDOVER", "AR10");
        locks.lock("AR10", "RCPT-B4");  // 锁主 PENDING_HANDOVER 有效
        receipt("RCPT-H", "PENDING", "PENDING_HANDOVER_CONFIRM", "AR12");
        locks.lock("AR12", "RCPT-H");   // 交账中也视为有效待处理

        assertThatThrownBy(() -> unlock(List.of("AR6"), "试试强解"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("RCPT-M1").hasMessageContaining("有效待处理");
        assertThatThrownBy(() -> unlock(List.of("AR10"), "试试强解"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不能强制解锁");
        assertThatThrownBy(() -> unlock(List.of("AR12"), "试试强解"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不能强制解锁");
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR6'", String.class))
                .isEqualTo("SETTLING");
        assertThat(jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no='AR10'",
                String.class)).isEqualTo("RCPT-B4");
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR12'", String.class))
                .isEqualTo("SETTLING");
        assertThat(queryCount("SELECT COUNT(*) FROM sales_ar_lock_unlock_audit")).isZero();
        verify(opLog, times(0)).log(eq(OperationModule.FIN_RECEIPT), eq(OperationAction.UNLOCK),
                anyString(), anyString());
    }

    @Test
    void forceUnlockReleasesOrphanLocksWithAuditAndLogAndIsRepeatSafe() {
        jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no=NULL WHERE ar_no='AR1'");
        locks.lock("AR2", "RCPT-MISSING");
        locks.lock("AR3", "RCPT-BACK");
        locks.lock("AR4", "RCPT-AUDITED");
        locks.lock("AR5", "RCPT-RECONCILED");
        List<String> orphans = List.of("AR1", "AR2", "AR3", "AR4", "AR5");

        Map<String, Object> result = unlock(orphans, "2026-10 对账清理遗留锁");
        assertThat(result.get("unlockedCount")).isEqualTo(5);
        assertThat(result.get("alreadyNormalCount")).isEqualTo(0);
        assertThat((List<?>) result.get("unlocked")).hasSize(5);
        for (String arNo : orphans) {
            assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no=?",
                    String.class, arNo)).isEqualTo("NORMAL");
            assertThat(jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no=?",
                    String.class, arNo)).isNull();
        }
        assertThat(queryCount("SELECT COUNT(*) FROM sales_ar_lock_unlock_audit")).isEqualTo(5);
        Map<String, Object> audit = jdbc.queryForMap("SELECT ar_no,receipt_no,before_settle_status,"
                + "before_settling_receipt_no,after_settle_status,after_settling_receipt_no,reason,"
                + "operator_id,operator_name FROM sales_ar_lock_unlock_audit WHERE ar_no='AR2'");
        assertThat(audit).containsEntry("AR_NO", "AR2")
                .containsEntry("RECEIPT_NO", "RCPT-MISSING")
                .containsEntry("BEFORE_SETTLE_STATUS", "SETTLING")
                .containsEntry("BEFORE_SETTLING_RECEIPT_NO", "RCPT-MISSING")
                .containsEntry("AFTER_SETTLE_STATUS", "NORMAL")
                .containsEntry("REASON", "2026-10 对账清理遗留锁")
                .containsEntry("OPERATOR_ID", "U9")
                .containsEntry("OPERATOR_NAME", "财务");
        assertThat(audit.get("AFTER_SETTLING_RECEIPT_NO")).isNull();
        verify(opLog, times(5)).log(eq(OperationModule.FIN_RECEIPT), eq(OperationAction.UNLOCK),
                anyString(), anyString());

        // 重复执行安全：全部 alreadyNormal、不产生新审计/日志
        Map<String, Object> replay = unlock(orphans, "重复跑一次");
        assertThat(replay.get("unlockedCount")).isEqualTo(0);
        assertThat(replay.get("alreadyNormalCount")).isEqualTo(5);
        assertThat(queryCount("SELECT COUNT(*) FROM sales_ar_lock_unlock_audit")).isEqualTo(5);
        verify(opLog, times(5)).log(eq(OperationModule.FIN_RECEIPT), eq(OperationAction.UNLOCK),
                anyString(), anyString());
    }

    @Test
    void forceUnlockAbortsWholeBatchWhenAnyOwnerStillValid() {
        jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no=NULL WHERE ar_no='AR1'");
        receipt("RCPT-M1", "PENDING", "PENDING_HANDOVER", null);
        locks.lock("AR6", "RCPT-M1");

        assertThatThrownBy(() -> unlock(List.of("AR1", "AR6"), "批量解锁"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("AR6");
        // 事务回滚：AR1 也没有被释放，审计为空
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("SETTLING");
        assertThat(queryCount("SELECT COUNT(*) FROM sales_ar_lock_unlock_audit")).isZero();
        verify(opLog, times(0)).log(eq(OperationModule.FIN_RECEIPT), eq(OperationAction.UNLOCK),
                anyString(), anyString());
    }

    @Test
    void forceUnlockValidatesReasonArNosAndMissingTarget() {
        assertThatThrownBy(() -> inspection.forceUnlock(List.of(), "原因"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请选择要解锁的应收单");
        assertThatThrownBy(() -> inspection.forceUnlock(null, "原因"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请选择要解锁的应收单");
        assertThatThrownBy(() -> inspection.forceUnlock(List.of("AR1"), " "))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请填写解锁原因");
        assertThatThrownBy(() -> inspection.forceUnlock(List.of("AR1"), "长".repeat(501)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("500 字");
        assertThatThrownBy(() -> inspection.forceUnlock(List.of("ARX-NOEXIST"), "原因"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不存在");
        assertThatThrownBy(() -> inspection.forceUnlock(List.of("AR1", "AR1"), "原因"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不能重复解锁");
        assertThatThrownBy(() -> inspection.forceUnlock(List.of(" "), "原因"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("应收单号不能为空");
        assertThatThrownBy(() -> inspection.forceUnlock(List.of("A".repeat(51)), "原因"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("格式不正确");
        assertThat(queryCount("SELECT COUNT(*) FROM sales_ar_lock_unlock_audit")).isZero();
    }

    @Test
    void controllerEndpointsDeclarePermissionsAndPassThrough() {
        Method inspect = requireMethod(ArSettlementInspectionController.class, "inspect");
        assertThat(inspect.getAnnotation(RequirePerm.class).value()).isEqualTo("fin.sales_lock.view");
        assertThat(inspect.getAnnotation(RequirePerm.class).name()).isEqualTo("查看");
        Method unlock = requireMethod(ArSettlementInspectionController.class, "unlock");
        assertThat(unlock.getAnnotation(RequirePerm.class).value()).isEqualTo("fin.sales_lock.unlock");
        assertThat(unlock.getAnnotation(RequirePerm.class).name()).isEqualTo("强制解锁");

        jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no=NULL WHERE ar_no='AR1'");
        ApiResponse<Map<String, Object>> inspected = controller.inspect(null);
        assertThat(inspected.code()).isEqualTo("0");
        Map<String, Object> data = inspected.data();
        assertThat(((Map<String, Object>) data.get("summary")).get("total")).isEqualTo(1);
        Map<String, Object> unlocked = controller.unlock(Map.of("arNos", List.of("AR1"),
                "reason", "控制器透传")).data();
        assertThat(unlocked.get("unlockedCount")).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("NORMAL");
        assertThat(queryCount("SELECT COUNT(*) FROM sales_ar_lock_unlock_audit")).isEqualTo(1);
    }

    // ============================ 工具 ============================

    /** 真实部署下 forceUnlock 由 @Transactional 代理包裹；测试内手工事务模拟同语义。 */
    private Map<String, Object> unlock(List<String> arNos, String reason) {
        return transactions.execute(status -> inspection.forceUnlock(arNos, reason));
    }

    private static Method requireMethod(Class<?> type, String name) {
        try {
            Method method = type.getDeclaredMethod(name, Map.class);
            method.setAccessible(true);
            return method;
        } catch (NoSuchMethodException e) {
            throw new AssertionError(e);
        }
    }

    private long queryCount(String sql) {
        Long count = jdbc.queryForObject(sql, Long.class);
        return count == null ? 0 : count;
    }

    private void receipt(String receiptNo, String status, String appStatus, String allocationArNo) {
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,object_name,fund_account,"
                + "business_source,receipt_type,counterparty_type,counterparty_code,counterparty_name,"
                + "salesman,salesman_code,warehouse_id,warehouse_name,payment_method,total_amount,"
                + "status,sales_app_status) VALUES(?,?,?,'测试账户','SALES_APP','SETTLE','CUSTOMER',"
                + "'C1','客户一','张三','S001','W1','华东仓','WECHAT',?,?,?)",
                receiptNo, receiptNo, receiptNo, new BigDecimal("60"), status, appStatus);
        if (allocationArNo != null) {
            jdbc.update("INSERT INTO sales_receipt_ar_allocation(allocation_id,receipt_id,receipt_no,"
                    + "ar_id,ar_no,source_bill,allocated_amount,unreceived_snapshot,sort_order) "
                    + "VALUES(?,?,?,?,?,?,60,60,0)", "AL-" + receiptNo + "-" + allocationArNo,
                    receiptNo, receiptNo, allocationArNo, allocationArNo, "OB-" + allocationArNo);
        }
    }

    private void seed() {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,salesman,"
                + "salesman_code,status) VALUES('C1','C1','客户一','联系人一','张三','S001','NORMAL')");
        for (String i : new String[]{"1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12"}) {
            jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,customer,warehouse,bill_date,"
                    + "qty,amount,status,delivery_type) VALUES('OB" + i + "','OB" + i
                    + "','客户一','华东仓','2026-10-12',1,100,'APPROVED','DELIVERY')");
            jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,customer_code,"
                    + "customer_name,warehouse,receipt_date,deliver_amount,status,delivery_type) "
                    + "VALUES('R" + i + "','R" + i + "','OB" + i + "','C1','客户一','华东仓',"
                    + "'2026-10-12',100,'APPROVED','DELIVERY')");
        }
        for (String i : new String[]{"1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12",
                "N1", "N2"}) {
            ar("AR" + (i.startsWith("N") ? "-" : "") + i, "R" + (i.startsWith("N") ? "1" : i), "100");
        }
        // 锁侧异常所需的锁主收款单（有效待处理/已审核/已核销等锁主在各自测试中按需创建）
        receipt("RCPT-BACK", "PENDING", null, null);
        jdbc.update("UPDATE fin_receipt_bill SET business_source='BACKOFFICE' WHERE receipt_no='RCPT-BACK'");
        receipt("RCPT-AUDITED", "APPROVED", null, "AR4");
        receipt("RCPT-RECONCILED", "PENDING", "RECONCILED", "AR5");
    }

    private void ar(String arNo, String sourceBill, String amount) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                + "ar_amount,received_amount,unreceived_amount,due_date,status) VALUES(?,?,?,?,?,?,?,0,?,"
                + "'2026-11-10','UNVERIFIED')", arNo, arNo, sourceBill, "客户一", "张三", "S001",
                new BigDecimal(amount), new BigDecimal(amount));
    }

    private static void asErp() {
        CurrentUser.set(CurrentUser.of("U9", "finance", "财务", null,
                Set.of("FINANCE"), "FINANCE", "ERP", null));
    }
}
