package com.erp.sales.app;

import com.erp.base.entity.BaseCustomer;
import com.erp.base.service.BaseCustomerCommandService;
import com.erp.base.service.BaseCustomerService;
import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.admin.SalesVisitAdminService;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;

/** 档案变更申请（屏7/8）：白名单拒绝夹带、单 PENDING、本人撤回、hash 防陈旧覆盖、真实 diff。 */
class SalesAppCustomerChangeTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesAppContext context;
    private SalesAppCustomerService customers;
    private SalesAppCustomerChangeController appController;
    private SalesVisitAdminService admin;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:app_cust_change_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seed();
        loginSalesman();
        context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        customers = new SalesAppCustomerService(jdbc, context, dataScope, mock(FieldMasker.class));
        IdempotencyService idempotency = new IdempotencyService(jdbc, new ObjectMapper(),
                new DataSourceTransactionManager(dataSource));
        appController = new SalesAppCustomerChangeController(
                new SalesAppCustomerChangeService(jdbc, context, customers), idempotency);
        admin = new SalesVisitAdminService(jdbc, dataScope,
                new BaseCustomerCommandService(FakeCustomerService.build(jdbc), jdbc),
                new com.erp.base.CustomerImportSupport(jdbc),
                new SalesAppCustomerChangeService(jdbc, context, customers),
                new SalesAppNotificationService(jdbc, mock(com.erp.tms.service.GetuiPushClient.class)));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void submitAcceptsWhitelistOnlyAndRejectsSneakedFields() {
        Map<String, Object> body = change("APP-CHG-1", "C1");
        body.put("contactName", "陈老板");
        body.put("mobile", "13900002222");
        body.put("longitude", "121.5");
        body.put("latitude", "31.2");
        body.put("storePhotoUrl", "http://oss/x/new.jpg");
        body.put("storePhotoObjectKey", "SALES_APP/S001/CUSTOMER/new.jpg");
        body.put("reason", "门店联系人换人了");
        ApiResponse<Map<String, Object>> first = appController.submit(body);
        assertThat(first.data()).containsEntry("status", "PENDING");
        String applyId = String.valueOf(first.data().get("applyId"));
        Map<String, Object> row = jdbc.queryForMap(
                "SELECT * FROM base_customer_change_apply WHERE apply_id = ?", applyId);
        assertThat(String.valueOf(row.get("PAYLOAD_JSON"))).contains("陈老板").doesNotContain("客户一");
        assertThat(String.valueOf(row.get("BEFORE_JSON"))).contains("张老板");

        ApiResponse<Map<String, Object>> replay = appController.submit(body);
        assertThat(replay.data().get("applyId")).isEqualTo(applyId);
        assertThat(count("base_customer_change_apply")).isEqualTo(1);

        Map<String, Object> sneaked = change("APP-CHG-2", "C1");
        sneaked.put("customerName", "改名");
        assertThatThrownBy(() -> appController.submit(sneaked))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("档案变更申请不允许修改字段：customerName");
        Map<String, Object> sneaked2 = change("APP-CHG-3", "C1");
        sneaked2.put("priceGroupCode", "PG02");
        assertThatThrownBy(() -> appController.submit(sneaked2))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("priceGroupCode");
        // 夹带被拒 → 不落库不缓存
        assertThat(count("base_customer_change_apply")).isEqualTo(1);
        assertThat(count("sys_idempotency")).isEqualTo(1);
    }

    @Test
    void onlyOnePendingPerCustomerAndCancelIsMineOnly() {
        ApiResponse<Map<String, Object>> first = appController.submit(change("APP-P1", "C1"));
        assertThat(first.code()).isEqualTo("0");
        assertThatThrownBy(() -> appController.submit(change("APP-P2", "C1")))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("已有待审核的变更申请");

        // 本人撤回 PENDING → CANCELLED；撤后可再提新申请
        String applyId = String.valueOf(first.data().get("applyId"));
        assertThat(appController.cancel(Map.of("applyId", applyId)).data())
                .containsEntry("status", "CANCELLED");
        assertThat(jdbc.queryForObject("SELECT status FROM base_customer_change_apply "
                + "WHERE apply_id = ?", String.class, applyId)).isEqualTo("CANCELLED");

        // 李四不能撤张三的申请
        ApiResponse<Map<String, Object>> second = appController.submit(change("APP-P3", "C1"));
        CurrentUser.set(CurrentUser.of("U2", "sales2", "李四", "E2",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        assertThatThrownBy(() -> appController.cancel(
                Map.of("applyId", String.valueOf(second.data().get("applyId")))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不可撤回");
    }

    @Test
    void myDetailShowsRealBeforeAfterDiffAndSummary() {
        Map<String, Object> body = change("APP-D1", "C1");
        body.put("contactName", "王老板");
        body.put("addresses", List.of(Map.of(
                "addressName", "新库房", "contactName", "王老板", "contactMobile", "13900003333",
                "province", "上海市", "city", "上海市", "district", "徐汇区",
                "detailAddress", "徐汇区漕溪北路 1 号", "isDefault", true)));
        ApiResponse<Map<String, Object>> submitted = appController.submit(body);
        String applyId = String.valueOf(submitted.data().get("applyId"));
        Map<String, Object> detail = appController.detail(Map.of("applyId", applyId)).data();
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> diff = (List<Map<String, Object>>) detail.get("diff");
        assertThat(diff).extracting(m -> m.get("field"))
                .contains("联系人", "收货地址");
        for (Map<String, Object> d : diff) {
            assertThat((String) d.get("field")).isIn("联系人", "收货地址");
            if ("联系人".equals(d.get("field"))) {
                assertThat(d).containsEntry("before", "张老板").containsEntry("after", "王老板");
            }
        }
        assertThat(detail).containsEntry("status", "PENDING");

        ApiResponse<PageResult<Map<String, Object>>> page = appController.page(
                new PageRequest(1, 10, null, null, Map.of("status", "ALL")));
        assertThat(page.data().total()).isEqualTo(1);
        assertThat(String.valueOf(((Map<?, ?>) page.data().records().get(0)).get("summary")))
                .contains("联系人");
    }

    @Test
    void contactOnlyChangeDoesNotInventAddressDiff() {
        Map<String, Object> body = change("APP-D0", "C1");
        body.put("contactName", "王老板");
        String applyId = String.valueOf(appController.submit(body).data().get("applyId"));

        Map<String, Object> detail = appController.detail(Map.of("applyId", applyId)).data();
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> diff = (List<Map<String, Object>>) detail.get("diff");
        assertThat(diff).extracting(m -> m.get("field")).containsExactly("联系人");

        ApiResponse<PageResult<Map<String, Object>>> page = appController.page(
                new PageRequest(1, 10, null, null, Map.of("status", "ALL")));
        assertThat(((Map<?, ?>) page.data().records().get(0)).get("summary"))
                .isEqualTo("联系人变更");
    }

    @Test
    void pcApproveAppliesWritebackAtomicallyAndHashMismatchBlocksStaleApproval() {
        // 纯联系人/电话变更（不带地址 → 地址保持不动）
        Map<String, Object> body = change("APP-A1", "C1");
        body.put("contactName", "陈老板");
        body.put("mobile", "13911112222");
        ApiResponse<Map<String, Object>> submitted = appController.submit(body);
        String applyId = String.valueOf(submitted.data().get("applyId"));
        loginAdmin();

        Map<String, Object> approved = admin.changeApprove(applyId);
        assertThat(approved).containsEntry("status", "APPROVED")
                .containsEntry("alreadyAudited", false);
        // 回写真实生效（FakeCustomerService 落真实 H2 行），未提交字段不动
        Map<String, Object> customer = jdbc.queryForMap(
                "SELECT * FROM base_customer WHERE customer_code = 'C1'");
        assertThat(customer.get("CONTACT_NAME")).isEqualTo("陈老板");
        assertThat(customer.get("MOBILE")).isEqualTo("13911112222");
        assertThat(customer.get("SALESMAN_CODE")).isEqualTo("S001"); // 归属不被变更申请触碰
        Map<String, Object> row = jdbc.queryForMap(
                "SELECT * FROM base_customer_change_apply WHERE apply_id = ?", applyId);
        assertThat(row.get("STATUS")).isEqualTo("APPROVED");
        assertThat(String.valueOf(row.get("AFTER_JSON"))).contains("陈老板").contains("13911112222");
        assertThat(count("base_customer_address")).isEqualTo(1); // 无地址变更 → 原地址不动

        // 重复审核返回首次结果
        assertThat(admin.changeApprove(applyId)).containsEntry("alreadyAudited", true);

        // hash 防陈旧覆盖：PC 直接改了客户，旧申请再审核必须失败且不动数据
        //（提交是业务员端动作，C2 归属李四，夹具需以李四身份提新申请，审核再切回管理员）
        CurrentUser.set(CurrentUser.of("U2", "sales2", "李四", "E2",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        ApiResponse<Map<String, Object>> stale = appController.submit(change("APP-A2", "C2"));
        String staleId = String.valueOf(stale.data().get("applyId"));
        jdbc.update("UPDATE base_customer SET contact_name = '被PC修改' WHERE customer_code = 'C2'");
        loginAdmin();
        assertThatThrownBy(() -> admin.changeApprove(staleId))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("客户档案已被修改");
        assertThat(jdbc.queryForObject("SELECT status FROM base_customer_change_apply "
                + "WHERE apply_id = ?", String.class, staleId)).isEqualTo("PENDING");
        assertThat(jdbc.queryForObject("SELECT contact_name FROM base_customer WHERE customer_code = 'C2'",
                String.class)).isEqualTo("被PC修改");
    }

    @Test
    void pcApproveAppliesAddressesReplacingWholeListAndRejectRequiresReason() {
        Map<String, Object> body = change("APP-A3", "C1");
        body.put("addresses", List.of(
                Map.of("addressName", "总店", "detailAddress", "黄浦区南京东路 100 号", "isDefault", true),
                Map.of("addressName", "分店", "detailAddress", "静安区南京西路 200 号", "isDefault", false)));
        ApiResponse<Map<String, Object>> submitted = appController.submit(body);
        String applyId = String.valueOf(submitted.data().get("applyId"));
        loginAdmin();

        Map<String, Object> rejected = new HashMap<>();
        rejected.put("applyId", applyId);
        rejected.put("reason", "");
        assertThatThrownBy(() -> admin.changeReject(applyId, rejected))
                .isInstanceOf(IllegalArgumentException.class).hasMessage("驳回原因必填");

        assertThat(admin.changeApprove(applyId)).containsEntry("status", "APPROVED");
        List<Map<String, Object>> addrs = jdbc.queryForList(
                "SELECT * FROM base_customer_address WHERE customer_code = 'C1' AND status = 'NORMAL' "
                        + "ORDER BY sort_order");
        assertThat(addrs).hasSize(2);
        assertThat(String.valueOf(addrs.get(0).get("DETAIL_ADDRESS"))).isEqualTo("黄浦区南京东路 100 号");
        assertThat(String.valueOf(addrs.get(0).get("IS_DEFAULT"))).isEqualTo("1");
        assertThat(String.valueOf(addrs.get(1).get("DETAIL_ADDRESS"))).isEqualTo("静安区南京西路 200 号");
    }

    @Test
    void pcRejectLocksApplyAndAppStillShowsReason() {
        ApiResponse<Map<String, Object>> submitted = appController.submit(change("APP-R1", "C1"));
        String applyId = String.valueOf(submitted.data().get("applyId"));
        loginAdmin();
        assertThat(admin.changeReject(applyId, Map.of("applyId", applyId, "reason", "定位偏差太大")))
                .containsEntry("status", "REJECTED");
        assertThatThrownBy(() -> admin.changeApprove(applyId))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已驳回");
        loginSalesman();
        Map<String, Object> detail = appController.detail(Map.of("applyId", applyId)).data();
        assertThat(detail).containsEntry("status", "REJECTED")
                .containsEntry("auditReason", "定位偏差太大");
    }

    // ========================================================================

    private Map<String, Object> change(String requestId, String customerCode) {
        Map<String, Object> body = new HashMap<>();
        body.put("clientRequestId", requestId);
        body.put("customerCode", customerCode);
        body.put("contactName", "张老板"); // 与种子一致，单测不夹带其他字段
        return body;
    }

    private void loginSalesman() {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
    }

    private void loginAdmin() {
        CurrentUser.set(CurrentUser.of("U9", "admin", "管理员", "E1",
                Set.of("SYS_ADMIN"), "SYS_ADMIN", "ERP", "W1"));
    }

    private void seed() {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL')");
        jdbc.update("UPDATE base_price_group SET enabled=TRUE WHERE price_group_code='PG01'");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,"
                + "mobile,salesman,salesman_code,status,price_group_code) "
                + "VALUES('C1','C1','客户一','张老板','13800112233','张三','S001','NORMAL','PG01'),"
                + "('C2','C2','客户二','李老板','13800112234','李四','S002','NORMAL','PG01')");
        jdbc.update("INSERT INTO base_customer_address(address_id,customer_code,address_name,"
                + "detail_address,is_default,sort_order,status) "
                + "VALUES('A1','C1','老库房','浦东新区祖冲之路 1 号',1,1,'NORMAL')");
    }

    private long count(String table) {
        Long c = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return c == null ? 0 : c;
    }
}
