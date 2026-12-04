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

import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;

/** 轻量拜访计划（屏25/26）：未来 7 天、SELF 整次保存幂等、快速加入、PC 代建 ADMIN。 */
class SalesVisitPlanTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final String TODAY = LocalDate.now().toString();

    private JdbcTemplate jdbc;
    private SalesVisitPlanService plans;
    private SalesVisitPlanController appController;
    private SalesVisitAdminService admin;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:app_visit_plan_" + DB_SEQ.incrementAndGet()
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
        IdempotencyService idempotency = new IdempotencyService(jdbc, new ObjectMapper(),
                new DataSourceTransactionManager(dataSource));
        appController = new SalesVisitPlanController(plans, idempotency);
        DataScopeService dataScope = new DataScopeService(jdbc);
        admin = new SalesVisitAdminService(jdbc, dataScope, null, null, null,
                new SalesAppNotificationService(jdbc, mock(com.erp.tms.service.GetuiPushClient.class)));
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void getPlansReturnsSevenDaysWithItemsAndCustomerInfo() {
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP0','S001','张三',CAST(? AS DATE),'SELF','备注','E1')",
                TODAY);
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark,visit_record_id) VALUES "
                + "('PI1','VP0','C1','客户一',1,'09:00','PENDING','SELF','',NULL),"
                + "('PI2','VP0','C2','客户二',2,'14:00','COMPLETED','SELF','','VR-PLAN-1')");

        Map<String, Object> out = appController.list(Map.of()).data();
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> days = (List<Map<String, Object>>) out.get("days");
        assertThat(days).hasSize(7);
        assertThat(days.get(0)).containsEntry("date", TODAY).containsEntry("source", "SELF")
                .containsEntry("planId", "VP0");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> items = (List<Map<String, Object>>) days.get(0).get("items");
        assertThat(items).hasSize(2);
        assertThat(items.get(0)).containsEntry("customerCode", "C1")
                .containsEntry("customerName", "客户一")
                .containsEntry("plannedAt", "09:00")
                .containsEntry("status", "PENDING")
                .containsEntry("source", "SELF")
                // 待拜访明细无记录号；已执行明细挂真实记录号（供继续离店/结果详情）
                .containsEntry("recordId", "");
        assertThat(items.get(1)).containsEntry("status", "COMPLETED")
                .containsEntry("recordId", "VR-PLAN-1");
        for (int i = 1; i < 7; i++) {
            assertThat(((Map<?, ?>) days.get(i)).get("items")).asList().isEmpty();
        }
    }

    @Test
    void savePlanReplacesPendingKeepsExecutedAndIsIdempotent() {
        // 注意：C2 属于李四（越权校验见 savePlanValidatesWindowOwnershipAndRejectsAdminDay），
        // 整次保存只允许本人客户，这里用同属 S001 的 C3 做去重/保留已执行用例
        Map<String, Object> save = new HashMap<>();
        save.put("clientRequestId", "PLAN-S1");
        save.put("date", TODAY);
        save.put("items", List.of(
                Map.of("customerCode", "C1", "plannedAt", "08:30"),
                Map.of("customerCode", "C1", "plannedAt", "09:00"), // 重复去重
                Map.of("customerCode", "C3", "plannedAt", "10:00")));
        ApiResponse<Map<String, Object>> first = appController.save(save);
        assertThat(first.data()).containsEntry("itemCount", 2);
        String planId = jdbc.queryForObject(
                "SELECT plan_id FROM sales_visit_plan WHERE salesman_code='S001' AND plan_date=CAST(? AS DATE)",
                String.class, TODAY);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sales_visit_plan_item WHERE plan_id = ?",
                Integer.class, planId)).isEqualTo(2);
        assertThat(jdbc.queryForList("SELECT customer_code FROM sales_visit_plan_item WHERE plan_id = ? "
                + "ORDER BY seq", String.class, planId)).containsExactly("C1", "C3");

        // 幂等重放：同 clientRequestId + 同载荷 → 不重复
        ApiResponse<Map<String, Object>> replay = appController.save(save);
        assertThat(replay.data().get("itemCount")).isEqualTo(2);
        assertThat(jdbc.queryForObject("SELECT COUNT(*) FROM sales_visit_plan_item WHERE plan_id = ?",
                Integer.class, planId)).isEqualTo(2);

        // 已执行明细保留：先把 C1 置为已完成，再整次保存只有 C3 → C1(COMPLETED) 不丢
        jdbc.update("UPDATE sales_visit_plan_item SET status='COMPLETED' WHERE customer_code='C1'");
        Map<String, Object> save2 = new HashMap<>();
        save2.put("clientRequestId", "PLAN-S2");
        save2.put("date", TODAY);
        save2.put("items", List.of(Map.of("customerCode", "C3", "plannedAt", "11:00")));
        appController.save(save2);
        List<Map<String, Object>> after = jdbc.queryForList(
                "SELECT customer_code, status FROM sales_visit_plan_item WHERE plan_id = ? ORDER BY seq",
                planId);
        assertThat(after).hasSize(2);
        Map<String, Object> c1 = after.get(0);
        assertThat(c1.get("CUSTOMER_CODE")).isEqualTo("C1");
        assertThat(c1.get("STATUS")).isEqualTo("COMPLETED");
        assertThat(after.get(1).get("STATUS")).isEqualTo("PENDING");
    }

    @Test
    void savePlanValidatesWindowOwnershipAndRejectsAdminDay() {
        Map<String, Object> past = new HashMap<>();
        past.put("clientRequestId", "PLAN-P1");
        past.put("date", LocalDate.now().minusDays(1).toString());
        past.put("items", List.of(Map.of("customerCode", "C1")));
        assertThatThrownBy(() -> appController.save(past))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("未来 7 天");

        Map<String, Object> foreign = new HashMap<>();
        foreign.put("clientRequestId", "PLAN-P2");
        foreign.put("date", TODAY);
        foreign.put("items", List.of(Map.of("customerCode", "C2"))); // C2 属于李四
        assertThatThrownBy(() -> appController.save(foreign))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");
        assertThat(count("sales_visit_plan")).isZero(); // 校验失败整次回滚

        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VPA','S001','张三',CAST(? AS DATE),'ADMIN','','E1')",
                TODAY);
        Map<String, Object> adminDay = new HashMap<>();
        adminDay.put("clientRequestId", "PLAN-P3");
        adminDay.put("date", TODAY);
        adminDay.put("items", List.of(Map.of("customerCode", "C1")));
        assertThatThrownBy(() -> appController.save(adminDay))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("后台代建");
    }

    @Test
    void savePlanRejectsEmptyNewPlanButAllowsClearingExistingPendingItems() {
        Map<String, Object> empty = new HashMap<>();
        empty.put("clientRequestId", "PLAN-EMPTY-NEW");
        empty.put("date", TODAY);
        empty.put("items", List.of());
        assertThatThrownBy(() -> appController.save(empty))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("请至少添加一家拜访门店");
        assertThat(count("sales_visit_plan")).isZero();
        assertThat(count("sales_visit_plan_item")).isZero();

        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP-CLEAR','S001','张三',CAST(? AS DATE),"
                + "'SELF','','E1')", TODAY);
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark) VALUES "
                + "('PI-CLEAR','VP-CLEAR','C1','客户一',1,NULL,'PENDING','SELF','')");
        empty.put("clientRequestId", "PLAN-EMPTY-EXISTING");
        ApiResponse<Map<String, Object>> cleared = appController.save(empty);
        assertThat(cleared.data()).containsEntry("itemCount", 0);
        assertThat(count("sales_visit_plan")).isEqualTo(1);
        assertThat(count("sales_visit_plan_item")).isZero();
    }

    @Test
    void quickAddCreatesPlanAndItemThenNoOpsOnRepeat() {
        ApiResponse<Map<String, Object>> first = appController.quickAdd(Map.of("customerCode", "C1"));
        assertThat(first.data()).containsEntry("existed", false)
                .containsEntry("customerCode", "C1").containsEntry("date", TODAY);
        assertThat(count("sales_visit_plan")).isEqualTo(1);
        assertThat(count("sales_visit_plan_item")).isEqualTo(1);
        assertThat(jdbc.queryForObject("SELECT source FROM sales_visit_plan WHERE salesman_code='S001'",
                String.class)).isEqualTo("SELF");

        ApiResponse<Map<String, Object>> again = appController.quickAdd(Map.of("customerCode", "C1"));
        assertThat(again.data()).containsEntry("existed", true);
        assertThat(count("sales_visit_plan_item")).isEqualTo(1);
        assertThat(again.data().get("itemId")).isEqualTo(first.data().get("itemId"));

        // 后台代建的日期不允许 APP 快速加入
        jdbc.update("UPDATE sales_visit_plan SET source='ADMIN' WHERE salesman_code='S001'");
        assertThatThrownBy(() -> appController.quickAdd(Map.of("customerCode", "C2")))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("后台代建");
    }

    @Test
    void pcCreatesAdminPlanEnforcingOwnershipAndUniqueDate() {
        loginAdmin();
        Map<String, Object> body = new HashMap<>();
        body.put("planDate", LocalDate.now().plusDays(1).toString());
        body.put("salesmanCode", "S001");
        body.put("remark", "总部巡店安排");
        body.put("items", List.of(
                Map.of("customerCode", "C1", "plannedAt", "09:30"),
                Map.of("customerCode", "C2"))); // C2 属于李四 → 整次回滚
        assertThatThrownBy(() -> admin.planCreate(body))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("客户不属于该业务员");
        assertThat(count("sales_visit_plan")).isZero();

        body.put("items", List.of(Map.of("customerCode", "C1", "plannedAt", "09:30"),
                Map.of("customerCode", "C1", "plannedAt", "10:30"))); // 去重
        Map<String, Object> created = admin.planCreate(body);
        assertThat(created).containsEntry("source", "ADMIN").containsEntry("itemCount", 1);
        assertThat(jdbc.queryForObject("SELECT source FROM sales_visit_plan WHERE salesman_code='S001' "
                + "AND plan_date = CAST(? AS DATE)", String.class,
                LocalDate.now().plusDays(1).toString())).isEqualTo("ADMIN");

        assertThatThrownBy(() -> admin.planCreate(body))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("已有拜访计划");
    }

    @Test
    void pcCreateRejectsDateOutsideSevenDayWindowButAllowsLastDay() {
        loginAdmin();
        Map<String, Object> body = new HashMap<>();
        body.put("planDate", LocalDate.now().plusDays(7).toString());
        body.put("salesmanCode", "S001");
        body.put("items", List.of(Map.of("customerCode", "C1")));

        assertThatThrownBy(() -> admin.planCreate(body))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("未来 7 天");
        assertThat(count("sales_visit_plan")).isZero();
        assertThat(count("sales_visit_plan_item")).isZero();

        body.put("planDate", LocalDate.now().plusDays(6).toString());
        assertThat(admin.planCreate(body)).containsEntry("source", "ADMIN")
                .containsEntry("itemCount", 1);
        assertThat(count("sales_visit_plan")).isEqualTo(1);
        assertThat(count("sales_visit_plan_item")).isEqualTo(1);
    }

    @Test
    void pcDetailMarksPastPendingItemsOverdueWithoutMarkingCompletedItems() {
        loginAdmin();
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP-PAST','S001','张三',CAST(? AS DATE),'SELF','','E1')",
                LocalDate.now().minusDays(1).toString());
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark) VALUES "
                + "('PI-PAST-PENDING','VP-PAST','C1','客户一',1,NULL,'PENDING','SELF',''),"
                + "('PI-PAST-DONE','VP-PAST','C3','客户三',2,NULL,'COMPLETED','SELF','')");

        Map<String, Object> detail = admin.planDetail("VP-PAST");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> items = (List<Map<String, Object>>) detail.get("items");
        assertThat(items.get(0)).containsEntry("overdue", true);
        assertThat(items.get(1)).containsEntry("overdue", false);
        @SuppressWarnings("unchecked")
        Map<String, Object> stats = (Map<String, Object>) detail.get("stats");
        assertThat(stats).containsEntry("overdueCount", 1);
    }

    @Test
    void pcPageUsesSalesmanCodeForExplicitEmployeeScope() {
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP-SCOPE','S001','张三',CURRENT_DATE,'SELF','','E1')");
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP-OTHER','S002','李四',CURRENT_DATE,'SELF','','E2')");
        jdbc.update("INSERT INTO sys_role_runtime(role_id,role_code,role_name,status) "
                + "VALUES('R-VIEW','ERP_VIEW','只读审核','NORMAL')");
        jdbc.update("INSERT INTO sys_user_role_rel(id,user_id,role_id) VALUES('UR-VIEW','U8','R-VIEW')");
        jdbc.update("INSERT INTO sys_role_data_scope(id,role_id,scope_type,scope_value) "
                + "VALUES('DS-VIEW','R-VIEW','SALESMAN','E1')");
        CurrentUser.set(CurrentUser.of("U8", "viewer", "只读审核", null,
                Set.of("ERP_VIEW"), "ERP_VIEW", "ERP", null));

        PageResult<Map<String, Object>> page = admin.planPage(
                new PageRequest(1, 20, null, null, Map.of()));
        assertThat(page.total()).isEqualTo(1);
        assertThat(page.records()).extracting(r -> r.get("planId")).containsExactly("VP-SCOPE");
        assertThat(admin.planDetail("VP-SCOPE")).containsEntry("salesmanCode", "S001");
        assertThatThrownBy(() -> admin.planDetail("VP-OTHER"))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("无权查看");
    }

    @Test
    void todayCountsMatchesDashboardCaliber() {
        assertThat(plans.todayCounts()).containsEntry("pendingVisit", 0).containsEntry("visitTotal", 0);
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP0','S001','张三',CAST(? AS DATE),'SELF','','E1')",
                TODAY);
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark) VALUES "
                + "('PI1','VP0','C1','客户一',1,'09:00','PENDING','SELF',''),"
                + "('PI2','VP0','C2','客户二',2,'14:00','COMPLETED','SELF','')");
        assertThat(plans.todayCounts()).containsEntry("pendingVisit", 1).containsEntry("visitTotal", 2);
    }

    // ========================================================================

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
    }

    private long count(String table) {
        Long c = jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Long.class);
        return c == null ? 0 : c;
    }
}
