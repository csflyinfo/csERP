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

import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;

/** 拓店申请（A2）：APP 提交幂等 + 本人隔离 + PC 原子审核建档（重复审核不重复建档）。 */
class SalesAppCustomerApplyTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesAppContext context;
    private SalesAppCustomerService customers;
    private SalesAppCustomerApplyController appController;
    private SalesVisitAdminService admin;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:app_cust_apply_" + DB_SEQ.incrementAndGet()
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
        appController = new SalesAppCustomerApplyController(
                new SalesAppCustomerApplyService(jdbc, context), idempotency);
        BaseCustomerService customerService = FakeCustomerService.build(jdbc);
        admin = new SalesVisitAdminService(jdbc, dataScope,
                new BaseCustomerCommandService(customerService, jdbc),
                new com.erp.base.CustomerImportSupport(jdbc),
                new SalesAppCustomerChangeService(jdbc, context, customers),
                new SalesAppNotificationService(jdbc, mock(com.erp.tms.service.GetuiPushClient.class)));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void submitPersistsServerIdentityAndReplaysIdempotently() {
        Map<String, Object> request = apply("APP-APPLY-1");
        request.put("salesman", "李四");
        request.put("salesmanCode", "S002");
        request.put("employeeId", "E9");
        ApiResponse<Map<String, Object>> first = appController.submit(request);
        assertThat(first.code()).isEqualTo("0");
        assertThat(first.data()).containsEntry("status", "PENDING")
                .containsEntry("customerName", "新店测试");
        String applyId = String.valueOf(first.data().get("applyId"));
        String applyNo = String.valueOf(first.data().get("applyNo"));
        assertThat(applyNo).startsWith("CAPP").hasSize(16);
        Map<String, Object> row = jdbc.queryForMap(
                "SELECT * FROM cust_apply WHERE apply_id = ?", applyId);
        // 身份只取 JWT，请求体夹带一律不生效
        assertThat(row.get("APPLICANT_EMPLOYEE_ID")).isEqualTo("E1");
        assertThat(row.get("APPLICANT_SALESMAN_CODE")).isEqualTo("S001");
        assertThat(row.get("APPLICANT_SALESMAN_NAME")).isEqualTo("张三");

        ApiResponse<Map<String, Object>> replay = appController.submit(request);
        assertThat(replay.data().get("applyId")).isEqualTo(applyId);
        assertThat(count("cust_apply")).isEqualTo(1);
        assertThat(count("sys_idempotency")).isEqualTo(1);

        Map<String, Object> conflict = apply("APP-APPLY-1");
        conflict.put("customerName", "换了个名字");
        assertThatThrownBy(() -> appController.submit(conflict))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请求内容不一致");
        assertThat(count("cust_apply")).isEqualTo(1);
    }

    @Test
    void rejectsMissingRequiredsBadCoordinatesAndForeignPhotoObjectKey() {
        Map<String, Object> empty = apply("APP-EMPTY");
        empty.remove("customerName");
        assertThatThrownBy(() -> appController.submit(empty))
                .isInstanceOf(IllegalArgumentException.class).hasMessage("门店名称不能为空");

        Map<String, Object> badGps = apply("APP-GPS");
        badGps.put("longitude", "999");
        assertThatThrownBy(() -> appController.submit(badGps))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("经度超出合法范围");

        Map<String, Object> halfPhoto = apply("APP-PHOTO1");
        halfPhoto.remove("storePhotoObjectKey"); // 夹具修正：apply() 默认双键齐全，此用例只给 URL → 缺 objectKey
        halfPhoto.put("storePhotoUrl", "http://x/a.jpg");
        assertThatThrownBy(() -> appController.submit(halfPhoto))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("门店照片信息不完整");

        Map<String, Object> foreignPhoto = apply("APP-PHOTO2");
        foreignPhoto.put("storePhotoUrl", "http://x/a.jpg");
        foreignPhoto.put("storePhotoObjectKey", "SALES_APP/S002/CUSTOMER/x.jpg");
        assertThatThrownBy(() -> appController.submit(foreignPhoto))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("门店照片不属于当前人员");

        assertThat(count("cust_apply")).isZero();
        assertThat(count("sys_idempotency")).isZero(); // 失败不缓存幂等，重试可继续
    }

    @Test
    void myPageAndDetailAreIsolatedPerSalesmanAndFilterByStatus() {
        appController.submit(apply("APP-MINE-1"));
        ApiResponse<PageResult<Map<String, Object>>> page = appController.page(
                new PageRequest(1, 10, null, null, Map.of("status", "ALL")));
        assertThat(page.data().total()).isEqualTo(1);

        CurrentUser.set(CurrentUser.of("U2", "sales2", "李四", "E2",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        ApiResponse<PageResult<Map<String, Object>>> otherPage = appController.page(
                new PageRequest(1, 10, null, null, Map.of("status", "ALL")));
        assertThat(otherPage.data().total()).isZero();
        assertThatThrownBy(() -> appController.detail(Map.of("applyId", "CA0000000000XX")))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("申请不存在或不属于当前业务员");
        CurrentUser.clear();
        loginSalesman();
    }

    @Test
    void pcAuditCreatesCustomerWithKCodeAndRejectRequiresReason() {
        ApiResponse<Map<String, Object>> submitted = appController.submit(apply("APP-PC-1"));
        String applyId = String.valueOf(submitted.data().get("applyId"));
        loginAdmin();

        Map<String, Object> rejectBody = new HashMap<>();
        rejectBody.put("applyId", applyId);
        rejectBody.put("reason", "");
        assertThatThrownBy(() -> admin.applyReject(applyId, rejectBody))
                .isInstanceOf(IllegalArgumentException.class).hasMessage("驳回原因必填");

        Map<String, Object> auditBody = new HashMap<>();
        auditBody.put("applyId", applyId);
        auditBody.put("priceGroupCode", "PG01");
        auditBody.put("creditLimit", "5000");
        Map<String, Object> audited = admin.applyAudit(applyId, auditBody);
        assertThat(audited).containsEntry("status", "APPROVED")
                .containsEntry("alreadyAudited", false);
        String customerCode = String.valueOf(audited.get("createdCustomerCode"));
        assertThat(customerCode).matches("K\\d{6}");

        // 同事务建档：客户主档 + 默认地址（经营地址落库）
        Map<String, Object> customer = jdbc.queryForMap(
                "SELECT * FROM base_customer WHERE customer_code = ?", customerCode);
        assertThat(customer.get("CUSTOMER_NAME")).isEqualTo("新店测试");
        assertThat(customer.get("CONTACT_NAME")).isEqualTo("张老板");
        assertThat(customer.get("MOBILE")).isEqualTo("13800001111");
        assertThat(customer.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(customer.get("SALESMAN")).isEqualTo("张三");
        assertThat(customer.get("STATUS")).isEqualTo("NORMAL");
        assertThat(String.valueOf(customer.get("PRICE_GROUP_CODE"))).isEqualTo("PG01");
        assertThat(String.valueOf(customer.get("CREDIT_LIMIT"))).isEqualTo("5000.00");
        List<Map<String, Object>> addrs = jdbc.queryForList(
                "SELECT * FROM base_customer_address WHERE customer_code = ?", customerCode);
        assertThat(addrs).hasSize(1);
        assertThat(String.valueOf(addrs.get(0).get("DETAIL_ADDRESS"))).isEqualTo("浦东新区世纪大道 88 号");
        assertThat(String.valueOf(addrs.get(0).get("PROVINCE"))).isEqualTo("上海市");

        // 重复审核返回首次结果，不重复建档
        Map<String, Object> again = admin.applyAudit(applyId, auditBody);
        assertThat(again).containsEntry("alreadyAudited", true)
                .containsEntry("createdCustomerCode", customerCode);
        assertThat(count("base_customer")).isEqualTo(3); // 种子 C1/C2 + 新建档，只多一个

        // APP 侧能看到审核结果与建档编码
        loginSalesman();
        Map<String, Object> detail = appController.detail(Map.of("applyId", applyId)).data();
        assertThat(detail).containsEntry("status", "APPROVED")
                .containsEntry("createdCustomerCode", customerCode);
    }

    @Test
    void pcRejectPersistsReasonVisibleInApp() {
        ApiResponse<Map<String, Object>> submitted = appController.submit(apply("APP-REJ-1"));
        String applyId = String.valueOf(submitted.data().get("applyId"));
        loginAdmin();
        Map<String, Object> rejectBody = new HashMap<>();
        rejectBody.put("applyId", applyId);
        rejectBody.put("reason", "经营地址与营业执照不一致");
        assertThat(admin.applyReject(applyId, rejectBody)).containsEntry("status", "REJECTED");
        assertThatThrownBy(() -> admin.applyAudit(applyId, Map.of("priceGroupCode", "PG01")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已被驳回");
        loginSalesman();
        Map<String, Object> detail = appController.detail(Map.of("applyId", applyId)).data();
        assertThat(detail).containsEntry("status", "REJECTED")
                .containsEntry("rejectReason", "经营地址与营业执照不一致");
    }

    // ========================================================================

    private Map<String, Object> apply(String requestId) {
        Map<String, Object> body = new HashMap<>();
        body.put("clientRequestId", requestId);
        body.put("customerName", "新店测试");
        body.put("contactName", "张老板");
        body.put("mobile", "13800001111");
        body.put("province", "上海市");
        body.put("city", "上海市");
        body.put("district", "浦东新区");
        body.put("detailAddress", "浦东新区世纪大道 88 号");
        body.put("channelType", "便利店");
        body.put("estimatedLevel", "A");
        body.put("longitude", "121.4737");
        body.put("latitude", "31.2304");
        body.put("storePhotoUrl", "http://oss/x/store.jpg");
        body.put("storePhotoObjectKey", "SALES_APP/S001/CUSTOMER/store.jpg");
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
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,"
                + "salesman_code,status,price_group_code) VALUES('C1','C1','客户一','张三','S001',"
                + "'NORMAL','PG01'),('C2','C2','客户二','李四','S002','NORMAL','PG01')");
    }

    private long count(String table) {
        Long c = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return c == null ? 0 : c;
    }
}
