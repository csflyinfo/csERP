package com.erp.sales.app;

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

import java.math.BigDecimal;
import java.sql.Date;
import java.time.LocalDate;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;

/** 拜访签到/离店/记录（屏33/34/35/36）：有效拜访口径、单据引用真实校验、照片必拍参数。 */
class SalesVisitRecordTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private SalesVisitRecordController controller;
    private SalesVisitAdminService admin;
    private SalesVisitPlanService plans;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:app_visit_rec_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seed();
        loginSalesman();
        SalesAppContext context = new SalesAppContext(jdbc);
        SalesAppCustomerService customers = new SalesAppCustomerService(
                jdbc, context, new DataScopeService(jdbc), mock(FieldMasker.class));
        plans = new SalesVisitPlanService(jdbc, context, customers);
        SalesVisitRecordService records = new SalesVisitRecordService(jdbc, context, customers, plans);
        IdempotencyService idempotency = new IdempotencyService(jdbc, new ObjectMapper(),
                new DataSourceTransactionManager(dataSource));
        controller = new SalesVisitRecordController(records, idempotency);
        admin = new SalesVisitAdminService(jdbc, new DataScopeService(jdbc), null, null, null,
                new SalesAppNotificationService(jdbc, mock(com.erp.tms.service.GetuiPushClient.class)));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void checkinCreatesRecordAutoEnsuresPlanItemAndRepeatsReturnFirstResult() {
        Map<String, Object> loc = new HashMap<>();
        loc.put("longitude", "121.4737");
        loc.put("latitude", "31.2304");
        loc.put("accuracy", "12.5");
        loc.put("referenceTime", "2026-10-31 09:00:12");
        Map<String, Object> body = new HashMap<>();
        body.put("clientRequestId", "CHECKIN-1");
        body.put("customerCode", "C1");
        body.put("location", loc);
        ApiResponse<Map<String, Object>> first = controller.checkin(body);
        assertThat(first.data()).containsEntry("status", "VISITING").containsEntry("repeated", false);
        String recordId = String.valueOf(first.data().get("recordId"));

        Map<String, Object> record = jdbc.queryForMap(
                "SELECT * FROM sales_visit_record WHERE record_id = ?", recordId);
        assertThat(record.get("SALESMAN_CODE")).isEqualTo("S001");
        assertThat(record.get("CUSTOMER_CODE")).isEqualTo("C1");
        assertThat(String.valueOf(record.get("CHECKIN_LONGITUDE"))).isEqualTo("121.4737000");
        assertThat(record.get("STATUS")).isEqualTo("VISITING");

        // 无计划签到 → 自动确保当天 SELF 计划与明细，明细置 VISITING 并挂记录
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sales_visit_plan WHERE salesman_code='S001'",
                Integer.class)).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sales_visit_plan_item WHERE customer_code='C1'",
                Integer.class)).isEqualTo(1);
        Map<String, Object> item = jdbc.queryForMap(
                "SELECT * FROM sales_visit_plan_item WHERE customer_code='C1'");
        assertThat(item.get("STATUS")).isEqualTo("VISITING");
        assertThat(String.valueOf(item.get("VISIT_RECORD_ID"))).isEqualTo(recordId);

        // 重复签到（同客户当天已有 VISITING）→ 返回首次结果，不产生第二条记录
        // 注意用新 clientRequestId：同 requestId 走的是幂等重放（也返回首次结果）
        Map<String, Object> repeat = new HashMap<>(body);
        repeat.put("clientRequestId", "CHECKIN-1B");
        ApiResponse<Map<String, Object>> again = controller.checkin(repeat);
        assertThat(again.data()).containsEntry("repeated", true)
                .containsEntry("recordId", recordId);
        assertThat(count("sales_visit_record")).isEqualTo(1);

        // 归属校验：李四不能给张三的客户签到
        CurrentUser.set(CurrentUser.of("U2", "sales2", "李四", "E2",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        Map<String, Object> foreign = new HashMap<>();
        foreign.put("clientRequestId", "CHECKIN-2");
        foreign.put("customerCode", "C1");
        foreign.put("location", loc);
        assertThatThrownBy(() -> controller.checkin(foreign))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");
    }

    @Test
    void checkoutRequiresResultAndRealRefsAndCompletesPlanItem() {
        String recordId = checkin("CHECKIN-2");

        Map<String, Object> empty = checkoutBody("CHECKOUT-1", recordId);
        empty.put("results", List.of());
        assertThatThrownBy(() -> controller.checkout(empty))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请至少选择一个拜访结果");

        Map<String, Object> badType = checkoutBody("CHECKOUT-2", recordId);
        badType.put("results", List.of("SOMETHING"));
        assertThatThrownBy(() -> controller.checkout(badType))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持的拜访结果");

        // 引用单号不属于本人/客户 → 拒绝
        Map<String, Object> wrongRef = checkoutBody("CHECKOUT-3", recordId);
        wrongRef.put("results", List.of("ORDER"));
        wrongRef.put("refs", Map.of("orderNo", "SO-OTHER")); // 属于李四的订单
        assertThatThrownBy(() -> controller.checkout(wrongRef))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不存在或不属于");

        // 结果类型声明 ORDER 但不填单号 → 拒绝
        Map<String, Object> missingRef = checkoutBody("CHECKOUT-4", recordId);
        missingRef.put("results", List.of("ORDER"));
        assertThatThrownBy(() -> controller.checkout(missingRef))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("请填写订单号");

        // 正常完成：ORDER + 沟通 + 照片
        Map<String, Object> ok = checkoutBody("CHECKOUT-5", recordId);
        ok.put("results", List.of("ORDER", "COMMUNICATION"));
        ok.put("refs", Map.of("orderNo", "SO-CHK-1"));
        ok.put("communication", "聊了新品陈列方案");
        ok.put("photos", List.of(Map.of("url", "http://oss/x/v1.jpg",
                "objectKey", "SALES_APP/S001/VISIT/v1.jpg")));
        ApiResponse<Map<String, Object>> done = controller.checkout(ok);
        assertThat(done.data()).containsEntry("status", "COMPLETED")
                .containsEntry("validVisit", true);

        Map<String, Object> record = jdbc.queryForMap(
                "SELECT * FROM sales_visit_record WHERE record_id = ?", recordId);
        assertThat(record.get("STATUS")).isEqualTo("COMPLETED");
        assertThat(String.valueOf(record.get("RESULTS"))).isEqualTo("COMMUNICATION,ORDER");
        assertThat(String.valueOf(record.get("VISIT_RESULT_REF"))).contains("SO-CHK-1");
        assertThat(String.valueOf(record.get("VALID_VISIT"))).isEqualTo("1");
        assertThat(String.valueOf(record.get("LEAVE_LONGITUDE"))).isEqualTo("121.4741000");
        assertThat(String.valueOf(record.get("LEAVE_LATITUDE"))).isEqualTo("31.2305000");
        assertThat(String.valueOf(record.get("LEAVE_ACCURACY"))).isEqualTo("8.50");
        assertThat(record.get("LEAVE_REFERENCE_TIME")).isEqualTo("2026-10-31T10:03:00+08:00");
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sales_visit_photo WHERE record_id = ?",
                Integer.class, recordId)).isEqualTo(1);
        // 计划明细同步完成
        assertThat(jdbc.queryForObject(
                "SELECT status FROM sales_visit_plan_item WHERE visit_record_id = ?",
                String.class, recordId)).isEqualTo("COMPLETED");

        // 重复离店 → 返回首次结果，不再二次生效
        ApiResponse<Map<String, Object>> again = controller.checkout(ok);
        assertThat(again.data()).containsEntry("status", "COMPLETED");
        assertThat(count("sales_visit_record")).isEqualTo(1);
    }

    @Test
    void secondCheckinAfterCompletedRewiresPlanItemToLatestRecord() {
        String firstRecordId = checkin("CHECKIN-REPEAT-1");
        Map<String, Object> firstDone = checkoutBody("CHECKOUT-REPEAT-1", firstRecordId);
        controller.checkout(firstDone);
        String itemId = jdbc.queryForObject(
                "SELECT item_id FROM sales_visit_plan_item WHERE visit_record_id = ?",
                String.class, firstRecordId);

        String secondRecordId = checkin("CHECKIN-REPEAT-2");
        assertThat(secondRecordId).isNotEqualTo(firstRecordId);
        assertThat(count("sales_visit_record")).isEqualTo(2);
        assertThat(count("sales_visit_plan_item")).isEqualTo(1);
        Map<String, Object> item = jdbc.queryForMap(
                "SELECT status, visit_record_id FROM sales_visit_plan_item WHERE item_id = ?", itemId);
        assertThat(item.get("STATUS")).isEqualTo("VISITING");
        assertThat(item.get("VISIT_RECORD_ID")).isEqualTo(secondRecordId);
        assertThat(jdbc.queryForObject(
                "SELECT plan_item_id FROM sales_visit_record WHERE record_id = ?",
                String.class, secondRecordId)).isEqualTo(itemId);

        Map<String, Object> secondDone = checkoutBody("CHECKOUT-REPEAT-2", secondRecordId);
        controller.checkout(secondDone);
        item = jdbc.queryForMap(
                "SELECT status, visit_record_id FROM sales_visit_plan_item WHERE item_id = ?", itemId);
        assertThat(item.get("STATUS")).isEqualTo("COMPLETED");
        assertThat(item.get("VISIT_RECORD_ID")).isEqualTo(secondRecordId);
        assertThat(controller.detail(Map.of("recordId", firstRecordId)).data())
                .containsEntry("recordId", firstRecordId)
                .containsEntry("status", "COMPLETED");
    }

    @Test
    void checkoutRejectsForeignPhotoAndEnforcesPhotoRequiredParam() {
        String recordId = checkin("CHECKIN-3");
        Map<String, Object> foreign = checkoutBody("CHECKOUT-6", recordId);
        foreign.put("results", List.of("COMMUNICATION"));
        foreign.put("photos", List.of(Map.of("url", "http://x/a.jpg",
                "objectKey", "SALES_APP/S002/VISIT/a.jpg")));
        assertThatThrownBy(() -> controller.checkout(foreign))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("拜访照片不属于当前人员");

        // 参数开启必拍：无照片离店被拒，记录保持 VISITING
        // 注意 sys_param_runtime 真实列是 param_key（V144 种子与全库读取一致）
        jdbc.update("UPDATE sys_param_runtime SET param_value='true' "
                + "WHERE param_key='SALES_APP_VISIT_PHOTO_REQUIRED'");
        Map<String, Object> noPhoto = checkoutBody("CHECKOUT-7", recordId);
        noPhoto.put("results", List.of("COMMUNICATION"));
        assertThatThrownBy(() -> controller.checkout(noPhoto))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("门店照片必拍");
        assertThat(jdbc.queryForObject("SELECT status FROM sales_visit_record WHERE record_id = ?",
                String.class, recordId)).isEqualTo("VISITING");
        jdbc.update("UPDATE sys_param_runtime SET param_value='false' "
                + "WHERE param_key='SALES_APP_VISIT_PHOTO_REQUIRED'");
    }

    @Test
    void checkoutRejectsMissingHalfOrInvalidLocationWithoutCompletingRecord() {
        String recordId = checkin("CHECKIN-LOCATION");

        Map<String, Object> missing = checkoutBody("CHECKOUT-LOCATION-1", recordId);
        missing.remove("location");
        assertThatThrownBy(() -> controller.checkout(missing))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("经纬度不能为空");

        Map<String, Object> half = checkoutBody("CHECKOUT-LOCATION-2", recordId);
        @SuppressWarnings("unchecked")
        Map<String, Object> halfLocation = (Map<String, Object>) half.get("location");
        halfLocation.remove("latitude");
        assertThatThrownBy(() -> controller.checkout(half))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("经纬度不能为空");

        Map<String, Object> accuracyOnly = checkoutBody("CHECKOUT-LOCATION-3", recordId);
        accuracyOnly.put("location", Map.of("accuracy", 5));
        assertThatThrownBy(() -> controller.checkout(accuracyOnly))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("经纬度不能为空");

        Map<String, Object> outOfRange = checkoutBody("CHECKOUT-LOCATION-4", recordId);
        @SuppressWarnings("unchecked")
        Map<String, Object> invalidLocation = (Map<String, Object>) outOfRange.get("location");
        invalidLocation.put("longitude", 181);
        assertThatThrownBy(() -> controller.checkout(outOfRange))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("离店经度");

        Map<String, Object> missingTime = checkoutBody("CHECKOUT-LOCATION-5", recordId);
        @SuppressWarnings("unchecked")
        Map<String, Object> noTimeLocation = (Map<String, Object>) missingTime.get("location");
        noTimeLocation.remove("referenceTime");
        assertThatThrownBy(() -> controller.checkout(missingTime))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("采集时间不能为空");

        assertThat(jdbc.queryForObject("SELECT status FROM sales_visit_record WHERE record_id = ?",
                String.class, recordId)).isEqualTo("VISITING");
        assertThat(jdbc.queryForObject("SELECT leave_time FROM sales_visit_record WHERE record_id = ?",
                String.class, recordId)).isNull();
    }

    @Test
    void recordsListFlagsCheckinOnlyAsNotValidAndStatsAreReal() {
        String completedId = checkin("CHECKIN-4");
        Map<String, Object> done = checkoutBody("CHECKOUT-8", completedId);
        done.put("results", List.of("ORDER"));
        done.put("refs", Map.of("orderNo", "SO-CHK-1"));
        controller.checkout(done);

        String checkinOnlyId = checkin("CHECKIN-5", "C3"); // C3 也是张三的客户 → 第二个计划明细
        // 仅签到不完成 → 记录在列表，明确不计有效
        Map<String, Object> out = controller.records(Map.of("period", "THIS_WEEK")).data();
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> records = (List<Map<String, Object>>) out.get("records");
        assertThat(records).hasSize(2);
        for (Map<String, Object> r : records) {
            assertThat(r.get("recordId")).isIn(completedId, checkinOnlyId);
            if (checkinOnlyId.equals(r.get("recordId"))) {
                assertThat(r).containsEntry("status", "VISITING")
                        .containsEntry("validVisit", false);
            } else {
                assertThat(r).containsEntry("status", "COMPLETED")
                        .containsEntry("validVisit", true)
                        .containsEntry("results", "ORDER");
            }
        }
        @SuppressWarnings("unchecked")
        Map<String, Object> stats = (Map<String, Object>) out.get("stats");
        assertThat(stats).containsEntry("validCount", 1)
                .containsEntry("checkinOnlyCount", 1)
                .containsEntry("completedCount", 1);
        assertThat(stats.get("plannedCount")).isEqualTo(2); // 两次签到各自动建了一个计划明细
        assertThat(stats.get("completionRate")).isEqualTo(50L);
    }

    @Test
    void detailReturnsOwnedRecordWithRefsPhotosAndLocations() {
        String recordId = checkin("CHECKIN-DET-1");

        // 仅签到（VISITING）详情：真实签到字段，无离店
        Map<String, Object> visitingDetail = controller.detail(Map.of("recordId", recordId)).data();
        assertThat(visitingDetail).containsEntry("status", "VISITING")
                .containsEntry("customerCode", "C1")
                .containsEntry("validVisit", false)
                .containsEntry("planSource", "SELF");
        assertThat(String.valueOf(visitingDetail.get("checkinTime"))).isNotEmpty();
        assertThat(String.valueOf(visitingDetail.get("leaveTime"))).isEmpty();
        @SuppressWarnings("unchecked")
        Map<String, Object> checkinLoc = (Map<String, Object>) visitingDetail.get("checkinLocation");
        assertThat(String.valueOf(checkinLoc.get("longitude"))).isEqualTo("121.4737000");
        assertThat(String.valueOf(checkinLoc.get("latitude"))).isEqualTo("31.2304000");
        assertThat(String.valueOf(checkinLoc.get("accuracy"))).isEqualTo("10.00");
        assertThat(visitingDetail.get("refs")).isEqualTo(Map.of());
        assertThat(visitingDetail.get("photos")).asList().isEmpty();

        // 完成 + 订单引用 + 照片 → 详情出真实快照
        Map<String, Object> done = checkoutBody("CHECKOUT-DET-1", recordId);
        done.put("results", List.of("ORDER"));
        done.put("refs", Map.of("orderNo", "SO-CHK-1"));
        done.put("photos", List.of(Map.of("url", "http://oss/x/d1.jpg",
                "objectKey", "SALES_APP/S001/VISIT/d1.jpg")));
        controller.checkout(done);

        Map<String, Object> detail = controller.detail(Map.of("recordId", recordId)).data();
        assertThat(detail).containsEntry("status", "COMPLETED")
                .containsEntry("validVisit", true)
                .containsEntry("results", "ORDER")
                .containsEntry("communication", "");
        assertThat(String.valueOf(detail.get("leaveTime"))).isNotEmpty();
        @SuppressWarnings("unchecked")
        Map<String, Object> refs = (Map<String, Object>) detail.get("refs");
        assertThat(refs).containsEntry("orderNo", "SO-CHK-1");
        @SuppressWarnings("unchecked")
        Map<String, Object> leaveLoc = (Map<String, Object>) detail.get("leaveLocation");
        assertThat(String.valueOf(leaveLoc.get("longitude"))).isEqualTo("121.4741000");
        assertThat(String.valueOf(leaveLoc.get("latitude"))).isEqualTo("31.2305000");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> photos = (List<Map<String, Object>>) detail.get("photos");
        assertThat(photos).hasSize(1);
        assertThat(photos.get(0)).containsEntry("url", "http://oss/x/d1.jpg")
                .containsEntry("objectKey", "SALES_APP/S001/VISIT/d1.jpg")
                .containsEntry("type", "SCENE");

        // 本人隔离：李四查不到张三的记录；空编号拒绝
        CurrentUser.set(CurrentUser.of("U2", "sales2", "李四", "E2",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        assertThatThrownBy(() -> controller.detail(Map.of("recordId", recordId)))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("拜访记录不存在");
        assertThatThrownBy(() -> controller.detail(Map.of("recordId", "")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不能为空");
    }

    @Test
    void pcPlanDetailShowsVisitedOrderAmountAndOverdue() {
        // 手工造一张 SELF 计划：C1 00:00 PENDING（早已过 2 小时 → 逾期）、C3 10:00 PENDING
        String today = LocalDate.now().toString();
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP1','S001','张三',CAST(? AS DATE),'SELF','','E1')",
                today);
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark) VALUES "
                + "('PI1','VP1','C1','客户一',1,'00:00','PENDING','SELF',''),"
                + "('PI2','VP1','C3','客户三',2,'10:00','PENDING','SELF','')");
        // C3 完成拜访：真实订单引用 → 详情 orderAmount 出金额
        String recordId = checkin("CHECKIN-6", "C3");
        Map<String, Object> done = checkoutBody("CHECKOUT-9", recordId);
        done.put("results", List.of("ORDER"));
        done.put("refs", Map.of("orderNo", "SO-CHK-1"));
        controller.checkout(done);

        loginAdmin();
        Map<String, Object> detail = admin.planDetail("VP1");
        assertThat(detail).containsEntry("source", "SELF");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> items = (List<Map<String, Object>>) detail.get("items");
        assertThat(items).hasSize(2);
        Map<String, Object> c1 = items.get(0);
        assertThat(c1).containsEntry("overdue", true).containsEntry("visited", false);
        Map<String, Object> c3 = items.get(1);
        assertThat(c3).containsEntry("visited", true)
                .containsEntry("orderAmount", new BigDecimal("68.00"))
                .containsEntry("validVisit", true);
        @SuppressWarnings("unchecked")
        Map<String, Object> stats = (Map<String, Object>) detail.get("stats");
        assertThat(stats).containsEntry("itemCount", 2)
                .containsEntry("completedCount", 1)
                .containsEntry("validCount", 1)
                .containsEntry("overdueCount", 1);

        // 分页列表带计数
        ApiResponse<PageResult<Map<String, Object>>> page = new com.erp.sales.admin
                .SalesVisitPlanAdminController(admin).page(
                new PageRequest(1, 10, null, null, Map.of("planDate", today)));
        assertThat(page.data().total()).isEqualTo(1);
        assertThat(((Map<?, ?>) page.data().records().get(0)).get("source")).isEqualTo("SELF");
    }

    // ========================================================================

    private String checkin(String requestId) {
        return checkin(requestId, "C1");
    }

    private String checkin(String requestId, String customerCode) {
        Map<String, Object> loc = Map.of("longitude", "121.4737", "latitude", "31.2304",
                "accuracy", "10", "referenceTime", "2026-10-31 09:00:00");
        Map<String, Object> body = new HashMap<>();
        body.put("clientRequestId", requestId);
        body.put("customerCode", customerCode);
        body.put("location", loc);
        ApiResponse<Map<String, Object>> result = controller.checkin(body);
        return String.valueOf(result.data().get("recordId"));
    }

    private Map<String, Object> checkoutBody(String requestId, String recordId) {
        Map<String, Object> body = new HashMap<>();
        body.put("clientRequestId", requestId);
        body.put("recordId", recordId);
        body.put("results", List.of("COMMUNICATION"));
        body.put("location", new HashMap<>(Map.of(
                "longitude", "121.4741", "latitude", "31.2305", "accuracy", "8.5",
                "referenceTime", "2026-10-31T10:03:00+08:00")));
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
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,"
                + "salesman_code,status) VALUES('C1','C1','客户一','张三','S001','NORMAL'),"
                + "('C2','C2','客户二','李四','S002','NORMAL'),"
                + "('C3','C3','客户三','张三','S001','NORMAL')");
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,"
                + "salesman_code,warehouse,bill_date,amount,status) "
                + "VALUES('O1','SO-CHK-1','C1','客户一','张三','S001','华东仓',?,68,'APPROVED')",
                Date.valueOf(LocalDate.now()));
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,"
                + "salesman_code,warehouse,bill_date,amount,status) "
                + "VALUES('O2','SO-OTHER','C2','客户二','李四','S002','华东仓',?,68,'APPROVED')",
                Date.valueOf(LocalDate.now()));
    }

    private long count(String table) {
        Long c = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return c == null ? 0 : c;
    }
}
