package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.security.RequirePerm;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.storage.StorageService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.ArSettlementLockService;
import com.erp.finance.account.AdvanceWriteoffService;
import com.erp.finance.account.CustomerAccountService;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.system.KeyFields;
import com.erp.system.OperationAction;
import com.erp.system.OperationLogService;
import com.erp.system.OperationModule;
import com.fasterxml.jackson.databind.ObjectMapper;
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
import java.util.ArrayList;
import java.util.LinkedHashMap;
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
import static org.mockito.Mockito.when;

/**
 * 业务员端收款撤销（APP 本人 + PC 财务同一受控状态机）：
 * 现金未交账撤销并只释放本单锁、交账中必须财务驳回、非现金撤销、
 * 他人/他仓/已确认/已有资金或核销拒绝、重复撤销幂等、PC 走同一受控服务。
 */
class SalesAppReceiptCancellationTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final String OBJECT_KEY = "SALES_APP/S001/RECEIPT/2026-10-31/proof.jpg";
    private static final String PROOF_URL = "/uploads/" + OBJECT_KEY;

    private JdbcTemplate jdbc;
    private SalesAppReceiptController controller;
    private SalesHandoverController handoverController;
    private SalesHandoverFinanceController financeController;
    private TransactionTemplate transactions;
    private OperationLogService opLog;
    private DataSourceTransactionManager transactionManager;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_cancel_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seed();
        salesLogin();

        SalesAppContext context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        FieldMasker masker = mock(FieldMasker.class);
        SalesAppCustomerService customers = new SalesAppCustomerService(jdbc, context, dataScope, masker);
        SalesAppReceivableService receivables = new SalesAppReceivableService(
                jdbc, context, customers, dataScope, masker);
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.hasField("VIEW_AR_BALANCE")).thenReturn(true);
        StorageService storage = mock(StorageService.class);
        when(storage.download(anyString())).thenReturn(new byte[]{1, 2, 3});
        opLog = mock(OperationLogService.class);
        ArSettlementLockService locks = new ArSettlementLockService(jdbc);
        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        SalesAppReceiptService receipts = new SalesAppReceiptService(jdbc, context, customers, receivables,
                locks, billNos, storage, permissions, masker, opLog);
        transactionManager = new DataSourceTransactionManager(dataSource);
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
                jdbc, mock(com.erp.tms.service.GetuiPushClient.class));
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
    void cashPendingHandoverCancelReleasesOnlyItsOwnLockAndPostsNothing() {
        String cashNo = create("CANCEL-CASH", "FA-C", "60", allocation("AR1", "60"));
        String otherNo = create("CANCEL-OTHER", "FA-W", "40", allocation("AR2", "40"));
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settling_receipt_no=? "
                + "AND settle_status='SETTLING'", Integer.class, cashNo)).isEqualTo(1);

        Map<String, Object> cancelled = cancel(cashNo, "客户说这笔钱过几天一起结");
        assertThat(cancelled).containsEntry("receiptNo", cashNo)
                .containsEntry("status", "CANCELLED")
                .containsEntry("salesAppStatus", "VOID")
                .containsEntry("statusText", "已作废")
                .containsEntry("cancelReason", "客户说这笔钱过几天一起结")
                .containsEntry("alreadyCancelled", false)
                .containsEntry("unlockedCount", 1);
        assertThat(jdbc.queryForMap("SELECT status,sales_app_status,cancel_reason FROM fin_receipt_bill "
                + "WHERE receipt_no=?", cashNo)).containsEntry("STATUS", "CANCELLED")
                .containsEntry("SALES_APP_STATUS", "VOID")
                .containsEntry("CANCEL_REASON", "客户说这笔钱过几天一起结");
        // 只释放本收款单持有的锁；其他收款单的锁不受影响
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("NORMAL");
        assertThat(jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isNull();
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR2'", String.class))
                .isEqualTo("SETTLING");
        assertThat(jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no='AR2'", String.class))
                .isEqualTo(otherNo);
        // 未产生资金/核销
        assertThat(count("fin_fund_ledger")).isZero();
        assertThat(count("fin_reconcile_record")).isZero();
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR1'",
                BigDecimal.class)).isEqualByComparingTo("0");
        verify(opLog, times(1)).log(eq(OperationModule.FIN_RECEIPT), eq(OperationAction.CANCEL),
                eq(KeyFields.BIZ_FIN_RECEIPT), anyString(), eq(cashNo), anyString());

        // 重复撤销：幂等返回真实详情，不重复解锁、不重复记日志（同 key 重放必须同载荷，
        // 幂等服务约定「同 key 不同载荷始终拒绝」）
        Map<String, Object> replay = cancel(cashNo, "客户说这笔钱过几天一起结");
        // 幂等重放原样返回首次响应：alreadyCancelled=false、unlockedCount=1 均为首次执行现场；
        // 「不重复解锁、不重复记日志」由下方 DB 断言（无 SETTLING 残留、AR2 锁不动）与日志计数保证
        assertThat(replay).containsEntry("status", "CANCELLED")
                .containsEntry("salesAppStatus", "VOID")
                .containsEntry("cancelReason", "客户说这笔钱过几天一起结");
        assertThat(replay.get("alreadyCancelled")).isEqualTo(cancelled.get("alreadyCancelled"));
        assertThat(replay.get("unlockedCount")).isEqualTo(cancelled.get("unlockedCount"));
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settling_receipt_no=? "
                + "AND settle_status='SETTLING'", Integer.class, cashNo)).isZero();
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR2'", String.class))
                .isEqualTo("SETTLING");
        verify(opLog, times(1)).log(eq(OperationModule.FIN_RECEIPT), eq(OperationAction.CANCEL),
                eq(KeyFields.BIZ_FIN_RECEIPT), anyString(), eq(cashNo), anyString());
    }

    @Test
    void cashHandedOverCannotBeCancelledUntilFinanceRejectsAndRejectKeepsLock() {
        String cashNo = create("CANCEL-HANDOVER", "FA-C", "60", allocation("AR1", "60"));
        String receiptId = String.valueOf(jdbc.queryForObject(
                "SELECT receipt_id FROM fin_receipt_bill WHERE receipt_no=?", String.class, cashNo));
        String handoverNo = String.valueOf(handoverController.create(handoverRequest("CANCEL-HO-IDEM",
                "60", receiptId)).data().get("handoverNo"));
        assertThat(jdbc.queryForObject("SELECT sales_app_status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, cashNo)).isEqualTo("PENDING_HANDOVER_CONFIRM");

        // 交账中（PENDING_HANDOVER_CONFIRM）：APP 不能撤销，必须先由财务驳回
        assertThatThrownBy(() -> cancel(cashNo, "不想收了"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已交账待财务确认");
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("SETTLING");
        assertThat(jdbc.queryForObject("SELECT status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, cashNo)).isEqualTo("PENDING");

        // 财务驳回：只释放交账占用，不解除应收锁（驳回保锁回归断言）
        asErp();
        Map<String, Object> rejected = transactions.execute(status -> financeController.reject(
                Map.of("handoverNo", handoverNo, "reason", "实缴与应交不一致")).data());
        assertThat(rejected).containsEntry("status", "REJECTED");
        assertThat(jdbc.queryForObject("SELECT sales_app_status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, cashNo)).isEqualTo("PENDING_HANDOVER");
        assertThat(jdbc.queryForObject("SELECT settling_receipt_no FROM fin_ar WHERE ar_no='AR1'",
                String.class)).isEqualTo(cashNo);

        // 驳回后回到 PENDING_HANDOVER，可撤销且只释放自己的锁
        salesLogin();
        Map<String, Object> cancelled = cancel(cashNo, "驳回后撤销");
        assertThat(cancelled).containsEntry("alreadyCancelled", false)
                .containsEntry("unlockedCount", 1);
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR1'", String.class))
                .isEqualTo("NORMAL");
        assertThat(count("fin_fund_ledger")).isZero();
        assertThat(count("fin_reconcile_record")).isZero();
    }

    @Test
    void nonCashPendingConfirmCanBeCancelledBySalesmanAndFinance() {
        String wechatNo = create("CANCEL-WECHAT", "FA-W", "40", allocation("AR2", "40"));
        Map<String, Object> cancelled = cancel(wechatNo, "客户改用其他方式支付");
        assertThat(cancelled).containsEntry("status", "CANCELLED")
                .containsEntry("salesAppStatus", "VOID")
                .containsEntry("paymentMethod", "WECHAT")
                .containsEntry("unlockedCount", 1);
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR2'", String.class))
                .isEqualTo("NORMAL");

        // PC 财务作废走同一受控服务
        String pcNo = create("CANCEL-PC", "FA-W", "50", allocation("AR3", "50"));
        asErp();
        Map<String, Object> pcCancelled = transactions.execute(status -> financeController.cancelReceipt(
                Map.of("receiptNo", pcNo, "reason", "财务核实未到账")).data());
        assertThat(pcCancelled).containsEntry("status", "CANCELLED")
                .containsEntry("salesAppStatus", "VOID")
                .containsEntry("alreadyCancelled", false)
                .containsEntry("unlockedCount", 1);
        assertThat(jdbc.queryForObject("SELECT settle_status FROM fin_ar WHERE ar_no='AR3'", String.class))
                .isEqualTo("NORMAL");
    }

    @Test
    void foreignWarehouseAuditedOrMoneyPostedReceiptsAreRefused() {
        // 他人（其他业务员/其他仓）不能撤销
        String ownNo = create("CANCEL-OWN", "FA-C", "60", allocation("AR1", "60"));
        CurrentUser.set(CurrentUser.of("U2", "sales2", "李四", "E2",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W2"));
        assertThatThrownBy(() -> cancel(ownNo, "别人来撤")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不存在或无权撤销");
        assertThat(jdbc.queryForObject("SELECT status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, ownNo)).isEqualTo("PENDING");

        // 已确认（APPROVED + 资金流水 + 核销）不能撤销
        salesLogin();
        String auditedNo = create("CANCEL-AUDITED", "FA-W", "100", allocation("AR4", "80"), allocation("AR2", "20"));
        asErp();
        transactions.execute(status -> financeController.confirmReceipt(Map.of("receiptNo", auditedNo)).data());
        assertThatThrownBy(() -> transactions.execute(status -> financeController.cancelReceipt(
                Map.of("receiptNo", auditedNo, "reason", "撤销"))).data())
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已审核或已入账");
        assertThat(jdbc.queryForObject("SELECT sales_app_status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, auditedNo)).isEqualTo("RECONCILED");

        // 已有资金流水（未审核）不能撤销（AR4 已被 CANCEL-AUDITED 全额核销，改用余量 80 的 AR2）
        salesLogin();
        String fundNo = create("CANCEL-FUND", "FA-W", "30", allocation("AR2", "30"));
        jdbc.update("INSERT INTO fin_fund_ledger(ledger_id,ledger_no,fund_account,direction,amount,"
                + "source_bill,balance_after,occurred_at,operator_name) VALUES('FL1','FLN1','公司微信',"
                + "'IN',30,?,'130','2026-10-31 10:00:00','测试')", fundNo);
        assertThatThrownBy(() -> cancel(fundNo, "撤销")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("已产生资金流水");

        // 已有核销记录（未审核、无资金流水）不能撤销（AR3 未被占用）
        String recNo = create("CANCEL-REC", "FA-W", "30", allocation("AR3", "30"));
        jdbc.update("INSERT INTO fin_reconcile_record(record_id,receipt_no,receipt_date,business_no,"
                + "business_type,business_date,counterparty_type,counterparty_code,counterparty_name,"
                + "reconcile_amount,receipt_remark,business_remark,ar_no,source_bill) "
                + "VALUES('RR1',?,'2026-10-31',?,'SALES_RECEIPT','2026-10-31','CUSTOMER','C1','客户一',"
                + "30,'','','AR4','OB4')", recNo, recNo);
        assertThatThrownBy(() -> cancel(recNo, "撤销")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("已有核销记录");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settling_receipt_no=? "
                + "AND settle_status='SETTLING'", Integer.class, recNo)).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT status FROM fin_receipt_bill WHERE receipt_no=?",
                String.class, recNo)).isEqualTo("PENDING");

        // 原因必填
        assertThatThrownBy(() -> cancel(recNo, "  ")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("请填写撤销原因");
    }

    @Test
    void cancelEndpointsDeclareRequiredPermissionsAndRepeatCancelKeepsIdempotency() {
        Method appCancel = requireMethod(SalesAppReceiptController.class, "cancel");
        assertThat(appCancel.getAnnotation(RequirePerm.class).value()).isEqualTo("sales_app.receipt.add");
        Method pcCancel = requireMethod(SalesHandoverFinanceController.class, "cancelReceipt");
        assertThat(pcCancel.getAnnotation(RequirePerm.class).value()).isEqualTo("fin.sales_receipt.cancel");

        // 幂等执行器：同 clientRequestId 重放返回首次结果，不产生第二张撤销记录
        String cashNo = create("CANCEL-IDEM", "FA-C", "60", allocation("AR1", "60"));
        Map<String, Object> request = cancelRequest("CANCEL-IDEM-KEY", cashNo, "撤销原因");
        Map<String, Object> first = controller.cancel(request).data();
        Map<String, Object> replay = controller.cancel(request).data();
        assertThat(replay.get("receiptNo")).isEqualTo(first.get("receiptNo"));
        assertThat(replay.get("alreadyCancelled")).isEqualTo(first.get("alreadyCancelled"));
        // create 登记占一行（SALES_RECEIPT_CREATE）；同 key 重放的撤销不新增第二行（SALES_RECEIPT_CANCEL）
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sys_idempotency WHERE biz_type=?",
                Integer.class, "SALES_RECEIPT_CREATE")).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sys_idempotency WHERE biz_type=?",
                Integer.class, "SALES_RECEIPT_CANCEL")).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM fin_ar WHERE settling_receipt_no=?",
                Integer.class, cashNo)).isZero();
    }

    // ============================ 工具 ============================

    private Map<String, Object> cancel(String receiptNo, String reason) {
        return controller.cancel(cancelRequest("CANCEL-KEY-" + receiptNo, receiptNo, reason)).data();
    }

    private static Map<String, Object> cancelRequest(String key, String receiptNo, String reason) {
        Map<String, Object> request = new LinkedHashMap<>();
        request.put("clientRequestId", key);
        request.put("receiptNo", receiptNo);
        request.put("reason", reason);
        return request;
    }

    private String create(String requestId, String accountId, String amount,
                          Map<String, Object>... allocations) {
        return String.valueOf(controller.create(request(requestId, accountId, amount, allocations))
                .data().get("receiptNo"));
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

    private void salesLogin() {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private static void asErp() {
        CurrentUser.set(CurrentUser.of("U9", "finance", "财务", null,
                Set.of("FINANCE"), "FINANCE", "ERP", null));
    }

    private int count(String table) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Integer.class);
        return count == null ? 0 : count;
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
        ar("AR1", "R1", "200");
        ar("AR2", "R2", "100");
        ar("AR3", "R3", "100");
        ar("AR4", "R4", "80");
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

    private void ar(String arNo, String sourceBill, String amount) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,ar_amount,"
                + "received_amount,unreceived_amount,due_date,status) VALUES(?,?,?,?,?,?,?,0,?,'2026-11-10',"
                + "'UNVERIFIED')", arNo, arNo, sourceBill, "客户一", "张三", "S001",
                new BigDecimal(amount), new BigDecimal(amount));
    }
}
