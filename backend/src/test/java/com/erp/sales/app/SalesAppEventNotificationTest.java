package com.erp.sales.app;

import com.erp.base.CustomerImportSupport;
import com.erp.base.service.BaseCustomerCommandService;
import com.erp.common.api.ApiResponse;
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
import com.erp.inventory.service.InventoryCostService;
import com.erp.sales.OrderController;
import com.erp.sales.SalesOrderCreateService;
import com.erp.sales.SalesOrderUpdateService;
import com.erp.sales.SalesPriceService;
import com.erp.sales.SalesReturnController;
import com.erp.sales.admin.SalesVisitAdminService;
import com.erp.sales.admin.SalesVisitPlanAdminController;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import com.erp.tms.service.GetuiPushClient;
import com.erp.wms.BinStockService;
import com.erp.wms.WmsInboundService;
import com.erp.wms.WmsWarehouseResolver;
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
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/**
 * 业务员消息生产链专项：订单普通审核/快速开单审核、拓店审核通过/驳回、
 * 客户档案变更通过/驳回、拜访计划 PC 催办（真接口）、交账财务确认/驳回、
 * 收款确认到账、退货审核/实际入库。
 *
 * <p>真实全量 H2 迁移 + 现有 fixture 风格；逐事件断言通知类型/标题/内容/linkId/收件人，
 * 重复审核不重复通知、越权催办拒绝、业务员无档案拒绝、主事务回滚不通知。
 */
class SalesAppEventNotificationTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private static final String OBJECT_KEY = "SALES_APP/S001/RECEIPT/2026-10-31/proof.jpg";
    private static final String PROOF_URL = "/uploads/" + OBJECT_KEY;

    private JdbcTemplate jdbc;
    private TransactionTemplate transactions;
    private SalesVisitAdminService admin;
    private SalesVisitPlanAdminController visitAdminController;
    private SalesAppReceiptController receiptController;
    private SalesHandoverController handoverController;
    private SalesHandoverFinanceController financeController;
    private SalesAppReturnController appReturn;
    private SalesReturnController pcReturn;
    private OrderController orders;
    private SalesOrderCreateService orderCreator;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_event_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        transactions = new TransactionTemplate(new DataSourceTransactionManager(dataSource));
        seed();

        SalesAppNotificationService notifications = new SalesAppNotificationService(
                jdbc, mock(GetuiPushClient.class));
        SalesAppContext context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        FieldMasker masker = mock(FieldMasker.class);
        SalesAppCustomerService customers = new SalesAppCustomerService(jdbc, context, dataScope, masker);
        SalesAppCustomerChangeService changes = new SalesAppCustomerChangeService(jdbc, context, customers);
        admin = new SalesVisitAdminService(jdbc, dataScope,
                new BaseCustomerCommandService(FakeCustomerService.build(jdbc), jdbc),
                new CustomerImportSupport(jdbc), changes, notifications);
        visitAdminController = new SalesVisitPlanAdminController(admin);

        OperationLogService opLog = mock(OperationLogService.class);
        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        ArSettlementLockService locks = new ArSettlementLockService(jdbc);
        SalesAppReceivableService receivables = new SalesAppReceivableService(jdbc, context, customers,
                dataScope, masker);
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.hasField("VIEW_AR_BALANCE")).thenReturn(true);
        StorageService storage = mock(StorageService.class);
        when(storage.download(anyString())).thenReturn(new byte[]{1, 2, 3});
        SalesAppReceiptService receipts = new SalesAppReceiptService(jdbc, context, customers, receivables,
                locks, billNos, storage, permissions, masker, opLog);
        SalesAppReceiptCancellationService cancellations =
                new SalesAppReceiptCancellationService(jdbc, context, locks, opLog);
        receiptController = new SalesAppReceiptController(receipts, cancellations, new IdempotencyService(
                jdbc, new ObjectMapper(), new DataSourceTransactionManager(dataSource)));
        CustomerAccountService customerAccounts = new CustomerAccountService(jdbc, opLog);
        BizDayCloseGuard dayCloseGuard = mock(BizDayCloseGuard.class);
        AdvanceWriteoffService advanceWriteoffs = new AdvanceWriteoffService(jdbc, billNos,
                customerAccounts, mock(GlHookService.class), dayCloseGuard, opLog, locks);
        SalesAppReceiptConfirmationService confirmations = new SalesAppReceiptConfirmationService(jdbc,
                customerAccounts, advanceWriteoffs, locks, dayCloseGuard,
                new SalesAppFundPostingService(jdbc), opLog, notifications);
        SalesHandoverService handovers = new SalesHandoverService(jdbc, context, billNos, confirmations,
                opLog, notifications);
        handoverController = new SalesHandoverController(handovers, new IdempotencyService(
                jdbc, new ObjectMapper(), new DataSourceTransactionManager(dataSource)));
        financeController = new SalesHandoverFinanceController(handovers, confirmations, cancellations);

        InventoryCostService inventory = mock(InventoryCostService.class);
        when(inventory.getCurrentCostPrice(anyString(), anyString())).thenReturn(new BigDecimal("5"));
        orderCreator = mock(SalesOrderCreateService.class);
        orders = new OrderController(jdbc, billNos, inventory, mock(WmsInboundService.class),
                opLog, dataScope, masker, dayCloseGuard, mock(com.erp.base.GoodsImportSupport.class),
                orderCreator, mock(SalesOrderUpdateService.class), notifications);
        SalesAppReturnService returns = new SalesAppReturnService(jdbc, context, customers,
                new SalesPriceService(jdbc), billNos, opLog, new DataScopeService(jdbc));
        appReturn = new SalesAppReturnController(returns, new IdempotencyService(
                jdbc, new ObjectMapper(), new DataSourceTransactionManager(dataSource)));
        SysParamService params = mock(SysParamService.class);
        when(params.getInt(anyString(), anyInt(), anyInt(), anyInt()))
                .thenAnswer(invocation -> invocation.getArgument(1));
        when(params.get(anyString(), anyString())).thenAnswer(invocation -> invocation.getArgument(1));
        pcReturn = new SalesReturnController(jdbc, inventory, billNos, null, opLog,
                mock(GlHookService.class), new DataScopeService(jdbc), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), mock(com.erp.base.GoodsImportSupport.class), notifications,
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));
        WmsInboundService wms = new WmsInboundService(jdbc, billNos, params, null, inventory, pcReturn,
                new WmsWarehouseResolver(jdbc), mock(PermissionService.class),
                new BinStockService(jdbc));
        // 让 PC 推送仓库走真实 WMS 任务链（先建空 PC 控制器再注回，循环依赖用字段替换）
        pcReturn = new SalesReturnController(jdbc, inventory, billNos, wms, opLog,
                mock(GlHookService.class), new DataScopeService(jdbc), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class), mock(com.erp.base.GoodsImportSupport.class), notifications,
                new com.erp.finance.account.CustomerAccountService(jdbc, opLog));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    // ========================================================================
    //  拓店审核（A2）：通过/驳回 → CUSTOMER_APPLICATION 通知申请人
    // ========================================================================

    @Test
    void applyAuditNotifiesApplicantAndDuplicateAuditDoesNotRepeat() {
        jdbc.update("INSERT INTO cust_apply(apply_id,apply_no,customer_name,contact_name,mobile,"
                + "detail_address,channel_type,estimated_level,longitude,latitude,store_photo_url,"
                + "store_photo_object_key,applicant_employee_id,applicant_salesman_code,"
                + "applicant_salesman_name,status) VALUES('CA1','CAPP1','新店测试','张老板','13800001111',"
                + "'浦东新区世纪大道 88 号','便利店','A',121.4737,31.2304,'http://oss/x/store.jpg',"
                + "'SALES_APP/S001/CUSTOMER/store.jpg','E1','S001','张三','PENDING')");
        loginAdmin();

        // 事务内审核 + 提交后才通知（commit-then-notify 的业务级验证）
        Map<String, Object> audited = transactions.execute(status -> admin.applyAudit("CA1",
                Map.of("priceGroupCode", "PG01", "creditLimit", "5000")));
        assertThat(audited).containsEntry("status", "APPROVED").containsEntry("alreadyAudited", false);
        Map<String, Object> message = notification("拓店申请审核通过");
        assertThat(message.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(message.get("NOTIFY_TYPE")).isEqualTo("CUSTOMER_APPLICATION");
        assertThat(message.get("LINK_TYPE")).isEqualTo("CUSTOMER_APPLICATION");
        assertThat(message.get("LINK_ID")).isEqualTo("CA1"); // 真实申请 ID，不是假链接
        assertThat(String.valueOf(message.get("CONTENT")))
                .contains("门店：新店测试").contains("已审核通过").contains("客户档案编码：K");
        assertThat(count("sales_app_notification")).isEqualTo(1);

        // 重复审核：提前返回首次结果，不再发第二条消息
        Map<String, Object> again = admin.applyAudit("CA1", Map.of("priceGroupCode", "PG01"));
        assertThat(again).containsEntry("alreadyAudited", true);
        assertThat(count("sales_app_notification")).isEqualTo(1);
    }

    @Test
    void applyRejectNotifiesApplicantWithReason() {
        jdbc.update("INSERT INTO cust_apply(apply_id,apply_no,customer_name,contact_name,mobile,"
                + "detail_address,applicant_employee_id,applicant_salesman_code,applicant_salesman_name,"
                + "status) VALUES('CA2','CAPP2','新店测试','张老板','13800001111','浦东新区世纪大道 88 号',"
                + "'E1','S001','张三','PENDING')");
        loginAdmin();
        assertThat(admin.applyReject("CA2", Map.of("reason", "经营地址与营业执照不一致")))
                .containsEntry("status", "REJECTED");
        Map<String, Object> message = notification("拓店申请被驳回");
        assertThat(message.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(message.get("NOTIFY_TYPE")).isEqualTo("CUSTOMER_APPLICATION");
        assertThat(message.get("LINK_ID")).isEqualTo("CA2");
        assertThat(String.valueOf(message.get("CONTENT")))
                .contains("门店：新店测试").contains("经营地址与营业执照不一致");
        // 驳回后审核被拒：只有一条驳回消息
        assertThatThrownBy(() -> admin.applyAudit("CA2", Map.of("priceGroupCode", "PG01")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已被驳回");
        assertThat(count("sales_app_notification")).isEqualTo(1);
    }

    // ========================================================================
    //  客户档案变更审核：分类仍是 CUSTOMER_APPLICATION，深链独立 CUSTOMER_CHANGE
    // ========================================================================

    @Test
    void changeApproveAndRejectNotifyApplicant() {
        jdbc.update("INSERT INTO base_customer_change_apply(apply_id,customer_code,applicant_employee_id,"
                + "applicant_salesman_code,applicant_salesman_name,status,payload_json,before_json,after_json,base_hash) "
                + "VALUES('CC1','C1','E1','S001','张三','PENDING',"
                + "'{\"mobile\":\"13900000000\",\"contactName\":\"张老板\",\"reason\":\"更换手机号\"}',"
                + "'{\"contactName\":\"原联系人\"}','{\"contactName\":\"张老板\"}','')");
        jdbc.update("INSERT INTO base_customer_change_apply(apply_id,customer_code,applicant_employee_id,"
                + "applicant_salesman_code,applicant_salesman_name,status,payload_json,base_hash) "
                + "VALUES('CC2','C2','E2','S002','李四','PENDING',"
                + "'{\"mobile\":\"13811112222\",\"reason\":\"换号\"}','')");
        loginAdmin();

        Map<String, Object> changeDetail = admin.changeDetail("CC1");
        assertThat(changeDetail).containsKeys("beforeJson", "afterJson").doesNotContainKey("payloadJson");
        assertThat(String.valueOf(changeDetail.get("beforeJson"))).contains("原联系人");
        assertThat(String.valueOf(changeDetail.get("afterJson"))).contains("张老板");

        assertThat(admin.changeApprove("CC1")).containsEntry("status", "APPROVED")
                .containsEntry("alreadyAudited", false);
        Map<String, Object> approved = notification("客户档案变更审核通过");
        assertThat(approved.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(approved.get("NOTIFY_TYPE")).isEqualTo("CUSTOMER_APPLICATION");
        assertThat(approved.get("LINK_TYPE")).isEqualTo("CUSTOMER_CHANGE");
        assertThat(approved.get("LINK_ID")).isEqualTo("CC1");
        assertThat(String.valueOf(approved.get("CONTENT"))).contains("客户「客户一」").contains("已审核通过");
        // 真实回写生效
        assertThat(string("SELECT mobile FROM base_customer WHERE customer_code='C1'")).isEqualTo("13900000000");

        // 重复审核不重复通知
        assertThat(admin.changeApprove("CC1")).containsEntry("alreadyAudited", true);
        assertThat(count("sales_app_notification")).isEqualTo(1);

        assertThat(admin.changeReject("CC2", Map.of("reason", "客户已流失"))).containsEntry("status", "REJECTED");
        Map<String, Object> rejected = notification("客户档案变更被驳回");
        assertThat(rejected.get("EMPLOYEE_ID")).isEqualTo("E2");
        assertThat(rejected.get("NOTIFY_TYPE")).isEqualTo("CUSTOMER_APPLICATION");
        assertThat(rejected.get("LINK_TYPE")).isEqualTo("CUSTOMER_CHANGE");
        assertThat(rejected.get("LINK_ID")).isEqualTo("CC2");
        assertThat(String.valueOf(rejected.get("CONTENT"))).contains("客户「客户二」").contains("客户已流失");
        assertThat(count("sales_app_notification")).isEqualTo(2);
    }

    // ========================================================================
    //  PC 拜访计划催办：真接口 + VISIT 消息 + 数据范围/档案校验
    // ========================================================================

    @Test
    void planRemindRealEndpointSendsVisitMessageAndReturnsRealResult() {
        seedPlan("VP1", "S001", "张三");
        loginAdmin();
        // PC 真接口：POST /sales/admin/visit-plan/remind
        Map<String, Object> result = visitAdminController.remind(Map.of("planId", "VP1")).data();
        assertThat(result).containsEntry("planId", "VP1")
                .containsEntry("salesmanCode", "S001")
                .containsEntry("salesmanName", "张三")
                .containsEntry("employeeId", "E1")
                .containsEntry("notified", true);
        assertThat(String.valueOf(result.get("messageId"))).startsWith("SN");
        Map<String, Object> message = notification("拜访计划催办");
        assertThat(message.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(message.get("NOTIFY_TYPE")).isEqualTo("VISIT");
        assertThat(message.get("LINK_TYPE")).isEqualTo("VISIT");
        assertThat(message.get("LINK_ID")).isEqualTo("VP1"); // linkId = 计划 ID
        assertThat(String.valueOf(message.get("CONTENT")))
                .contains(LocalDate.now().toString()).contains("2 家门店待拜访");
        // 消息 ID 真实：APP 端详情可读到这条
        assertThat(string("SELECT message_id FROM sales_app_notification WHERE title='拜访计划催办'"))
                .isEqualTo(result.get("messageId"));

        // 空计划编号：真实错误
        assertThatThrownBy(() -> visitAdminController.remind(Map.of("planId", "")).data())
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("计划编号不能为空");
        // 计划不存在：真实错误
        assertThatThrownBy(() -> visitAdminController.remind(Map.of("planId", "VP-NOPE")).data())
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("拜访计划不存在");
    }

    @Test
    void planRemindRejectsOutOfScopeAndMissingSalesmanProfile() {
        seedPlan("VP1", "S001", "张三");
        seedPlan("VP2", "S003", "赵六");
        loginRestricted("E7"); // SELF → S009，不是 S001/S003

        // 越权催办：计划业务员不在当前人数据范围内 → 真实拒绝，不伪成功
        assertThatThrownBy(() -> visitAdminController.remind(Map.of("planId", "VP1")).data())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("无权催办该业务员的拜访计划");
        assertThat(count("sales_app_notification")).isZero();

        // 业务员无档案：S003 无 base_employee 行 → 无法映射收件人，真实报错
        loginRestricted("E1"); // SELF → S001，VP2(S003) 不在范围内先被拦
        assertThatThrownBy(() -> visitAdminController.remind(Map.of("planId", "VP2")).data())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("无权催办该业务员的拜访计划");
        assertThat(count("sales_app_notification")).isZero();

        // 超管视角下 S003 无档案 → 收件人不可解析报错（不伪造成功）
        loginAdmin();
        assertThatThrownBy(() -> visitAdminController.remind(Map.of("planId", "VP2")).data())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("业务员不存在或已停用，无法催办：S003");
        assertThat(count("sales_app_notification")).isZero();

        // 本人（SELF 数据范围）催办自己业务员的计划：按 employee_code 匹配 → 允许，
        // 返回真实 messageId 并落一条 VISIT 消息
        loginRestricted("E1"); // SELF → S001
        Map<String, Object> self = visitAdminController.remind(Map.of("planId", "VP1")).data();
        assertThat(self).containsEntry("notified", true).containsEntry("employeeId", "E1");
        assertThat(String.valueOf(self.get("messageId"))).startsWith("SN");
        Map<String, Object> mine = notification("拜访计划催办");
        assertThat(mine.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(mine.get("NOTIFY_TYPE")).isEqualTo("VISIT");
        assertThat(mine.get("LINK_ID")).isEqualTo("VP1");
    }

    @Test
    void planRemindFailsLoudlyWhenMessageCannotBePersisted() {
        seedPlan("VP1", "S001", "张三");
        loginAdmin();
        // 站内消息表不可写（模拟落库失败）：notify 吞异常返回 null，
        // 催办必须如实报错而不是返回「已催办」假成功
        jdbc.update("DROP TABLE sales_app_notification");
        assertThatThrownBy(() -> visitAdminController.remind(Map.of("planId", "VP1")).data())
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("站内消息发送失败，请稍后重试");
    }

    // ========================================================================
    //  订单审核/快速开单审核 → ORDER 通知订单业务员
    // ========================================================================

    @Test
    void orderAuditNotifiesSalesmanAfterCommitWithoutDuplicates() {
        seedPendingOrder("SO1", "SO-NOTIFY-1", "S001");
        seedPendingOrder("SO2", "SO-NOTIFY-2", "S002");
        when(orderCreator.create(org.mockito.ArgumentMatchers.anyMap()))
                .thenReturn(new SalesOrderCreateService.CreateResult(
                        "SO2", "SO-NOTIFY-2", new BigDecimal("20"), "已保存", null));
        loginAdmin();

        // 回滚订单审核：订单与消息都不保留。
        transactions.executeWithoutResult(status -> {
            assertThat(orders.auditSales(Map.of("orderId", "SO1")).code()).isEqualTo("0");
            assertThat(count("sales_app_notification")).isZero();
            status.setRollbackOnly();
        });
        assertThat(string("SELECT status FROM sales_order WHERE order_id='SO1'")).isEqualTo("PENDING");
        assertThat(count("sales_app_notification")).isZero();

        // 普通审核提交后只生成一条；业务员编号映射员工，而不是信任请求收件人。
        transactions.executeWithoutResult(status -> {
            assertThat(orders.auditSales(Map.of("orderId", "SO1", "employeeId", "E2")).code())
                    .isEqualTo("0");
            assertThat(count("sales_app_notification")).isZero();
        });
        Map<String, Object> audited = notification("订单审核通过");
        assertThat(audited.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(audited.get("NOTIFY_TYPE")).isEqualTo("ORDER");
        assertThat(audited.get("LINK_TYPE")).isEqualTo("ORDER");
        assertThat(audited.get("LINK_ID")).isEqualTo("SO1");
        assertThat(String.valueOf(audited.get("CONTENT"))).contains("SO-NOTIFY-1").contains("已审核通过");
        assertThat(orders.auditSales(Map.of("orderId", "SO1")).code()).isEqualTo("400");
        assertThat(count("sales_app_notification")).isEqualTo(1);

        // 快速开单内联审核同样通知，且不会与普通审核入口形成双消息。
        transactions.executeWithoutResult(status -> {
            assertThat(orders.quickOrderCreateAndAudit(Map.of()).code()).isEqualTo("0");
            assertThat(count("sales_app_notification")).isEqualTo(1);
        });
        List<Map<String, Object>> quick = jdbc.queryForList(
                "SELECT * FROM sales_app_notification WHERE link_id='SO2'");
        assertThat(quick).hasSize(1);
        assertThat(quick.get(0).get("EMPLOYEE_ID")).isEqualTo("E2");
        assertThat(quick.get(0).get("NOTIFY_TYPE")).isEqualTo("ORDER");
        assertThat(quick.get(0).get("LINK_TYPE")).isEqualTo("ORDER");
        assertThat(orders.auditSales(Map.of("orderId", "SO2")).code()).isEqualTo("400");
        assertThat(count("sales_app_notification")).isEqualTo(2);
    }

    private void seedPendingOrder(String orderId, String orderNo, String salesmanCode) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer,salesman,salesman_code,"
                + "bill_date,amount,unpaid_amount,status) VALUES(?,?,'客户一','张三',?,CURRENT_DATE,20,20,'PENDING')",
                orderId, orderNo, salesmanCode);
    }

    // ========================================================================
    //  交账财务确认/驳回 → HANDOVER 通知交账人
    // ========================================================================

    @Test
    void handoverConfirmAndRejectNotifyCashier() {
        loginSalesman();
        // 无差异交账：确认 → 已确认消息
        String r1 = createCashReceipt("HAND-CONF-1", "AR1", "60");
        String r2 = createCashReceipt("HAND-CONF-2", "AR2", "40");
        String confirmNo = handoverNo("HAND-CONF", "100", r1, r2);
        asErp();
        transactions.executeWithoutResult(status ->
                financeController.confirm(Map.of("handoverNo", confirmNo)));
        Map<String, Object> confirmed = notification("交账已确认");
        assertThat(confirmed.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(confirmed.get("NOTIFY_TYPE")).isEqualTo("HANDOVER");
        assertThat(confirmed.get("LINK_TYPE")).isEqualTo("HANDOVER");
        assertThat(confirmed.get("LINK_ID")).isEqualTo(confirmNo); // linkId = 交账单号
        assertThat(String.valueOf(confirmed.get("CONTENT")))
                .contains(confirmNo).contains("已由财务确认").contains("实缴 100 元");
        // 现金收款确认不单独发 RECEIPT（由交账消息覆盖，避免一单双通知）
        assertThat(count("sales_app_notification")).isEqualTo(1);
        // 已确认交账单重复确认提前返回：不重复通知
        asErp();
        financeController.confirm(Map.of("handoverNo", confirmNo));
        assertThat(count("sales_app_notification")).isEqualTo(1);

        // 有差异交账：驳回 → 被驳回消息（原因入内容）
        loginSalesman();
        String r3 = createCashReceipt("HAND-REJ-1", "AR4", "80");
        String rejectNo = handoverNo("HAND-REJ", "70", r3);
        asErp();
        financeController.reject(Map.of("handoverNo", rejectNo, "reason", "实缴与应交不符，请重新清点"));
        Map<String, Object> rejected = notification("交账被驳回");
        assertThat(rejected.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(rejected.get("NOTIFY_TYPE")).isEqualTo("HANDOVER");
        assertThat(rejected.get("LINK_ID")).isEqualTo(rejectNo);
        assertThat(String.valueOf(rejected.get("CONTENT")))
                .contains(rejectNo).contains("原因：实缴与应交不符，请重新清点");
        // 驳回后再次驳回被状态机拒绝：不重复通知
        assertThatThrownBy(() -> financeController.reject(
                Map.of("handoverNo", rejectNo, "reason", "x")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("仅待确认交账单可以驳回");
        assertThat(count("sales_app_notification")).isEqualTo(2);
    }

    // ========================================================================
    //  收款确认到账（非现金）→ RECEIPT 通知登记业务员
    // ========================================================================

    @Test
    void receiptConfirmNonCashNotifiesRegistrar() {
        loginSalesman();
        String receiptNo = createReceipt("RCPT-NONCASH-1", "FA-W", "100", allocation("AR1", "100"));
        asErp();
        transactions.executeWithoutResult(status ->
                financeController.confirmReceipt(Map.of("receiptNo", receiptNo)));
        Map<String, Object> message = notification("收款已确认到账");
        assertThat(message.get("EMPLOYEE_ID")).isEqualTo("E1"); // salesman_code=S001 → E1
        assertThat(message.get("NOTIFY_TYPE")).isEqualTo("RECEIPT");
        assertThat(message.get("LINK_TYPE")).isEqualTo("RECEIPT");
        assertThat(message.get("LINK_ID")).isEqualTo(receiptNo); // linkId = 收款单号
        assertThat(String.valueOf(message.get("CONTENT")))
                .contains(receiptNo).contains("已确认到账 100 元");
        assertThat(count("sales_app_notification")).isEqualTo(1);

        // 已确认单重复确认提前返回：不重复通知
        asErp();
        financeController.confirmReceipt(Map.of("receiptNo", receiptNo));
        assertThat(count("sales_app_notification")).isEqualTo(1);
    }

    // ========================================================================
    //  退货审核 / 实际入库 → RETURN 通知申请人
    // ========================================================================

    @Test
    void returnAuditAndInboundNotifyApplicant() {
        loginSalesman();
        ApiResponse<Map<String, Object>> created = appReturn.create(byBill("EVT-RETURN-1", "OB1",
                List.of(item("G1", 2, 2, "L1"))));
        String applyNo = String.valueOf(created.data().get("applyNo"));
        asErp();
        pcReturn.confirmReturnOrder(new SalesReturnController.AuditRequest(applyNo, ""));
        String inboundNo = String.valueOf(pcReturn.pushWarehouse(
                new SalesReturnController.AuditRequest(applyNo, "")).data().get("inboundNo"));
        String taskId = string("SELECT task_id FROM wms_inbound_task WHERE source_order_no='"
                + inboundNo + "' AND inbound_type='SALES_RETURN'");

        // 实际入库（未收货直接过账，按 0 回库）→ 入库结果通知（linkId = 入库单号）
        pcReturn.auditFromWms(inboundNo, taskId, "仓管");
        Map<String, Object> inbound = notification("退货已实际入库");
        assertThat(inbound.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(inbound.get("NOTIFY_TYPE")).isEqualTo("RETURN");
        assertThat(inbound.get("LINK_TYPE")).isEqualTo("RETURN");
        assertThat(inbound.get("LINK_ID")).isEqualTo(inboundNo);
        assertThat(String.valueOf(inbound.get("CONTENT")))
                .contains(inboundNo).contains("已审核").contains("实际入库 0 件");

        // 审核退货单（写负向应收）→ 审核结果通知（linkId = 退货单号）。
        // 金额口径与实际入库一致：0 件未收货 → 回库 0 → 冲减应收 0 元
        ApiResponse<Map<String, Object>> audited = pcReturn.auditReturnOrder(
                new SalesReturnController.AuditRequest(applyNo, ""));
        assertThat(audited.data().get("status")).isEqualTo("APPROVED");
        Map<String, Object> auditMsg = notification("退货单已审核");
        assertThat(auditMsg.get("EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(auditMsg.get("NOTIFY_TYPE")).isEqualTo("RETURN");
        assertThat(auditMsg.get("LINK_ID")).isEqualTo(applyNo);
        assertThat(String.valueOf(auditMsg.get("CONTENT")))
                .contains(applyNo).contains("冲减应收 0 元");

        // 入库单已审核后再回调：幂等跳过，不重复通知
        pcReturn.auditFromWms(inboundNo, taskId, "仓管");
        assertThat(count("sales_app_notification")).isEqualTo(2);
    }

    // ========================================================================
    //  事务正确性：主业务回滚 → 消息一条不留
    // ========================================================================

    @Test
    void businessRollbackLeavesNoNotification() {
        jdbc.update("INSERT INTO cust_apply(apply_id,apply_no,customer_name,contact_name,mobile,"
                + "detail_address,applicant_employee_id,applicant_salesman_code,applicant_salesman_name,"
                + "status) VALUES('CA3','CAPP3','新店测试','张老板','13800001111','浦东新区世纪大道 88 号',"
                + "'E1','S001','张三','PENDING')");
        loginAdmin();
        // 审核成功已注册 afterCommit 通知，但主事务后续失败整体回滚 → 不通知、建档也回滚
        assertThatThrownBy(() -> transactions.executeWithoutResult(status -> {
            admin.applyAudit("CA3", Map.of("priceGroupCode", "PG01"));
            throw new IllegalStateException("后续步骤失败，整体回滚");
        })).isInstanceOf(IllegalStateException.class);
        assertThat(string("SELECT status FROM cust_apply WHERE apply_id='CA3'")).isEqualTo("PENDING");
        assertThat(count("sales_app_notification")).isZero();

        // 交账确认失败（应收结算锁被抢占）：前面已核销的收款全部回滚，消息同样一条不留
        loginSalesman();
        String r1 = createCashReceipt("ROLLBACK-NOTIFY-1", "AR1", "60");
        String r2 = createCashReceipt("ROLLBACK-NOTIFY-2", "AR2", "40");
        String handoverNo = handoverNo("ROLLBACK-NOTIFY", "100", r1, r2);
        jdbc.update("UPDATE fin_ar SET settling_receipt_no='SK-OTHER' WHERE ar_no='AR2'");
        asErp();
        assertThatThrownBy(() -> transactions.executeWithoutResult(status ->
                financeController.confirm(Map.of("handoverNo", handoverNo))))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("结算锁不属于当前收款单");
        // 主业务整体回滚：收款核销/交账状态全回退，通知一条不留
        assertThat(string("SELECT status FROM sales_handover WHERE handover_no='" + handoverNo + "'"))
                .isEqualTo("PENDING_CONFIRM");
        assertThat(jdbc.queryForObject("SELECT received_amount FROM fin_ar WHERE ar_no='AR1'",
                BigDecimal.class)).isEqualByComparingTo("0");
        assertThat(count("sales_app_notification")).isZero();
    }

    // ========================================================================
    //  工具
    // ========================================================================

    private void seedPlan(String planId, String salesmanCode, String salesmanName) {
        jdbc.update("INSERT INTO sales_visit_plan(plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES(?,?,?,CAST(? AS DATE),'ADMIN','总部巡店','E1')",
                planId, salesmanCode, salesmanName, LocalDate.now().toString());
        jdbc.update("INSERT INTO sales_visit_plan_item(item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark) VALUES "
                + "(?,?,'C1','客户一',1,'09:00','PENDING','ADMIN',''),"
                + "(?,?,'C2','客户二',2,'14:00','PENDING','ADMIN','')",
                planId + "-I1", planId, planId + "-I2", planId);
    }

    private String createCashReceipt(String requestId, String arNo, String amount) {
        return String.valueOf(receiptController.create(request(requestId, "FA-C", amount,
                allocation(arNo, amount))).data().get("receiptId"));
    }

    private String createReceipt(String requestId, String accountId, String amount,
                                 Map<String, Object> allocation) {
        return String.valueOf(receiptController.create(
                request(requestId, accountId, amount, allocation)).data().get("receiptNo"));
    }

    private String handoverNo(String requestId, String actualAmount, String... receiptIds) {
        loginSalesman();
        Map<String, Object> request = new LinkedHashMap<>();
        request.put("clientRequestId", requestId);
        request.put("receiptIds", List.of(receiptIds));
        request.put("actualAmount", actualAmount);
        request.put("remark", "现金已清点");
        return String.valueOf(handoverController.create(request).data().get("handoverNo"));
    }

    private static Map<String, Object> request(String requestId, String accountId, String amount,
                                               Map<String, Object> allocation) {
        Map<String, Object> request = new LinkedHashMap<>();
        request.put("clientRequestId", requestId);
        request.put("customerCode", "C1");
        request.put("fundAccountId", accountId);
        request.put("amount", amount);
        request.put("allocations", new ArrayList<>(List.of(allocation)));
        request.put("proofs", "FA-W".equals(accountId)
                ? List.of(Map.of("objectKey", OBJECT_KEY, "url", PROOF_URL)) : List.of());
        request.put("remark", "门店现场收款");
        return request;
    }

    private static Map<String, Object> allocation(String arNo, String amount) {
        return Map.of("arNo", arNo, "amount", amount);
    }

    private static Map<String, Object> item(String goodsCode, int qty, int unitLevel, String sourceDetailId) {
        Map<String, Object> item = new HashMap<>();
        item.put("goodsCode", goodsCode);
        item.put("unitLevel", unitLevel);
        item.put("qty", qty);
        item.put("sourceDetailId", sourceDetailId);
        return item;
    }

    private static Map<String, Object> byBill(String requestId, String sourceOutboundNo,
                                              List<Map<String, Object>> items) {
        Map<String, Object> request = new HashMap<>();
        request.put("clientRequestId", requestId);
        request.put("returnMode", "BY_BILL");
        request.put("customerCode", "C1");
        request.put("sourceOutboundNo", sourceOutboundNo);
        request.put("returnReason", "质量原因");
        request.put("items", new ArrayList<>(items));
        return request;
    }

    private void loginSalesman() {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private void loginAdmin() {
        CurrentUser.set(CurrentUser.of("U9", "admin", "管理员", "E1",
                Set.of("SYS_ADMIN"), "SYS_ADMIN", "ERP", "W1"));
    }

    /** 非超管 + SALESMAN=SELF 数据范围：SELF 解析到 employeeId 对应档案。 */
    private void loginRestricted(String employeeId) {
        CurrentUser.set(CurrentUser.of("U7", "auditor", "审核员", employeeId,
                Set.of("AUDITOR"), "AUDITOR", "ERP", null));
    }

    private static void asErp() {
        CurrentUser.set(CurrentUser.of("U9", "finance", "财务", null,
                Set.of("FINANCE"), "FINANCE", "ERP", null));
    }

    /** 断言标题唯一的一条消息存在，返回整行（H2 大写 key）。 */
    private Map<String, Object> notification(String title) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM sales_app_notification WHERE title = ?", title);
        assertThat(rows).as("通知标题「%s」应恰好一条", title).hasSize(1);
        return rows.get(0);
    }

    private void seed() {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL'),"
                + "('E7','S009','王五','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        jdbc.update("UPDATE base_price_group SET enabled=TRUE WHERE price_group_code='PG01'");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,"
                + "salesman,salesman_code,status,price_group_code) "
                + "VALUES('C1','C1','客户一','联系人一','张三','S001','NORMAL','PG01'),"
                + "('C2','C2','客户二','联系人二','李四','S002','NORMAL','PG01')");

        // 数据范围：AUDITOR 角色配 SALESMAN=SELF（非超管路径的真实范围约束）
        jdbc.update("INSERT INTO sys_role_runtime(role_id,role_code,role_name,status) "
                + "VALUES('R-AUD','AUDITOR','审核员','NORMAL')");
        jdbc.update("INSERT INTO sys_user_role_rel(id,user_id,role_id) VALUES('UR-AUD','U7','R-AUD')");
        jdbc.update("INSERT INTO sys_role_data_scope(id,role_id,scope_type,scope_value) "
                + "VALUES('DS-AUD','R-AUD','SALESMAN','SELF')");

        receiptSource("R1", "OB1");
        receiptSource("R2", "OB2");
        receiptSource("R3", "OB3");
        receiptSource("R4", "OB4");
        ar("AR1", "R1", "张三", "S001", "200");
        ar("AR2", "R2", "张三", "S001", "100");
        ar("AR4", "R4", "张三", "S001", "80");
        jdbc.update("INSERT INTO fin_customer_account(customer_code,customer_name,ar_balance,advance_balance) "
                + "VALUES('C1','客户一',380,0)");
        jdbc.update("INSERT INTO fin_customer_account_flow(flow_id,customer_code,customer_name,account_type,"
                + "biz_type,increase_amount,decrease_amount,balance_after,post_date,occurred_at,"
                + "reverse_status,biz_key) VALUES('CAF-OPENING','C1','客户一','AR','AR_OPENING',380,0,380,"
                + "'2026-10-01','2026-10-01 09:00:00','NORMAL','OPENING:C1')");
        fundAccount("FA-W", "W01", "公司微信", "WECHAT", true);
        fundAccount("FA-C", "C01", "业务现金", "CASH", false);
        jdbc.update("INSERT INTO sales_app_employee_fund_account(binding_id,employee_id,fund_account_id,status) "
                + "VALUES('B1','E1','FA-W','NORMAL'),('B2','E1','FA-C','NORMAL')");

        String units1 = "[{\"unitName\":\"瓶\",\"convertQty\":1,\"standardPrice\":2,\"enabled\":true,\"isSaleUnit\":true},"
                + "{\"unitName\":\"箱\",\"convertQty\":24,\"standardPrice\":36,\"enabled\":true,\"isSaleUnit\":true}]";
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,can_sale,"
                + "status,unit_config,tax_rate) VALUES('G1','G1','饮用水','瓶',2,TRUE,'NORMAL',?,'13%')", units1);
        jdbc.update("INSERT INTO base_price_group_item(id,goods_code,price_group_code,unit_level,price,is_active) "
                + "VALUES('PGI1','G1','PG01',2,30,TRUE)");
        jdbc.update("INSERT INTO base_customer_price_adjust(adjust_id,adjust_no,customer_code,customer_name,"
                + "bill_date,effective_mode,status) VALUES('PA1','PA1','C1','客户一',CURRENT_DATE,"
                + "'IMMEDIATE','APPROVED')");
        jdbc.update("INSERT INTO base_customer_price_item(id,customer_code,goods_code,unit_level,price,adjust_no,"
                + "is_active) VALUES('CPI1','C1','G1',1,1.80,'PA1',TRUE)");

        LocalDate today = LocalDate.now();
        outbound("OB1", "OB1", "客户一", "张三", "S001", today, List.of(
                line("L1", "G1", "饮用水", "箱", 2, 30, "瓶", 48, "B1", today.minusDays(3))));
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

    private void receiptSource(String receiptNo, String outboundNo) {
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

    private void outbound(String id, String outboundNo, String customer, String salesman, String salesmanCode,
                          LocalDate billDate, List<Map<String, Object>> lines) {
        BigDecimal totalQty = lines.stream().map(l -> (BigDecimal) l.get("qty")).reduce(BigDecimal.ZERO, BigDecimal::add);
        BigDecimal totalAmount = lines.stream().map(l -> (BigDecimal) l.get("amount")).reduce(BigDecimal.ZERO, BigDecimal::add);
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,bill_date,"
                + "qty,amount,status,delivery_type,salesman,salesman_code) VALUES(?,?,?,?,?,?,?,?,'APPROVED',"
                + "'DELIVERY',?,?)", id, outboundNo, "SO-" + outboundNo, customer, "华东仓", Date.valueOf(billDate),
                totalQty, totalAmount, salesman, salesmanCode);
        for (Map<String, Object> line : lines) {
            jdbc.update("INSERT INTO sales_outbound_detail(detail_id,outbound_id,goods_code,goods_name,warehouse,"
                    + "unit_name,qty,price,amount,small_unit_name,small_unit_qty,batch_no,production_date) "
                    + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    line.get("detailId"), id, line.get("goodsCode"), line.get("goodsName"), "华东仓",
                    line.get("unitName"), line.get("qty"), line.get("price"), line.get("amount"),
                    line.get("smallUnitName"), line.get("smallUnitQty"), line.get("batchNo"),
                    line.get("productionDate"));
        }
    }

    private static Map<String, Object> line(String detailId, String goodsCode, String goodsName, String unitName,
                                            int qty, int price, String smallUnitName, Integer smallUnitQty,
                                            String batchNo, LocalDate productionDate) {
        Map<String, Object> line = new HashMap<>();
        line.put("detailId", detailId);
        line.put("goodsCode", goodsCode);
        line.put("goodsName", goodsName);
        line.put("unitName", unitName);
        line.put("qty", new BigDecimal(qty));
        line.put("price", new BigDecimal(price));
        line.put("amount", new BigDecimal(qty * price));
        line.put("smallUnitName", smallUnitName);
        line.put("smallUnitQty", smallUnitQty == null ? null : new BigDecimal(smallUnitQty));
        line.put("batchNo", batchNo);
        line.put("productionDate", productionDate);
        return line;
    }

    private String string(String sql) {
        return jdbc.queryForObject(sql, String.class);
    }

    private long count(String table) {
        Long c = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return c == null ? 0 : c;
    }
}
