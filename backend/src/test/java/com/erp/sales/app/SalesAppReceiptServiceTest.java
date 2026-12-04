package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.storage.StorageService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.ArSettlementLockService;
import com.erp.finance.account.AdvanceWriteoffService;
import com.erp.finance.account.CustomerAccountService;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.system.OperationLogService;
import com.erp.tms.service.GetuiPushClient;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.support.TransactionTemplate;

import java.math.BigDecimal;
import java.sql.Date;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 真实迁移与事务下的收款登记：身份、快照、分配、凭证、锁和幂等共同验证。 */
class SalesAppReceiptServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final String OBJECT_KEY = "SALES_APP/S001/RECEIPT/2026-10-31/proof.jpg";
    private static final String PROOF_URL = "/uploads/" + OBJECT_KEY;

    private JdbcTemplate jdbc;
    private SalesAppReceiptController controller;
    private SalesAppReceiptService receipts;
    private SalesHandoverController handoverController;
    private SalesHandoverFinanceController financeController;
    private TransactionTemplate transactions;
    private PermissionService permissions;
    private StorageService storage;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_receipt_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seed();
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));

        SalesAppContext context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        FieldMasker masker = mock(FieldMasker.class);
        SalesAppCustomerService customers = new SalesAppCustomerService(jdbc, context, dataScope, masker);
        SalesAppReceivableService receivables = new SalesAppReceivableService(
                jdbc, context, customers, dataScope, masker);
        permissions = mock(PermissionService.class);
        when(permissions.hasField("VIEW_AR_BALANCE")).thenReturn(true);
        storage = mock(StorageService.class);
        when(storage.download(anyString())).thenReturn(new byte[]{1, 2, 3});
        OperationLogService opLog = mock(OperationLogService.class);
        ArSettlementLockService locks = new ArSettlementLockService(jdbc);
        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        receipts = new SalesAppReceiptService(jdbc, context, customers, receivables,
                locks, billNos, storage, permissions, masker, opLog);
        DataSourceTransactionManager transactionManager = new DataSourceTransactionManager(dataSource);
        transactions = new TransactionTemplate(transactionManager);
        SalesAppReceiptCancellationService cancellations =
                new SalesAppReceiptCancellationService(jdbc, context, locks, opLog);
        controller = new SalesAppReceiptController(receipts, cancellations, new IdempotencyService(
                jdbc, new ObjectMapper(), transactionManager));
        CustomerAccountService customerAccounts = new CustomerAccountService(jdbc, opLog);
        BizDayCloseGuard dayCloseGuard = mock(BizDayCloseGuard.class);
        AdvanceWriteoffService advanceWriteoffs = new AdvanceWriteoffService(jdbc, billNos,
                customerAccounts, mock(GlHookService.class), dayCloseGuard, opLog, locks);
        SalesAppNotificationService notifications = new SalesAppNotificationService(
                jdbc, mock(GetuiPushClient.class));
        SalesAppReceiptConfirmationService confirmations = new SalesAppReceiptConfirmationService(jdbc,
                customerAccounts, advanceWriteoffs, locks, dayCloseGuard,
                new SalesAppFundPostingService(jdbc), opLog, notifications);
        SalesHandoverService handovers = new SalesHandoverService(jdbc, context, billNos, confirmations, opLog,
                notifications);
        handoverController = new SalesHandoverController(handovers, new IdempotencyService(
                jdbc, new ObjectMapper(), transactionManager));
        financeController = new SalesHandoverFinanceController(handovers, confirmations, cancellations);
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void wechatRegistrationPersistsSnapshotsAllocationsProofAndLocksWithoutPostingMoney() {
        Map<String, Object> request = request("RCPT-IDEM-1", "FA-W", "150",
                allocation("AR1", "100"), allocation("AR2", "50"));
        request.put("salesmanCode", "S002");
        request.put("warehouseId", "W2");
        request.put("paymentMethod", "CASH");
        request.put("fundAccountName", "伪造账户");

        ApiResponse<Map<String, Object>> created = controller.create(request);
        assertThat(created.code()).isEqualTo("0");
        assertThat(created.data()).containsEntry("status", "PENDING_CONFIRM")
                .containsEntry("statusText", "已登记·待财务确认")
                .containsEntry("paymentMethod", "WECHAT")
                .containsEntry("fundAccountName", "公司微信")
                .containsEntry("warehouseId", "W1")
                .containsEntry("qrUrl", "/uploads/company/wechat.png")
                .containsEntry("accountNo", "wx-001");
        assertThat((BigDecimal) created.data().get("amount")).isEqualByComparingTo("150");
        assertThat((List<?>) created.data().get("allocations")).hasSize(2);
        assertThat((List<?>) created.data().get("proofs")).hasSize(1);
        String receiptNo = String.valueOf(created.data().get("receiptNo"));

        Map<String, Object> head = jdbc.queryForMap(
                "SELECT * FROM fin_receipt_bill WHERE receipt_no=?", receiptNo);
        assertThat(head.get("STATUS")).isEqualTo("PENDING");
        assertThat(head.get("SALES_APP_STATUS")).isEqualTo("PENDING_CONFIRM");
        assertThat(head.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(head.get("WAREHOUSE_ID")).isEqualTo("W1");
        assertThat(head.get("PAYMENT_METHOD")).isEqualTo("WECHAT");
        assertThat(head.get("QR_OBJECT_KEY_SNAPSHOT")).isEqualTo("SALES_APP_CONFIG/company-wechat.png");
        assertThat((BigDecimal) head.get("VERIFIED_AMOUNT")).isEqualByComparingTo("0");
        assertThat(jdbc.queryForList("SELECT ar_no,allocated_amount FROM sales_receipt_ar_allocation "
                        + "WHERE receipt_no=? ORDER BY sort_order", receiptNo))
                .anySatisfy(row -> assertThat(row.get("ALLOCATED_AMOUNT")).isEqualTo(new BigDecimal("100.00")))
                .anySatisfy(row -> assertThat(row.get("ALLOCATED_AMOUNT")).isEqualTo(new BigDecimal("50.00")));
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settling_receipt_no=? "
                + "AND settle_status='SETTLING'", Integer.class, receiptNo)).isEqualTo(2);
        assertThat(jdbc.queryForObject("SELECT COALESCE(SUM(received_amount),0) FROM fin_ar",
                BigDecimal.class)).isEqualByComparingTo("0");
        assertThat(count("fin_fund_ledger")).isZero();
        assertThat(count("fin_reconcile_record")).isZero();
        assertThat(jdbc.queryForObject("SELECT balance FROM base_fund_account WHERE fund_account_id='FA-W'",
                BigDecimal.class)).isEqualByComparingTo("100");

        ApiResponse<Map<String, Object>> replay = controller.create(request);
        assertThat(replay.data().get("receiptNo")).isEqualTo(receiptNo);
        assertThat(count("fin_receipt_bill")).isEqualTo(1);
        assertThat(count("sales_receipt_ar_allocation")).isEqualTo(2);
        assertThat(count("fin_receipt_attachment")).isEqualTo(1);
        assertThat(count("sys_idempotency")).isEqualTo(1);

        Map<String, Object> conflict = request("RCPT-IDEM-1", "FA-W", "50", allocation("AR1", "50"));
        assertThatThrownBy(() -> controller.create(conflict))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请求内容不一致");
        assertThat(count("fin_receipt_bill")).isEqualTo(1);

        var byAr = receipts.page(new PageRequest(1, 20, null, null, Map.of("keyword", "AR2")));
        assertThat(byAr.total()).isEqualTo(1);
        assertThat(byAr.records().get(0).get("arNos")).isEqualTo(List.of("AR1", "AR2"));
        assertThat(byAr.records().get(0)).containsEntry("proofCount", 1);
    }

    @Test
    void cashRegistrationWaitsForHandoverAndAppearsInRealRecords() {
        assertThat(receipts.accounts()).extracting(row -> row.get("fundAccountId"))
                .containsExactly("FA-W", "FA-C");
        ApiResponse<Map<String, Object>> created = controller.create(
                request("RCPT-CASH-1", "FA-C", "60", allocation("AR1", "60")));
        String receiptNo = String.valueOf(created.data().get("receiptNo"));
        assertThat(created.data()).containsEntry("status", "PENDING_HANDOVER")
                .containsEntry("statusText", "已登记·待交账")
                .containsEntry("paymentMethodText", "现金");
        assertThat((List<?>) created.data().get("proofs")).isEmpty();

        var page = receipts.page(new PageRequest(1, 20, null, null,
                Map.of("status", "PENDING_HANDOVER", "keyword", receiptNo)));
        assertThat(page.total()).isEqualTo(1);
        assertThat(page.records().get(0)).containsEntry("receiptNo", receiptNo)
                .containsEntry("statusText", "已登记·待交账");
        assertThat(page.summary()).containsEntry("PENDING_HANDOVER", 1L)
                .containsEntry("PENDING_CONFIRM", 0L);
        assertThat(receipts.detail(receiptNo).get("receiptNo")).isEqualTo(receiptNo);
        assertThat(count("fin_fund_ledger")).isZero();
        assertThat(count("fin_reconcile_record")).isZero();
    }

    @Test
    void invalidAmountAccountOrProofNeverLeavesReceiptLockOrIdempotentSuccess() {
        assertFailure(request("BAD-TOTAL", "FA-W", "149",
                allocation("AR1", "100"), allocation("AR2", "50")), "等于各应收分配金额合计");
        assertFailure(request("BAD-OVER", "FA-W", "201", allocation("AR1", "201")), "不能超过未收余额");
        Map<String, Object> noProof = request("BAD-PROOF", "FA-W", "50", allocation("AR1", "50"));
        noProof.put("proofs", List.of());
        assertFailure(noProof, "必须上传收款凭证");
        assertFailure(request("BAD-ACCOUNT", "FA-U", "50", allocation("AR1", "50")), "未绑定当前业务员");
        Map<String, Object> foreignProof = request("BAD-FOREIGN-PROOF", "FA-W", "50", allocation("AR1", "50"));
        foreignProof.put("proofs", List.of(Map.of("objectKey",
                "SALES_APP/S002/RECEIPT/2026-10-31/other.jpg", "url",
                "/uploads/SALES_APP/S002/RECEIPT/2026-10-31/other.jpg")));
        assertFailure(foreignProof, "不属于当前业务员");
        Map<String, Object> duplicate = request("BAD-DUP", "FA-W", "100",
                allocation("AR1", "50"), allocation("AR1", "50"));
        assertFailure(duplicate, "不能重复分配");

        assertThat(count("fin_receipt_bill")).isZero();
        assertThat(count("sales_receipt_ar_allocation")).isZero();
        assertThat(count("fin_receipt_attachment")).isZero();
        assertThat(count("sys_idempotency")).isZero();
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settle_status='SETTLING'",
                Integer.class)).isZero();
    }

    @Test
    void foreignOrAlreadyLockedArRollsBackEveryEarlierLock() {
        jdbc.update("UPDATE fin_ar SET settle_status='SETTLING',settling_receipt_no='SK-OTHER' WHERE ar_no='AR2'");
        assertFailure(request("BAD-LOCK", "FA-W", "150",
                allocation("AR1", "100"), allocation("AR2", "50")), "SK-OTHER");
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("NORMAL");
        assertFailure(request("BAD-FOREIGN-AR", "FA-W", "50", allocation("AR3", "50")),
                "不属于当前客户、仓库和业务员");
        assertThat(count("fin_receipt_bill")).isZero();
        assertThat(count("sys_idempotency")).isZero();
        assertThat(count("fin_fund_ledger")).isZero();
    }

    @Test
    void missingAmountPermissionOrMissingStoredProofCannotRegister() {
        when(permissions.hasField("VIEW_AR_BALANCE")).thenReturn(false);
        assertFailure(request("BAD-PERM", "FA-W", "50", allocation("AR1", "50")), "缺少应收金额查看权限");
        when(permissions.hasField("VIEW_AR_BALANCE")).thenReturn(true);
        when(storage.download(anyString())).thenThrow(new RuntimeException("missing"));
        assertFailure(request("BAD-STORAGE", "FA-W", "50", allocation("AR1", "50")), "不存在或已失效");
        assertThat(count("fin_receipt_bill")).isZero();
        assertThat(count("sys_idempotency")).isZero();
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("NORMAL");
    }

    @Test
    void nonCashConfirmationStrictlyUsesAllocationAmountsAndPostsRealAccountsOnce() {
        String receiptNo = String.valueOf(controller.create(request("CONFIRM-WECHAT", "FA-W", "150",
                allocation("AR1", "100"), allocation("AR2", "50"))).data().get("receiptNo"));
        asErp();
        Map<String, Object> confirmed = confirmReceipt(receiptNo);
        assertThat(confirmed).containsEntry("status", "APPROVED")
                .containsEntry("salesAppStatus", "RECONCILED")
                .containsEntry("alreadyConfirmed", false);

        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR1'",
                BigDecimal.class)).isEqualByComparingTo("100");
        assertThat(jdbc.queryForObject("SELECT unreceived_amount FROM fin_ar WHERE ar_no='AR1'",
                BigDecimal.class)).isEqualByComparingTo("100");
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR2'",
                BigDecimal.class)).isEqualByComparingTo("50");
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR4'",
                BigDecimal.class)).isEqualByComparingTo("0");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settling_receipt_no=? "
                + "OR settle_status='SETTLING'", Integer.class, receiptNo)).isZero();
        assertThat(jdbc.queryForMap("SELECT status,sales_app_status,verified_amount FROM fin_receipt_bill "
                + "WHERE receipt_no=?", receiptNo)).containsEntry("STATUS", "APPROVED")
                .containsEntry("SALES_APP_STATUS", "RECONCILED")
                .containsEntry("VERIFIED_AMOUNT", new BigDecimal("150.00"));
        assertThat(jdbc.queryForObject("SELECT COALESCE(SUM(reconcile_amount),0) FROM fin_reconcile_record "
                + "WHERE receipt_no=?", BigDecimal.class, receiptNo)).isEqualByComparingTo("150");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_reconcile_record WHERE ar_no='AR4'",
                Integer.class)).isZero();
        assertThat(count("fin_fund_ledger")).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT fund_account FROM fin_fund_ledger WHERE source_bill=?",
                String.class, receiptNo)).isEqualTo("公司微信");
        assertThat(jdbc.queryForObject("SELECT balance FROM base_fund_account WHERE fund_account_id='FA-W'",
                BigDecimal.class)).isEqualByComparingTo("250");
        assertThat(jdbc.queryForObject("SELECT balance FROM base_fund_account WHERE fund_account_id='FA-C'",
                BigDecimal.class)).isEqualByComparingTo("100");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow "
                + "WHERE receipt_no=? AND biz_type='AR_SETTLE_CASH'", Integer.class, receiptNo)).isEqualTo(2);
        assertThat(jdbc.queryForObject("SELECT ar_balance FROM fin_customer_account WHERE customer_code='C1'",
                BigDecimal.class)).isEqualByComparingTo("330");
        assertThat(count("fin_counterparty_ledger")).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT receive_status FROM sales_receipt WHERE receipt_no='R1'",
                String.class)).isEqualTo("部分收款");

        Map<String, Object> replay = confirmReceipt(receiptNo);
        assertThat(replay).containsEntry("alreadyConfirmed", true);
        assertThat(count("fin_fund_ledger")).isEqualTo(1);
        assertThat(count("fin_reconcile_record")).isEqualTo(2);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow "
                + "WHERE biz_type='AR_SETTLE_CASH'", Integer.class)).isEqualTo(2);
        assertThat(count("fin_counterparty_ledger")).isEqualTo(1);
    }

    @Test
    void cashMustUseIdempotentHandoverBeforeStrictConfirmation() {
        Map<String, Object> created = controller.create(
                request("CONFIRM-CASH", "FA-C", "60", allocation("AR1", "60"))).data();
        String receiptNo = String.valueOf(created.get("receiptNo"));
        String receiptId = String.valueOf(created.get("receiptId"));
        asErp();
        assertThatThrownBy(() -> confirmReceipt(receiptNo)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("必须先由业务员交账");
        salesLogin();
        assertThat(handoverController.candidates().data()).containsEntry("count", 1)
                .containsEntry("expectedAmount", new BigDecimal("60.00"));

        Map<String, Object> request = handoverRequest("HANDOVER-IDEM-1", "60", receiptId);
        Map<String, Object> handover = handoverController.create(request).data();
        String handoverNo = String.valueOf(handover.get("handoverNo"));
        assertThat(handover).containsEntry("status", "PENDING_CONFIRM")
                .containsEntry("hasDifference", false)
                .containsEntry("receiptCount", 1);
        assertThat(handoverController.candidates().data()).containsEntry("count", 0);
        assertThat(handoverController.create(request).data().get("handoverNo")).isEqualTo(handoverNo);
        Map<String, Object> conflict = new LinkedHashMap<>(request);
        conflict.put("actualAmount", "61");
        assertThatThrownBy(() -> handoverController.create(conflict)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("请求内容不一致");
        assertThat(count("sales_handover")).isEqualTo(1);
        assertThat(count("sales_handover_receipt")).isEqualTo(1);

        asErp();
        Map<String, Object> confirmed = confirmHandover(handoverNo);
        assertThat(confirmed).containsEntry("status", "APPROVED");
        assertThat(jdbc.queryForObject("SELECT sales_app_status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, receiptNo)).isEqualTo("RECONCILED");
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR1'",
                BigDecimal.class)).isEqualByComparingTo("60");
        assertThat(jdbc.queryForObject("SELECT balance FROM base_fund_account WHERE fund_account_id='FA-C'",
                BigDecimal.class)).isEqualByComparingTo("160");
        assertThat(count("fin_fund_ledger")).isEqualTo(1);
        assertThat(count("fin_reconcile_record")).isEqualTo(1);
        confirmHandover(handoverNo);
        assertThat(count("fin_fund_ledger")).isEqualTo(1);
        assertThat(count("fin_reconcile_record")).isEqualTo(1);

        salesLogin();
        Map<String, Object> record = receipts.detail(receiptNo);
        assertThat(record).containsEntry("handoverNo", handoverNo);
        assertThat(record.get("confirmedAt")).isNotNull();
        assertThat(receipts.page(new PageRequest(1, 20, null, null, Map.of())).records().get(0))
                .containsEntry("handoverNo", handoverNo)
                .containsEntry("confirmedAt", record.get("confirmedAt"));
    }

    @Test
    void differenceHandoverCannotAutoReconcileAndRejectOnlyReleasesHandoverReservation() {
        Map<String, Object> created = controller.create(
                request("DIFF-CASH", "FA-C", "60", allocation("AR1", "60"))).data();
        String receiptNo = String.valueOf(created.get("receiptNo"));
        String receiptId = String.valueOf(created.get("receiptId"));
        String handoverNo = String.valueOf(handoverController.create(
                handoverRequest("DIFF-HANDOVER", "50", receiptId)).data().get("handoverNo"));
        asErp();
        assertThatThrownBy(() -> confirmHandover(handoverNo)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("存在差异");
        assertThat(count("fin_fund_ledger")).isZero();
        assertThat(count("fin_reconcile_record")).isZero();
        Map<String, Object> rejected = transactions.execute(status -> financeController.reject(
                Map.of("handoverNo", handoverNo, "reason", "实缴少 10 元，请重新清点")).data());
        assertThat(rejected).containsEntry("status", "REJECTED")
                .containsEntry("rejectReason", "实缴少 10 元，请重新清点");
        assertThat(jdbc.queryForObject("SELECT sales_app_status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, receiptNo)).isEqualTo("PENDING_HANDOVER");
        assertThat(jdbc.queryForObject("SELECT sales_handover_no FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, receiptNo)).isNull();
        assertThat(jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no='AR1'",
                String.class)).isEqualTo(receiptNo);
        salesLogin();
        assertThat(handoverController.candidates().data()).containsEntry("count", 1);
        assertThat(handoverController.page(new PageRequest(1, 20, null, null,
                Map.of("status", "DIFFERENCE"))).data().total()).isEqualTo(1);
    }

    @Test
    void cashHandoverRollsBackEarlierReceiptsWhenAnyAllocationLockIsWrong() {
        Map<String, Object> first = controller.create(
                request("ROLLBACK-CASH-1", "FA-C", "60", allocation("AR1", "60"))).data();
        Map<String, Object> second = controller.create(
                request("ROLLBACK-CASH-2", "FA-C", "40", allocation("AR2", "40"))).data();
        String handoverNo = String.valueOf(handoverController.create(handoverRequest("ROLLBACK-HANDOVER",
                "100", String.valueOf(first.get("receiptId")), String.valueOf(second.get("receiptId"))))
                .data().get("handoverNo"));
        jdbc.update("UPDATE fin_ar SET settling_receipt_no='SK-OTHER' WHERE ar_no='AR2'");
        asErp();
        assertThatThrownBy(() -> confirmHandover(handoverNo)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("结算锁不属于当前收款单");
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR1'",
                BigDecimal.class)).isEqualByComparingTo("0");
        assertThat(jdbc.queryForObject("SELECT status FROM sales_handover WHERE handover_no=?",
                String.class, handoverNo)).isEqualTo("PENDING_CONFIRM");
        assertThat(jdbc.queryForObject("SELECT sales_app_status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, first.get("receiptNo")))
                .isEqualTo(SalesAppReceiptConfirmationService.HANDOVER_PENDING);
        assertThat(count("fin_fund_ledger")).isZero();
        assertThat(count("fin_reconcile_record")).isZero();
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_customer_account_flow "
                + "WHERE biz_type='AR_SETTLE_CASH'", Integer.class)).isZero();
        assertThat(count("fin_counterparty_ledger")).isZero();
        assertThat(jdbc.queryForObject("SELECT balance FROM base_fund_account WHERE fund_account_id='FA-C'",
                BigDecimal.class)).isEqualByComparingTo("100");
        assertThat(jdbc.queryForObject("SELECT ar_balance FROM fin_customer_account WHERE customer_code='C1'",
                BigDecimal.class)).isEqualByComparingTo("480");
    }

    private Map<String, Object> confirmReceipt(String receiptNo) {
        return transactions.execute(status -> financeController.confirmReceipt(
                Map.of("receiptNo", receiptNo)).data());
    }

    private Map<String, Object> confirmHandover(String handoverNo) {
        return transactions.execute(status -> financeController.confirm(
                Map.of("handoverNo", handoverNo)).data());
    }

    private static Map<String, Object> handoverRequest(String requestId, String actualAmount,
                                                        String... receiptIds) {
        Map<String, Object> request = new LinkedHashMap<>();
        request.put("clientRequestId", requestId);
        request.put("receiptIds", List.of(receiptIds));
        request.put("actualAmount", actualAmount);
        request.put("remark", "现金已清点");
        request.put("salesmanCode", "S002");
        request.put("warehouseId", "W2");
        return request;
    }

    private void salesLogin() {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private static void asErp() {
        CurrentUser.set(CurrentUser.of("U9", "finance", "财务", null,
                Set.of("FINANCE"), "FINANCE", "ERP", null));
    }

    private void assertFailure(Map<String, Object> request, String message) {
        assertThatThrownBy(() -> controller.create(request))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining(message);
    }

    private int count(String table) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Integer.class);
        return count == null ? 0 : count;
    }

    private static Map<String, Object> allocation(String arNo, String amount) {
        return Map.of("arNo", arNo, "amount", amount);
    }

    private static Map<String, Object> request(String requestId, String accountId, String amount,
                                               Map<String, Object>... allocations) {
        Map<String, Object> request = new LinkedHashMap<>();
        request.put("clientRequestId", requestId);
        request.put("customerCode", "C1");
        request.put("fundAccountId", accountId);
        request.put("amount", amount);
        request.put("allocations", new ArrayList<>(List.of(allocations)));
        request.put("proofs", "FA-W".equals(accountId)
                ? List.of(Map.of("objectKey", OBJECT_KEY, "url", PROOF_URL)) : List.of());
        request.put("remark", "门店现场收款");
        return request;
    }

    private void seed() {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,salesman,"
                + "salesman_code,status) VALUES('C1','C1','客户一','联系人一','张三','S001','NORMAL')");
        source("R1", "OB1");
        source("R2", "OB2");
        source("R3", "OB3");
        source("R4", "OB4");
        ar("AR1", "R1", "张三", "S001", "200");
        ar("AR2", "R2", "张三", "S001", "100");
        ar("AR3", "R3", "李四", "S002", "100");
        ar("AR4", "R4", "张三", "S001", "80");
        jdbc.update("INSERT INTO fin_customer_account(customer_code,customer_name,ar_balance,advance_balance) "
                + "VALUES('C1','客户一',480,0)");
        jdbc.update("INSERT INTO fin_customer_account_flow(flow_id,customer_code,customer_name,account_type,"
                + "biz_type,increase_amount,decrease_amount,balance_after,post_date,occurred_at,"
                + "reverse_status,biz_key) VALUES('CAF-OPENING','C1','客户一','AR','AR_OPENING',480,0,480,"
                + "'2026-10-01','2026-10-01 09:00:00','NORMAL','OPENING:C1')");
        fundAccount("FA-W", "W01", "公司微信", "WECHAT", true);
        fundAccount("FA-C", "C01", "业务现金", "CASH", false);
        fundAccount("FA-U", "U01", "未绑定账户", "ALIPAY", false);
        jdbc.update("INSERT INTO sales_app_employee_fund_account(binding_id,employee_id,fund_account_id,status) "
                + "VALUES('B1','E1','FA-W','NORMAL'),('B2','E1','FA-C','NORMAL')");
    }

    private void fundAccount(String id, String code, String name, String method, boolean proofRequired) {
        jdbc.update("INSERT INTO base_fund_account(fund_account_id,fund_account_code,fund_account_name,"
                        + "account_type,balance,status,parent_code,is_system,sales_app_enabled,"
                        + "sales_app_payment_method,sales_app_sort_order,sales_app_qr_url,"
                        + "sales_app_qr_object_key,sales_app_account_name,sales_app_account_no,"
                        + "sales_app_instruction,sales_app_proof_required) "
                        + "VALUES(?,?,?,'',100,'NORMAL','',FALSE,TRUE,?,?,?,?,?,?,?,?)",
                id, code, name, method, proofRequired ? 1 : 2,
                "/uploads/company/wechat.png", "SALES_APP_CONFIG/company-wechat.png",
                "公司收款户", "wx-001", "请核对户名后付款", proofRequired);
    }

    private void source(String receiptNo, String outboundNo) {
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,customer,warehouse,bill_date,"
                + "qty,amount,status,delivery_type) VALUES(?,?,?,'华东仓','2026-10-12',1,100,"
                + "'APPROVED','DELIVERY')", outboundNo, outboundNo, "客户一");
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,customer_code,"
                + "customer_name,warehouse,receipt_date,deliver_amount,status,delivery_type) "
                + "VALUES(?,?,?,'C1','客户一','华东仓','2026-10-12',100,'APPROVED','DELIVERY')",
                receiptNo, receiptNo, outboundNo);
    }

    private void ar(String arNo, String sourceBill, String salesman, String salesmanCode, String amount) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,ar_amount,"
                + "received_amount,unreceived_amount,due_date,status) VALUES(?,?,?,?,?,?,?,0,?,'2026-11-10',"
                + "'UNVERIFIED')", arNo, arNo, sourceBill, "客户一", salesman, salesmanCode,
                new BigDecimal(amount), new BigDecimal(amount));
    }
}
