package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.system.perm.SensitiveFieldRegistry;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.sql.Date;
import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 工作台与客户列表的真实迁移 + H2 行为验证。 */
class SalesAppDashboardCustomerTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final LocalDate TODAY = LocalDate.of(2026, 10, 30);

    private JdbcTemplate jdbc;
    private SalesAppDashboardService dashboard;
    private SalesAppCustomerService customers;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_read_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1",
                "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee (employee_id,employee_code,employee_name,status) "
                + "VALUES ('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse (warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES ('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        SalesAppContext context = new SalesAppContext(jdbc);
        DataScopeService dataScope = new DataScopeService(jdbc);
        FieldMasker masker = mock(FieldMasker.class);
        customers = new SalesAppCustomerService(jdbc, context, dataScope, masker);
        dashboard = new SalesAppDashboardService(jdbc, context, dataScope, masker,
                new SalesVisitPlanService(jdbc, context, customers));
        login("E1", "W1");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void dashboardUsesDocumentDatesOwnershipAndCurrentWarehouse() {
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("O2", "C3", "历史客户", "张三", null, "华东仓", TODAY, "40", "APPROVED");
        order("O3", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "20", "PENDING");
        order("O4", "C1", "客户一", "张三", "S001", "华东仓", TODAY.minusMonths(1), "70", "APPROVED");
        order("O5", "C1", "客户一", "张三", "S001", "城南仓", TODAY, "800", "APPROVED");
        order("O6", "C1", "客户一", "张三", "S002", "华东仓", TODAY, "900", "APPROVED");
        order("O7", "C2", "客户二", "李四", "S002", "华东仓", TODAY, "700", "APPROVED");

        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                TODAY, "200");
        receipt("R2", "C2", "客户二", "华东仓", "张三", "S001", "APPROVED", "部分拒收",
                TODAY, "50");
        receipt("R3", "C3", "历史客户", "华东仓", "张三", null, "APPROVED", "已签收",
                TODAY, "30");
        receipt("R4", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "全部拒收",
                TODAY, "999");
        receipt("R5", "C1", "客户一", "华东仓", "张三", "S001", "PENDING", "已签收",
                TODAY, "300");
        receipt("R6", "C2", "客户二", "华东仓", "李四", "S002", "APPROVED", "已签收",
                TODAY, "700");
        receipt("R7", "C1", "客户一", "城南仓", "张三", "S001", "APPROVED", "已签收",
                TODAY, "600");
        receipt("R8", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                TODAY.minusMonths(1), "100");

        returnInbound("T1", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                TODAY, "20", "APPROVED", true);
        returnInbound("T2", "C3", "历史客户", "华东仓", "张三", null, null,
                TODAY, "5", "APPROVED", true);
        returnInbound("T3", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                TODAY, "80", "PENDING", false);
        returnInbound("T4", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                TODAY, "90", "APPROVED", false);
        returnInbound("T5", "C2", "客户二", "华东仓", "李四", "S002", "S002",
                TODAY, "100", "APPROVED", true);
        returnInbound("T6", "C1", "客户一", "城南仓", "张三", "S001", "S001",
                TODAY, "200", "APPROVED", true);
        returnInbound("T7", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                TODAY.minusMonths(1), "50", "APPROVED", true);

        ar("AR1", "R1", "C1", "张三", "S001", "120", TODAY.minusDays(1));
        ar("AR2", "R2", "C2", "张三", "S001", "30", TODAY.plusDays(5));
        ar("AR3", "R3", "C3", "张三", null, "40", TODAY.plusDays(5));
        ar("AR4", "R6", "C2", "李四", "S002", "500", TODAY.minusDays(1));
        ar("AR5", "R7", "C1", "张三", "S001", "200", TODAY.minusDays(1));
        reconcile("RR1", "AR1", TODAY, "60");
        reconcile("RR2", "AR1", TODAY, "15");
        reconcile("RR3", "AR3", TODAY, "5");
        reconcile("RR4", "AR2", TODAY.minusMonths(1), "10");
        reconcile("RR5", "AR4", TODAY, "999");
        reconcile("RR6", "AR5", TODAY, "888");
        pendingCash("FB1", "S001", "W1", "CASH", "PENDING_HANDOVER", "40");
        pendingCash("FB2", "S001", "W1", "CASH", "PENDING_HANDOVER", "60");
        pendingCash("FB3", "S001", "W1", "CASH", "PENDING_HANDOVER_CONFIRM", "999");
        pendingCash("FB4", "S001", "W1", "WECHAT", "PENDING_CONFIRM", "888");
        pendingCash("FB5", "S002", "W1", "CASH", "PENDING_HANDOVER", "777");
        pendingCash("FB6", "S001", "W2", "CASH", "PENDING_HANDOVER", "666");

        Map<String, Object> out = dashboard.today(TODAY);
        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("140.00");
        assertThat((BigDecimal) out.get("signedSales")).isEqualByComparingTo("280.00");
        assertThat((BigDecimal) out.get("returnAmount")).isEqualByComparingTo("25.00");
        assertThat((BigDecimal) out.get("netSales")).isEqualByComparingTo("255.00");
        assertThat((BigDecimal) out.get("receiptAmount")).isEqualByComparingTo("80.00");
        assertThat((BigDecimal) out.get("arBalance")).isEqualByComparingTo("190.00");
        assertThat(out.get("pendingOrderCount")).isEqualTo(1);
        assertThat(out.get("pendingArCustomer")).isEqualTo(3);
        assertThat(out.get("warehouseName")).isEqualTo("华东仓");
        assertThat((BigDecimal) out.get("pendingHandoverAmount")).isEqualByComparingTo("100.00");
        // 今日拜访计划：待拜访 2 条（PENDING）、总数 3 条 —— 与拜访记录页同一口径
        String todayStr = LocalDate.now().toString();
        jdbc.update("INSERT INTO sales_visit_plan (plan_id,salesman_code,salesman_name,plan_date,"
                + "source,remark,created_by) VALUES ('VP1','S001','张三',CAST(? AS DATE),'SELF','','E1')",
                todayStr);
        jdbc.update("INSERT INTO sales_visit_plan_item (item_id,plan_id,customer_code,customer_name,"
                + "seq,planned_at,status,source,remark) VALUES "
                + "('PI1','VP1','C1','客户一',1,'09:00','PENDING','SELF',''),"
                + "('PI2','VP1','C2','客户二',2,'10:00','PENDING','SELF',''),"
                + "('PI3','VP1','C3','历史客户',3,'11:00','COMPLETED','SELF','')");
        Map<String, Object> visitOut = dashboard.today(TODAY);
        assertThat(visitOut).containsEntry("pendingVisit", 2).containsEntry("visitTotal", 3);

        returnInbound("T8", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                TODAY, "300", "APPROVED", true);
        Map<String, Object> negative = dashboard.today(TODAY);
        assertThat((BigDecimal) negative.get("netSales")).isEqualByComparingTo("-45.00");

        SalesAppDashboardService maskedDashboard = new SalesAppDashboardService(
                jdbc, new SalesAppContext(jdbc), new DataScopeService(jdbc), denyAllMasker(),
                new SalesVisitPlanService(jdbc, new SalesAppContext(jdbc), customers));
        Map<String, Object> masked = maskedDashboard.today(TODAY);
        assertThat(masked).containsEntry("orderAmount", null)
                .containsEntry("signedSales", null)
                .containsEntry("returnAmount", null)
                .containsEntry("netSales", null)
                .containsEntry("receiptAmount", null)
                .containsEntry("arBalance", null);
        assertThat(masked.get("pendingOrderCount")).isEqualTo(1);
    }

    @Test
    void customerPageSearchesFiltersAndPaginatesOwnedCustomers() {
        customer("C1", "张记便利店", "张三", "S001", "NORMAL", "张老板", "13800112233", null, null);
        customer("C2", "惠民生活超市", "张三", null, "NORMAL", "陈慧", "13900112233",
                "31.2304", "121.4737");
        customer("C3", "同名他人客户", "张三", "S002", "NORMAL", "王五", "13700112233", null, null);
        customer("C4", "已删除客户", "张三", "S001", "DELETED", "赵六", "13600112233", null, null);
        customer("C5", "其他业务员客户", "李四", "S002", "NORMAL", "李四", "13500112233", null, null);
        customer("C6", "尚未下单客户", "张三", "S001", "NORMAL", "孙七", "13400112233", null, null);

        order("CO1", "C1", "张记便利店", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("CO2", "C1", "张记便利店", "张三", "S001", "华东仓", TODAY.minusMonths(1), "50", "APPROVED");
        order("CO3", "C1", "张记便利店", "张三", "S001", "城南仓", TODAY, "999", "APPROVED");
        order("CO4", "C1", "张记便利店", "李四", "S002", "华东仓", TODAY, "888", "APPROVED");
        order("CO5", "C2", "惠民生活超市", "张三", null, "华东仓", TODAY.minusDays(1), "200", "APPROVED");
        order("CO6", "C3", "同名他人客户", "张三", "S002", "华东仓", TODAY, "700", "APPROVED");

        receipt("CR1", "C1", "张记便利店", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "120");
        receipt("CR2", "C1", "张记便利店", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "40");
        receipt("CR3", "C2", "惠民生活超市", "城南仓", "张三", null, "APPROVED", "已签收", TODAY, "500");
        receipt("CR4", "C1", "张记便利店", "华东仓", "李四", "S002", "APPROVED", "已签收", TODAY, "999");
        ar("CAR1", "CR1", "C1", "张三", "S001", "80", TODAY.plusDays(3));
        ar("CAR2", "CR2", "C1", "张三", "S001", "40", TODAY.minusDays(1));
        ar("CAR3", "CR3", "C2", "张三", null, "500", TODAY.minusDays(1));
        ar("CAR4", "CR4", "C1", "李四", "S002", "999", TODAY.minusDays(1));

        PageResult<Map<String, Object>> all = customers.page(request(1, 20, Map.of()), TODAY);
        assertThat(all.total()).isEqualTo(3);
        assertThat(all.records()).extracting(r -> r.get("customerCode"))
                .containsExactly("C1", "C2", "C6");
        assertThat(all.summary()).containsEntry("all", 3L)
                .containsEntry("orderedToday", 1L)
                .containsEntry("notOrderedToday", 2L)
                .containsEntry("unlocated", 2L);
        Map<String, Object> first = all.records().get(0);
        assertThat((BigDecimal) first.get("monthOrderAmount")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) first.get("arBalance")).isEqualByComparingTo("120.00");
        assertThat((BigDecimal) first.get("overdueAmount")).isEqualByComparingTo("40.00");
        assertThat(first.get("todayOrdered")).isEqualTo(true);
        assertThat(first.get("hasLocation")).isEqualTo(false);

        PageResult<Map<String, Object>> search = customers.page(
                request(1, 20, Map.of("keyword", "张老板")), TODAY);
        assertThat(search.records()).extracting(r -> r.get("customerCode")).containsExactly("C1");

        PageResult<Map<String, Object>> noOrder = customers.page(
                request(1, 20, Map.of("quick", "NO")), TODAY);
        assertThat(noOrder.records()).extracting(r -> r.get("customerCode"))
                .containsExactly("C2", "C6");
        PageResult<Map<String, Object>> ordered = customers.page(
                request(1, 20, Map.of("quick", "OD")), TODAY);
        assertThat(ordered.records()).extracting(r -> r.get("customerCode")).containsExactly("C1");

        PageResult<Map<String, Object>> secondPage = customers.page(request(2, 1, Map.of()), TODAY);
        assertThat(secondPage.total()).isEqualTo(3);
        assertThat(secondPage.records()).extracting(r -> r.get("customerCode")).containsExactly("C2");

        assertThatThrownBy(() -> customers.page(request(1, 20, Map.of("sort", "DIST")), TODAY))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("需要当前定位");
        PageResult<Map<String, Object>> distance = customers.page(request(1, 20,
                Map.of("sort", "DIST", "latitude", 31.23, "longitude", 121.47)), TODAY);
        assertThat(distance.records().get(0).get("customerCode")).isEqualTo("C2");
        assertThat(distance.records().get(0).get("distanceKm")).isNotNull();
        assertThat(distance.records().get(1).get("distanceKm")).isNull();

        SalesAppCustomerService maskedCustomers = new SalesAppCustomerService(
                jdbc, new SalesAppContext(jdbc), new DataScopeService(jdbc), denyAllMasker());
        Map<String, Object> masked = maskedCustomers.page(request(1, 20, Map.of()), TODAY)
                .records().get(0);
        assertThat(masked).containsEntry("monthOrderAmount", null)
                .containsEntry("arBalance", null)
                .containsEntry("overdueAmount", null)
                .containsEntry("mobile", null);
        assertThat(masked.get("customerName")).isEqualTo("张记便利店");
    }

    @Test
    void customerPageOffsetsArWithCurrentWarehouseReturnButKeepsOverduePositive() {
        customer("C1", "张记便利店", "张三", "S001", "NORMAL", "张老板", "13800112233", null, null);
        receipt("CR1", "C1", "张记便利店", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "120");
        returnInbound("T1", "C1", "张记便利店", "华东仓", "张三", "S001", "S001",
                TODAY, "20", "APPROVED", true);
        returnInbound("T2", "C1", "张记便利店", "城南仓", "张三", "S001", "S001",
                TODAY, "900", "APPROVED", true);
        ar("CAR1", "CR1", "C1", "张三", "S001", "120", TODAY.minusDays(1));
        ar("CARRET1", "AT1", "C1", "张三", "S001", "-20", TODAY.minusDays(1));
        ar("CARRET2", "AT2", "C1", "张三", "S001", "-900", TODAY.minusDays(1));

        Map<String, Object> row = customers.page(request(1, 20, Map.of()), TODAY).records().get(0);

        assertThat((BigDecimal) row.get("arBalance")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) row.get("overdueAmount")).isEqualByComparingTo("120.00");
        Map<String, Object> detail = customers.detail("C1", TODAY);
        assertThat((BigDecimal) detail.get("arBalance")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) detail.get("overdueAmount")).isEqualByComparingTo("120.00");
    }

    @Test
    void customerVisitAndOrderFiltersUseRealTodayFactsAndOwnedOptions() {
        customer("C1", "已拜访客户", "张三", "S001", "NORMAL", "联系人一", "13800000001",
                "31.2304", "121.4737");
        customer("C2", "上月客户", "张三", "S001", "NORMAL", "联系人二", "13800000002",
                null, null);
        customer("C6", "计划客户", "张三", "S001", "NORMAL", "联系人六", "13800000006",
                null, null);
        customer("C9", "他人客户", "李四", "S002", "NORMAL", "联系人九", "13800000009",
                null, null);
        order("OF1", "C1", "已拜访客户", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("OF2", "C2", "上月客户", "张三", "S001", "华东仓", TODAY.minusMonths(1),
                "100", "APPROVED");
        order("OF6", "C6", "计划客户", "张三", "S001", "华东仓", TODAY.minusDays(20),
                "100", "APPROVED");
        visit("VV1", "C1", "已拜访客户", "S001", "E1", TODAY, true);
        visit("VV2", "C2", "上月客户", "S001", "E1", TODAY, false);
        visit("VV9", "C9", "他人客户", "S002", "E2", TODAY, true);
        jdbc.update("INSERT INTO sales_visit_plan(plan_id,salesman_code,salesman_name,plan_date,source) "
                + "VALUES('VP1','S001','张三',?,'SELF')", Date.valueOf(TODAY));
        jdbc.update("INSERT INTO sales_visit_plan_item(item_id,plan_id,customer_code,customer_name,seq,status) "
                + "VALUES('VPI6','VP1','C6','计划客户',1,'PENDING')");

        PageResult<Map<String, Object>> all = customers.page(request(1, 20, Map.of()), TODAY);
        assertThat(all.summary()).containsEntry("visitedToday", 1L)
                .containsEntry("notVisitedToday", 2L);
        assertThat(all.records()).filteredOn(r -> "C1".equals(r.get("customerCode")))
                .singleElement().satisfies(r -> assertThat(r)
                        .containsEntry("visitedToday", true).containsEntry("plannedToday", false));

        assertThat(customers.page(request(1, 20, Map.of("quick", "V")), TODAY).records())
                .extracting(r -> r.get("customerCode")).containsExactly("C1");
        assertThat(customers.page(request(1, 20, Map.of("quick", "NV")), TODAY).records())
                .extracting(r -> r.get("customerCode")).containsExactly("C6", "C2");
        assertThat(customers.page(request(1, 20, Map.of("orderStatus", "M_NO")), TODAY).records())
                .extracting(r -> r.get("customerCode")).containsExactly("C2");
        assertThat(customers.page(request(1, 20, Map.of("orderStatus", "W_NO")), TODAY).records())
                .extracting(r -> r.get("customerCode")).containsExactly("C6", "C2");
        assertThat(customers.page(request(1, 20,
                Map.of("territory", List.of("城东"), "channelType", List.of("流通"),
                        "customerLevel", List.of("A"), "salesman", List.of("张三"))), TODAY).total())
                .isEqualTo(3);
        assertThatThrownBy(() -> customers.page(request(1, 20, Map.of("orderStatus", "BAD")), TODAY))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("下单情况");

        Map<String, Object> options = customers.filterOptions();
        assertThat((List<String>) options.get("territories")).containsExactly("城东");
        assertThat((List<String>) options.get("channelTypes")).containsExactly("流通");
        assertThat((List<String>) options.get("customerLevels")).containsExactly("A");
        assertThat((List<String>) options.get("salesmen")).containsExactly("张三");
    }

    @Test
    void customerDetailUsesOwnedScopeCurrentWarehouseAndMasking() {
        customer("C1", "张记便利店", "张三", "S001", "NORMAL", "张老板", "13800112233",
                "31.2304", "121.4737");
        customer("C2", "他人客户", "李四", "S002", "NORMAL", "李老板", "13900112233", null, null);
        customer("C6", "空白客户", "张三", "S001", "NORMAL", "孙七", "13400112233", null, null);
        jdbc.update("INSERT INTO fin_customer_account(customer_code,customer_name,ar_balance,advance_balance) "
                + "VALUES('C1','张记便利店',18600,200)");
        receipt("DR1", "C1", "张记便利店", "华东仓", "张三", "S001",
                "APPROVED", "已签收", TODAY, "3200");
        receipt("DR2", "C1", "张记便利店", "华东仓", "张三", "S001",
                "APPROVED", "已签收", TODAY, "100");
        ar("DAR1", "DR1", "张记便利店", "张三", "S001", "3200", TODAY.minusDays(1));
        ar("DAR2", "DR2", "张记便利店", "张三", "S001", "100", TODAY.plusDays(3));
        jdbc.update("INSERT INTO base_customer_address(address_id,customer_code,address_name,contact_name,"
                        + "contact_mobile,province,city,district,detail_address,is_default,sort_order) "
                        + "VALUES('A1','C1','门店','张老板','13800112233','上海市','上海市','浦东新区',"
                        + "'世纪大道 1 号',1,0)");

        order("DO1", "C1", "张记便利店", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("DO2", "C1", "张记便利店", "张三", "S001", "华东仓", TODAY.minusDays(20), "120", "APPROVED");
        order("DO3", "C1", "张记便利店", "张三", "S001", "城南仓", TODAY, "999", "APPROVED");
        order("DO4", "C1", "张记便利店", "李四", "S002", "华东仓", TODAY, "888", "APPROVED");
        jdbc.update("UPDATE sales_order SET create_time=? WHERE order_id='DO1'",
                Timestamp.valueOf(TODAY.atTime(9, 20)));
        jdbc.update("UPDATE sales_order SET create_time=? WHERE order_id='DO2'",
                Timestamp.valueOf(TODAY.minusDays(20).atTime(9, 20)));
        orderDetail("D1", "DO1", "2", "50", "100");
        orderDetail("D2", "DO2", "3", "40", "120");
        orderDetail("D3", "DO3", "9", "111", "999");
        orderDetail("D4", "DO4", "8", "111", "888");
        jdbc.update("UPDATE base_customer SET store_photo_url='/api/uploads/SALES_APP/S001/CUSTOMER/original.jpg' "
                + "WHERE customer_code='C1'");

        Map<String, Object> out = customers.detail("C1", TODAY);
        assertThat(out).containsEntry("customerName", "张记便利店")
                .containsEntry("storePhotoUrl", "/api/uploads/SALES_APP/S001/CUSTOMER/original.jpg")
                .containsEntry("creditControlled", true);
        assertThat((BigDecimal) out.get("arBalance")).isEqualByComparingTo("3300");
        assertThat((BigDecimal) out.get("overdueAmount")).isEqualByComparingTo("3200");
        assertThat((BigDecimal) out.get("advanceBalance")).isEqualByComparingTo("200");
        assertThat((BigDecimal) out.get("availableCredit")).isEqualByComparingTo("26700");
        List<Map<String, Object>> addresses = (List<Map<String, Object>>) out.get("addresses");
        assertThat(addresses).hasSize(1);
        assertThat(addresses.get(0)).containsEntry("detailAddress", "世纪大道 1 号")
                .containsEntry("isDefault", true);
        assertThat(customers.page(request(1, 20, Map.of("keyword", "C1")), TODAY)
                .records().get(0)).containsEntry("addressDetail", "世纪大道 1 号");
        List<Map<String, Object>> recent = (List<Map<String, Object>>) out.get("recentOrders");
        assertThat(recent).extracting(r -> r.get("orderNo")).containsExactly("DO1", "DO2");
        List<Map<String, Object>> frequent = (List<Map<String, Object>>) out.get("frequentGoods");
        assertThat(frequent).hasSize(1);
        assertThat((BigDecimal) frequent.get(0).get("totalQty")).isEqualByComparingTo("5");
        assertThat((BigDecimal) frequent.get(0).get("averagePrice")).isEqualByComparingTo("44");
        assertThat(frequent.get(0).get("orderCount")).isEqualTo(2L);

        Map<String, Object> empty = customers.detail("C6", TODAY);
        assertThat((List<?>) empty.get("addresses")).isEmpty();
        assertThat((List<?>) empty.get("recentOrders")).isEmpty();
        assertThat((List<?>) empty.get("frequentGoods")).isEmpty();
        assertThat((BigDecimal) empty.get("arBalance")).isEqualByComparingTo("0");
        assertThatThrownBy(() -> customers.detail("C2", TODAY))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");

        SalesAppCustomerService maskedCustomers = new SalesAppCustomerService(
                jdbc, new SalesAppContext(jdbc), new DataScopeService(jdbc), denyAllMasker());
        Map<String, Object> masked = maskedCustomers.detail("C1", TODAY);
        assertThat(masked).containsEntry("arBalance", null)
                .containsEntry("overdueAmount", null)
                .containsEntry("advanceBalance", null)
                .containsEntry("creditLimit", null)
                .containsEntry("availableCredit", null)
                .containsEntry("mobile", null)
                .containsEntry("customerName", "张记便利店");
        assertThat(((List<Map<String, Object>>) masked.get("addresses")).get(0))
                .containsEntry("contactMobile", null);
        assertThat(((List<Map<String, Object>>) masked.get("recentOrders")).get(0))
                .containsEntry("amount", null);
        assertThat(((List<Map<String, Object>>) masked.get("frequentGoods")).get(0))
                .containsEntry("averagePrice", null);
    }

    @Test
    void customerDetailRecentReceiptsAndReturnsUseOwnedWarehouseScope() {
        customer("C1", "张记便利店", "张三", "S001", "NORMAL", "张老板", "13800112233",
                "31.2304", "121.4737");
        customer("C2", "他人客户", "李四", "S002", "NORMAL", "李老板", "13900112233", null, null);

        // 收款：本人 + 当前仓 2 条，按登记时间倒序；他业务员/他仓/非 APP 来源一律不可见
        appReceipt("RC1", "C1", "张记便利店", "S001", "W1", "CASH", "RECONCILED",
                "5000", TODAY.atTime(9, 0));
        appReceipt("RC2", "C1", "张记便利店", "S001", "W1", "WECHAT", "PENDING_HANDOVER",
                "800", TODAY.atTime(10, 0));
        appReceipt("RC3", "C1", "张记便利店", "S001", "W2", "CASH", "RECONCILED",
                "999", TODAY.atTime(11, 0));
        appReceipt("RC4", "C1", "张记便利店", "S002", "W1", "CASH", "RECONCILED",
                "888", TODAY.atTime(11, 30));
        appReceipt("RC5", "C2", "他人客户", "S001", "W1", "CASH", "RECONCILED",
                "777", TODAY.atTime(12, 0));
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,receipt_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source,payment_method,salesman_code,"
                        + "warehouse_id,sales_app_status,create_time) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                "RC6", "RC6", Date.valueOf(TODAY), "PENDING", "CUSTOMER", "C1", "张记便利店",
                "张记便利店", "现金", new BigDecimal("666"), new BigDecimal("666"), BigDecimal.ZERO,
                "PC", "CASH", "S001", "W1", "RECONCILED", Timestamp.valueOf(TODAY.atTime(13, 0)));

        // 退货：本人归属 + 当前仓 2 条，按登记时间倒序；他仓/他业务员/他人客户不可见
        returnApply("RT1", "C1", "张记便利店", "华东仓", "张三", "S001", TODAY.atTime(9, 30),
                "320", "PENDING");
        returnApply("RT2", "C1", "张记便利店", "华东仓", "张三", "S001", TODAY.atTime(10, 30),
                "120", "CONFIRMED");
        returnApply("RT3", "C1", "张记便利店", "城南仓", "张三", "S001", TODAY.atTime(11, 30),
                "999", "APPROVED");
        returnApply("RT4", "C1", "张记便利店", "华东仓", "李四", "S002", TODAY.atTime(11, 45),
                "888", "APPROVED");
        returnApply("RT5", "C2", "他人客户", "华东仓", "张三", "S001", TODAY.atTime(12, 0),
                "777", "APPROVED");

        Map<String, Object> out = customers.detail("C1", TODAY);
        List<Map<String, Object>> receipts = (List<Map<String, Object>>) out.get("recentReceipts");
        assertThat(receipts).extracting(r -> r.get("receiptNo")).containsExactly("RC2", "RC1");
        assertThat(receipts.get(0)).containsEntry("paymentMethod", "WECHAT")
                .containsEntry("paymentMethodText", "微信")
                .containsEntry("status", "PENDING_HANDOVER")
                .containsEntry("statusText", "已登记·待交账");
        assertThat((BigDecimal) receipts.get(0).get("receiptAmount")).isEqualByComparingTo("800");
        assertThat((String) receipts.get(0).get("createdAt")).startsWith(TODAY + "T10:");

        List<Map<String, Object>> returns = (List<Map<String, Object>>) out.get("recentReturns");
        assertThat(returns).extracting(r -> r.get("applyNo")).containsExactly("RT2", "RT1");
        assertThat(returns.get(0)).containsEntry("status", "CONFIRMED")
                .containsEntry("statusText", "已确认");
        assertThat((BigDecimal) returns.get(0).get("amount")).isEqualByComparingTo("120");

        SalesAppCustomerService maskedCustomers = new SalesAppCustomerService(
                jdbc, new SalesAppContext(jdbc), new DataScopeService(jdbc), denyAllMasker());
        Map<String, Object> masked = maskedCustomers.detail("C1", TODAY);
        assertThat(((List<Map<String, Object>>) masked.get("recentReceipts")).get(0))
                .containsEntry("receiptNo", "RC2").containsEntry("receiptAmount", null);
        assertThat(((List<Map<String, Object>>) masked.get("recentReturns")).get(0))
                .containsEntry("applyNo", "RT2").containsEntry("amount", null);
    }

    private void appReceipt(String id, String customerCode, String customerName, String salesmanCode,
                            String warehouseId, String paymentMethod, String appStatus, String amount,
                            LocalDateTime created) {
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,receipt_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source,payment_method,salesman_code,"
                        + "warehouse_id,sales_app_status,create_time) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                id, id, Date.valueOf(created.toLocalDate()), "PENDING", "CUSTOMER", customerCode,
                customerName, customerName, "现金", new BigDecimal(amount), new BigDecimal(amount),
                BigDecimal.ZERO, "SALES_APP", paymentMethod, salesmanCode, warehouseId, appStatus,
                Timestamp.valueOf(created));
    }

    private void returnApply(String id, String customerCode, String customerName, String warehouse,
                             String salesman, String code, LocalDateTime created, String amount,
                             String status) {
        jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,customer_code,customer_name,"
                        + "warehouse,bill_date,amount,status,salesman,salesman_code,create_time) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                id, id, customerCode, customerName, warehouse, Date.valueOf(created.toLocalDate()),
                new BigDecimal(amount), status, salesman, code, Timestamp.valueOf(created));
    }

    private void visit(String id, String customerCode, String customerName, String salesmanCode,
                       String employeeId, LocalDate date, boolean completed) {
        jdbc.update("INSERT INTO sales_visit_record(record_id,customer_code,customer_name,employee_id,"
                        + "salesman_code,checkin_time,leave_time,status,results,valid_visit) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?)",
                id, customerCode, customerName, employeeId, salesmanCode,
                Timestamp.valueOf(date.atTime(9, 0)),
                completed ? Timestamp.valueOf(date.atTime(9, 30)) : null,
                completed ? "COMPLETED" : "VISITING", completed ? "COMMUNICATION" : null,
                completed ? 1 : 0);
    }

    private void orderDetail(String id, String orderId, String qty, String price, String amount) {
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,"
                        + "qty,price,amount) VALUES(?,?,'G1','饮用水','箱',?,?,?)",
                id, orderId, new BigDecimal(qty), new BigDecimal(price), new BigDecimal(amount));
    }

    private void pendingCash(String id, String salesmanCode, String warehouseId,
                             String paymentMethod, String appStatus, String amount) {
        jdbc.update("INSERT INTO fin_receipt_bill(receipt_id,receipt_no,receipt_date,status,"
                        + "counterparty_type,counterparty_code,counterparty_name,object_name,fund_account,"
                        + "amount,total_amount,verified_amount,business_source,payment_method,salesman_code,"
                        + "warehouse_id,sales_app_status) VALUES(?,?,CURRENT_DATE,'PENDING','CUSTOMER',?,? ,?,'现金',"
                        + "?,?,0,'SALES_APP',?,?,?,?)",
                id, id, "C1", "客户一", "客户一", new BigDecimal(amount), new BigDecimal(amount),
                paymentMethod, salesmanCode, warehouseId, appStatus);
    }

    private static FieldMasker denyAllMasker() {
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.currentFieldCodes()).thenReturn(Set.of());
        return new FieldMasker(mock(SensitiveFieldRegistry.class), permissions);
    }

    private void login(String employeeId, String warehouseId) {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", warehouseId));
    }

    private void customer(String id, String name, String salesman, String code, String status,
                          String contact, String mobile, String latitude, String longitude) {
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,"
                        + "salesman_code,status,contact_name,mobile,channel_type,customer_level,"
                        + "territory,credit_limit,latitude,longitude) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                id, id, name, salesman, code, status, contact, mobile, "流通", "A", "城东",
                new BigDecimal("30000"), latitude == null ? null : new BigDecimal(latitude),
                longitude == null ? null : new BigDecimal(longitude));
    }

    private void order(String id, String customerCode, String customerName, String salesman,
                       String code, String warehouse, LocalDate billDate, String amount, String status) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,"
                        + "salesman_code,warehouse,bill_date,amount,status) VALUES(?,?,?,?,?,?,?,?,?,?)",
                id, id, customerCode, customerName, salesman, code, warehouse,
                Date.valueOf(billDate), new BigDecimal(amount), status);
    }

    private void receipt(String id, String customerCode, String customerName, String warehouse,
                         String salesman, String code, String status, String signStatus,
                         LocalDate signDate, String signAmount) {
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,customer_code,"
                        + "customer_name,warehouse,receipt_date,status,sign_status,sign_time,sign_amount,"
                        + "salesman,salesman_code) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                id, id, "OUT-" + id, customerCode, customerName, warehouse, Date.valueOf(signDate),
                status, signStatus, Timestamp.valueOf(signDate.atTime(12, 0)),
                new BigDecimal(signAmount), salesman, code);
    }

    private void returnInbound(String id, String customerCode, String customerName, String warehouse,
                               String applySalesman, String applyCode, String inboundCode,
                               LocalDate billDate, String amount, String status, boolean stockUpdated) {
        jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,customer_code,customer_name,"
                        + "warehouse,bill_date,amount,status,salesman,salesman_code) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?)",
                "A" + id, "A" + id, customerCode, customerName, warehouse, Date.valueOf(billDate),
                new BigDecimal(amount), status, applySalesman, applyCode);
        jdbc.update("INSERT INTO sales_return_inbound(inbound_id,inbound_no,source_apply_no,customer_code,"
                        + "customer_name,warehouse,bill_date,amount,status,stock_updated,salesman_code) "
                        + "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                id, id, "A" + id, customerCode, customerName, warehouse, Date.valueOf(billDate),
                new BigDecimal(amount), status, stockUpdated, inboundCode);
    }

    private void ar(String id, String sourceReceipt, String customer, String salesman,
                    String code, String balance, LocalDate dueDate) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,"
                        + "ar_amount,received_amount,unreceived_amount,due_date,status) "
                        + "VALUES(?,?,?,?,?,?,?,0,?,?,'UNVERIFIED')",
                id, id, sourceReceipt, customer, salesman, code, new BigDecimal(balance),
                new BigDecimal(balance), Date.valueOf(dueDate));
    }

    private void reconcile(String id, String arNo, LocalDate receiptDate, String amount) {
        jdbc.update("INSERT INTO fin_reconcile_record(record_id,receipt_no,receipt_date,business_no,"
                        + "business_type,counterparty_type,counterparty_code,counterparty_name,"
                        + "reconcile_amount,ar_no) VALUES(?,?,?,?,?,?,?,?,?,?)",
                id, "PAY-" + id, Date.valueOf(receiptDate), arNo, "SALES_RECEIPT", "CUSTOMER",
                "C1", "客户一", new BigDecimal(amount), arNo);
    }

    private static PageRequest request(int pageNo, int pageSize, Map<String, Object> filters) {
        return new PageRequest(pageNo, pageSize, null, null, filters);
    }
}
