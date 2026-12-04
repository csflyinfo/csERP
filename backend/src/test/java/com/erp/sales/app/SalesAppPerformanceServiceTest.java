package com.erp.sales.app;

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
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** 业绩看板（屏28）真实迁移 + H2 行为验证：四期间、环比、趋势、Top5、口径与脱敏。 */
class SalesAppPerformanceServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final LocalDate TODAY = LocalDate.of(2026, 10, 31);

    private JdbcTemplate jdbc;
    private SalesAppPerformanceService performance;
    private SalesAppDashboardService dashboard;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_perf_" + DB_SEQ.incrementAndGet()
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
        performance = new SalesAppPerformanceService(jdbc, context, dataScope, mock(FieldMasker.class));
        SalesVisitPlanService visitPlans = mock(SalesVisitPlanService.class);
        when(visitPlans.todayCounts()).thenReturn(Map.of());
        dashboard = new SalesAppDashboardService(jdbc, context, dataScope, mock(FieldMasker.class),
                visitPlans);
        login("E1", "W1");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void monthSummaryMatchesDashboardAndExposesEqualLengthPreviousWindow() {
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("O2", "C1", "客户一", "张三", "S001", "华东仓", TODAY.minusDays(3), "50", "APPROVED");
        order("O3", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "20", "PENDING");
        order("O4", "C1", "客户一", "张三", "S001", "华东仓", TODAY.minusMonths(1), "70", "APPROVED");
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "200");
        receipt("R2", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "部分拒收", TODAY, "50");
        receipt("R3", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "全部拒收", TODAY, "999");
        receipt("R4", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2026, 8, 20), "100");
        returnInbound("T1", "C1", "客户一", "华东仓", "张三", "S001", "S001", TODAY, "20", "APPROVED", true);
        returnInbound("T2", "C1", "客户一", "华东仓", "张三", "S001", "S001", TODAY, "80", "PENDING", false);
        returnInbound("T3", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                LocalDate.of(2026, 8, 20), "50", "APPROVED", true);
        ar("AR1", "R1", "客户一", "张三", "S001", "120", TODAY.minusDays(1));
        reconcile("RR1", "AR1", TODAY, "60");
        reconcile("RR2", "AR1", TODAY.minusMonths(1), "10");

        Map<String, Object> out = performance.summary("MONTH", TODAY);

        assertThat(out).containsEntry("period", "MONTH")
                .containsEntry("periodStart", "2026-10-01")
                .containsEntry("periodEnd", "2026-10-31");
        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("150.00");
        assertThat((BigDecimal) out.get("signedSales")).isEqualByComparingTo("250.00");
        assertThat((BigDecimal) out.get("returnAmount")).isEqualByComparingTo("20.00");
        assertThat((BigDecimal) out.get("netSales")).isEqualByComparingTo("230.00");
        assertThat((BigDecimal) out.get("receiptAmount")).isEqualByComparingTo("60.00");
        assertThat((BigDecimal) out.get("arBalance")).isEqualByComparingTo("120.00");
        assertThat((BigDecimal) out.get("overdueArBalance")).isEqualByComparingTo("120.00");
        @SuppressWarnings("unchecked")
        Map<String, Object> comparison = (Map<String, Object>) out.get("comparison");
        assertThat(comparison).containsEntry("previousStart", "2026-08-31")
                .containsEntry("previousEnd", "2026-09-30");
        assertThat((BigDecimal) comparison.get("previousNetSales")).isEqualByComparingTo("0.00");
        assertThat(comparison.get("growthRate")).isNull();

        // 首页本月同项相等：同一口径、同一数据
        Map<String, Object> home = dashboard.today(TODAY);
        for (String key : List.of("orderAmount", "signedSales", "returnAmount", "netSales",
                "receiptAmount", "arBalance")) {
            assertThat(out.get(key)).isEqualTo(home.get(key));
        }
    }

    @Test
    void negativeReturnArUsesApplyWarehouseAndMatchesDashboard() {
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "120");
        returnInbound("T1", "C1", "客户一", "华东仓", "张三", "S001", "S001",
                TODAY, "20", "APPROVED", true);
        returnInbound("T2", "C1", "客户一", "城南仓", "张三", "S001", "S001",
                TODAY, "900", "APPROVED", true);
        ar("AR1", "R1", "客户一", "张三", "S001", "120", TODAY.plusDays(3));
        ar("ARRET1", "AT1", "客户一", "张三", "S001", "-20", TODAY.plusDays(3));
        ar("ARRET2", "AT2", "客户一", "张三", "S001", "-900", TODAY.plusDays(3));

        Map<String, Object> out = performance.summary("MONTH", TODAY);
        Map<String, Object> home = dashboard.today(TODAY);

        assertThat((BigDecimal) out.get("arBalance")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) out.get("overdueArBalance")).isEqualByComparingTo("0.00");
        assertThat((BigDecimal) home.get("arBalance")).isEqualByComparingTo("100.00");
        assertThat(home.get("pendingArCustomer")).isEqualTo(1);
    }

    @Test
    void lastMonthUsesFullNaturalMonthsAndGrowthRate() {
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 9, 15), "100", "APPROVED");
        order("O2", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 8, 15), "60", "APPROVED");
        order("O3", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "90", "APPROVED");
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2026, 9, 20), "100");
        receipt("R2", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2026, 8, 20), "60");

        Map<String, Object> out = performance.summary("LAST_MONTH", TODAY);

        assertThat(out).containsEntry("periodStart", "2026-09-01")
                .containsEntry("periodEnd", "2026-09-30");
        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) out.get("netSales")).isEqualByComparingTo("100.00");
        @SuppressWarnings("unchecked")
        Map<String, Object> comparison = (Map<String, Object>) out.get("comparison");
        assertThat(comparison).containsEntry("previousStart", "2026-08-01")
                .containsEntry("previousEnd", "2026-08-31");
        assertThat((BigDecimal) comparison.get("previousNetSales")).isEqualByComparingTo("60.00");
        assertThat((BigDecimal) comparison.get("growthRate")).isEqualByComparingTo("0.6667");
    }

    @Test
    void quarterPeriodStartsQuarterWithEqualLengthPrevious() {
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 10, 5), "100", "APPROVED");
        order("O2", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 9, 20), "999", "APPROVED");
        order("O3", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 8, 31), "50", "APPROVED");
        order("O4", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 9, 30), "30", "APPROVED");
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2026, 10, 5), "100");
        receipt("R2", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2026, 8, 31), "50");
        receipt("R3", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2026, 9, 30), "30");

        Map<String, Object> out = performance.summary("QUARTER", TODAY);

        assertThat(out).containsEntry("periodStart", "2026-10-01")
                .containsEntry("periodEnd", "2026-10-31");
        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("100.00");
        @SuppressWarnings("unchecked")
        Map<String, Object> comparison = (Map<String, Object>) out.get("comparison");
        assertThat(comparison).containsEntry("previousStart", "2026-08-31")
                .containsEntry("previousEnd", "2026-09-30");
        assertThat((BigDecimal) comparison.get("previousNetSales")).isEqualByComparingTo("80.00");
    }

    @Test
    void yearPeriodStartsJanFirstWithEqualLengthPrevious() {
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2028, 2, 10), "100", "APPROVED");
        order("O2", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2027, 12, 20), "60", "APPROVED");
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2027, 12, 20), "60");

        Map<String, Object> out = performance.summary("YEAR", LocalDate.of(2028, 3, 15));

        assertThat(out).containsEntry("periodStart", "2028-01-01")
                .containsEntry("periodEnd", "2028-03-15");
        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("100.00");
        @SuppressWarnings("unchecked")
        Map<String, Object> comparison = (Map<String, Object>) out.get("comparison");
        assertThat(comparison).containsEntry("previousStart", "2027-10-18")
                .containsEntry("previousEnd", "2027-12-31");
        assertThat((BigDecimal) comparison.get("previousNetSales")).isEqualByComparingTo("60.00");
    }

    @Test
    void leapYearFebruaryAndMonthEndUseEqualLengthPreviousWindow() {
        // 闰年 2028-02-29 落在上一等长期间窗口内；当期 2028-03-01 ~ 2028-03-15
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2028, 3, 10), "100", "APPROVED");
        order("O2", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2028, 2, 29), "40", "APPROVED");
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                LocalDate.of(2028, 2, 29), "40");

        Map<String, Object> leap = performance.summary("MONTH", LocalDate.of(2028, 3, 15));
        assertThat(leap).containsEntry("periodStart", "2028-03-01")
                .containsEntry("periodEnd", "2028-03-15");
        @SuppressWarnings("unchecked")
        Map<String, Object> leapComparison = (Map<String, Object>) leap.get("comparison");
        assertThat(leapComparison).containsEntry("previousStart", "2028-02-15")
                .containsEntry("previousEnd", "2028-02-29");
        assertThat((BigDecimal) leapComparison.get("previousNetSales")).isEqualByComparingTo("40.00");

        // 非闰年月末：2026-02-28，上一窗口 2026-01-04 ~ 2026-01-31（28 天）
        order("O3", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 2, 20), "30", "APPROVED");
        order("O4", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 1, 20), "20", "APPROVED");
        Map<String, Object> monthEnd = performance.summary("MONTH", LocalDate.of(2026, 2, 28));
        assertThat(monthEnd).containsEntry("periodStart", "2026-02-01")
                .containsEntry("periodEnd", "2026-02-28");
        @SuppressWarnings("unchecked")
        Map<String, Object> endComparison = (Map<String, Object>) monthEnd.get("comparison");
        assertThat(endComparison).containsEntry("previousStart", "2026-01-04")
                .containsEntry("previousEnd", "2026-01-31");
    }

    @Test
    void trendFillsZeroMonthsAndTop5TiesAreStable() {
        // 趋势：5~10 月订单额，6 月无订单 → 补 0
        order("T1", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 5, 10), "100", "APPROVED");
        order("T2", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 7, 10), "60", "APPROVED");
        order("T3", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 8, 10), "80", "APPROVED");
        order("T4", "C1", "客户一", "张三", "S001", "华东仓", LocalDate.of(2026, 9, 10), "40", "APPROVED");
        order("T5", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "120", "APPROVED");
        order("T6", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "60", "APPROVED");
        order("T7", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "60", "APPROVED");

        // 本期（本月）明细：G3 120、G1 90（T6 60+T7 30）、G2 90（T7 60+T7 30）、G4 10
        orderDetail("D5", "T5", "G3", "商品丙", "90", "120");
        orderDetail("D6", "T5", "G4", "商品丁", "10", "10");
        orderDetail("D7", "T6", "G1", "商品甲", "60", "60");
        orderDetail("D8", "T7", "G1", "商品甲", "30", "30");
        orderDetail("D9", "T7", "G2", "商品乙", "60", "60");
        orderDetail("D10", "T7", "G2", "商品乙", "30", "30");

        Map<String, Object> out = performance.summary("MONTH", TODAY);

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> trend = (List<Map<String, Object>>) out.get("trend");
        assertThat(trend).hasSize(6);
        assertThat(trend).extracting(t -> t.get("month"))
                .containsExactly("2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10");
        assertThat((BigDecimal) trend.get(0).get("orderAmount")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) trend.get(1).get("orderAmount")).isEqualByComparingTo("0.00");
        assertThat((BigDecimal) trend.get(4).get("orderAmount")).isEqualByComparingTo("40.00");
        assertThat((BigDecimal) trend.get(5).get("orderAmount")).isEqualByComparingTo("240.00");

        // 商品 Top5：G3 120 > G1 90 = G2 90（并列按编码稳定）> G4 10
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> goods = (List<Map<String, Object>>) out.get("goodsTop5");
        assertThat(goods).extracting(g -> g.get("goodsCode"))
                .containsExactly("G3", "G1", "G2", "G4");
        assertThat((BigDecimal) goods.get(0).get("amount")).isEqualByComparingTo("120.00");
        assertThat((BigDecimal) goods.get(1).get("amount")).isEqualByComparingTo("90.00");
        assertThat((BigDecimal) goods.get(2).get("amount")).isEqualByComparingTo("90.00");
        assertThat((BigDecimal) goods.get(1).get("totalQty")).isEqualByComparingTo("90.00");

        // 客户 Top5：C1 240 > C2 50 = C3 50（并列按客户编码稳定）
        order("X1", "C2", "客户二", "张三", "S001", "华东仓", TODAY, "50", "APPROVED");
        order("X2", "C3", "客户三", "张三", "S001", "华东仓", TODAY, "50", "APPROVED");
        Map<String, Object> tie = performance.summary("MONTH", TODAY);
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> customers = (List<Map<String, Object>>) tie.get("customerTop5");
        assertThat(customerCodesOf(customers)).containsExactly("C1", "C2", "C3");
        assertThat((BigDecimal) customers.get(0).get("amount")).isEqualByComparingTo("240.00");
        assertThat((BigDecimal) customers.get(1).get("amount")).isEqualByComparingTo("50.00");
        assertThat((BigDecimal) customers.get(2).get("amount")).isEqualByComparingTo("50.00");
    }

    @Test
    void crossPeriodReturnAndRejectNotDoubleCountedWithNegativeNet() {
        // 上月签收本月退货：净销售按本月口径 = 本月签收 − 本月退货（跨期退货扣当期）
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "300");
        receipt("R2", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "部分拒收", TODAY, "400");
        receipt("R3", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "全部拒收", TODAY, "999");
        receipt("R4", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收",
                TODAY.minusMonths(1), "500");
        returnInbound("T1", "C1", "客户一", "华东仓", "张三", "S001", "S001", TODAY, "800", "APPROVED", true);
        returnInbound("T2", "C1", "客户一", "华东仓", "张三", "S001", "S001", TODAY, "300", "APPROVED", true);

        Map<String, Object> out = performance.summary("MONTH", TODAY);

        assertThat((BigDecimal) out.get("signedSales")).isEqualByComparingTo("700.00");
        assertThat((BigDecimal) out.get("returnAmount")).isEqualByComparingTo("1100.00");
        assertThat((BigDecimal) out.get("netSales")).isEqualByComparingTo("-400.00");
        // 全部拒收不重复扣减：999 既不进签收也不进退货
        Map<String, Object> lastMonth = performance.summary("LAST_MONTH", TODAY);
        assertThat((BigDecimal) lastMonth.get("signedSales")).isEqualByComparingTo("500.00");
        assertThat((BigDecimal) lastMonth.get("returnAmount")).isEqualByComparingTo("0.00");
        assertThat((BigDecimal) lastMonth.get("netSales")).isEqualByComparingTo("500.00");
    }

    @Test
    void ownershipWarehouseScopeAndLegacyNameFallback() {
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("O2", "C3", "历史客户", "张三", null, "华东仓", TODAY, "40", "APPROVED");
        order("O3", "C1", "客户一", "张三", "S001", "城南仓", TODAY, "800", "APPROVED");
        order("O4", "C1", "客户一", "李四", "S002", "华东仓", TODAY, "900", "APPROVED");
        receipt("R1", "C3", "历史客户", "华东仓", "张三", null, "APPROVED", "已签收", TODAY, "30");
        receipt("R2", "C1", "客户一", "华东仓", "李四", "S002", "APPROVED", "已签收", TODAY, "700");
        returnInbound("T1", "C3", "历史客户", "华东仓", "张三", null, null, TODAY, "5", "APPROVED", true);

        Map<String, Object> out = performance.summary("MONTH", TODAY);
        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("140.00");
        assertThat((BigDecimal) out.get("signedSales")).isEqualByComparingTo("30.00");
        assertThat((BigDecimal) out.get("returnAmount")).isEqualByComparingTo("5.00");

        // 历史重名：新增第二个「张三」后，空编号历史行不再回退给任何人
        jdbc.update("INSERT INTO base_employee (employee_id,employee_code,employee_name,status) "
                + "VALUES ('E3','S003','张三','NORMAL')");
        Map<String, Object> dup = performance.summary("MONTH", TODAY);
        assertThat((BigDecimal) dup.get("orderAmount")).isEqualByComparingTo("100.00");
        assertThat((BigDecimal) dup.get("signedSales")).isEqualByComparingTo("0.00");
        assertThat((BigDecimal) dup.get("returnAmount")).isEqualByComparingTo("0.00");
    }

    @Test
    void dataScopeCustomerRestrictionAppliesToSummaryAndTop5() {
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,status) "
                + "VALUES('C1','C1','客户一','NORMAL'),('C2','C2','客户二','NORMAL')");
        jdbc.update("INSERT INTO sys_role_runtime(role_id,role_code,role_name,status) "
                + "VALUES('R1','SALES_APP_ROLE','业务员','NORMAL')");
        jdbc.update("INSERT INTO sys_user_role_rel(id,user_id,role_id) VALUES('UR1','U1','R1')");
        jdbc.update("INSERT INTO sys_role_data_scope(id,role_id,scope_type,scope_value) "
                + "VALUES('DS1','R1','CUSTOMER','C2')");
        order("O1", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("O2", "C2", "客户二", "张三", "S001", "华东仓", TODAY, "60", "APPROVED");

        Map<String, Object> out = performance.summary("MONTH", TODAY);

        assertThat((BigDecimal) out.get("orderAmount")).isEqualByComparingTo("60.00");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> customers = (List<Map<String, Object>>) out.get("customerTop5");
        assertThat(customerCodesOf(customers)).containsExactly("C2");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> trend = (List<Map<String, Object>>) out.get("trend");
        assertThat((BigDecimal) trend.get(5).get("orderAmount")).isEqualByComparingTo("60.00");
    }

    @Test
    void maskingNullsAllDerivedAmountsButKeepsRanking() {
        order("M1", "C1", "客户一", "张三", "S001", "华东仓", TODAY, "100", "APPROVED");
        order("M2", "C1", "客户一", "张三", "S001", "华东仓", TODAY.minusDays(3), "50", "APPROVED");
        order("M3", "C1", "客户一", "张三", "S001", "华东仓", TODAY.minusMonths(1), "70", "APPROVED");
        orderDetail("D1", "M1", "G1", "商品甲", "10", "100");
        receipt("R1", "C1", "客户一", "华东仓", "张三", "S001", "APPROVED", "已签收", TODAY, "200");
        ar("AR1", "R1", "客户一", "张三", "S001", "120", TODAY.minusDays(1));
        reconcile("RR1", "AR1", TODAY, "60");

        SalesAppPerformanceService masked = new SalesAppPerformanceService(
                jdbc, new SalesAppContext(jdbc), new DataScopeService(jdbc), denyAllMasker());
        Map<String, Object> out = masked.summary("MONTH", TODAY);

        assertThat(out).containsEntry("orderAmount", null)
                .containsEntry("signedSales", null)
                .containsEntry("returnAmount", null)
                .containsEntry("netSales", null)
                .containsEntry("receiptAmount", null)
                .containsEntry("arBalance", null)
                .containsEntry("overdueArBalance", null);
        assertThat(out).containsEntry("periodStart", "2026-10-01")
                .containsEntry("periodEnd", "2026-10-31");
        @SuppressWarnings("unchecked")
        Map<String, Object> comparison = (Map<String, Object>) out.get("comparison");
        assertThat(comparison).containsEntry("previousStart", "2026-08-31")
                .containsEntry("previousEnd", "2026-09-30");
        assertThat(comparison).containsEntry("previousNetSales", null)
                .containsEntry("netSales", null)
                .containsEntry("growthRate", null);

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> trend = (List<Map<String, Object>>) out.get("trend");
        assertThat(trend).extracting(t -> t.get("month")).containsExactly(
                "2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10");
        assertThat(trend.get(5).get("orderAmount")).isNull();
        assertThat(trend.get(1).get("orderAmount")).isNull(); // 补 0 月也不能变成 0

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> customers = (List<Map<String, Object>>) out.get("customerTop5");
        assertThat(customerCodesOf(customers)).containsExactly("C1");
        assertThat(customers.get(0).get("customerName")).isEqualTo("客户一");
        assertThat(customers.get(0).get("amount")).isNull();
        assertThat(customers.get(0).get("orderCount")).isEqualTo(2);

        @SuppressWarnings("unchecked")
        List<Map<String, Object>> goods = (List<Map<String, Object>>) out.get("goodsTop5");
        assertThat(goods).extracting(g -> g.get("goodsCode")).containsExactly("G1");
        assertThat(goods.get(0).get("goodsName")).isEqualTo("商品甲");
        assertThat(goods.get(0).get("amount")).isNull();
        assertThat((BigDecimal) goods.get(0).get("totalQty")).isEqualByComparingTo("10.00");
    }

    @Test
    void overdueArBalanceOnlyCountsPositivePastDueWithinOwnershipWarehouseAndDataScope() {
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,status) "
                + "VALUES('C1','C1','客户一','NORMAL'),('C2','C2','客户二','NORMAL')");
        jdbc.update("INSERT INTO sys_role_runtime(role_id,role_code,role_name,status) "
                + "VALUES('R1','SALES_APP_ROLE','业务员','NORMAL')");
        jdbc.update("INSERT INTO sys_user_role_rel(id,user_id,role_id) VALUES('UR1','U1','R1')");
        jdbc.update("INSERT INTO sys_role_data_scope(id,role_id,scope_type,scope_value) "
                + "VALUES('DS1','R1','CUSTOMER','C2')");
        receipt("R-ALLOWED", "C2", "客户二", "华东仓", "张三", "S001",
                "APPROVED", "已签收", TODAY.minusDays(30), "120");
        receipt("R-SCOPE", "C1", "客户一", "华东仓", "张三", "S001",
                "APPROVED", "已签收", TODAY.minusDays(30), "500");
        receipt("R-WAREHOUSE", "C2", "客户二", "城南仓", "张三", "S001",
                "APPROVED", "已签收", TODAY.minusDays(30), "600");
        receipt("R-SALESMAN", "C2", "客户二", "华东仓", "李四", "S002",
                "APPROVED", "已签收", TODAY.minusDays(30), "700");
        ar("AR-PAST", "R-ALLOWED", "客户二", "张三", "S001", "120", TODAY.minusDays(1));
        ar("AR-TODAY", "R-ALLOWED", "客户二", "张三", "S001", "30", TODAY);
        ar("AR-FUTURE", "R-ALLOWED", "客户二", "张三", "S001", "40", TODAY.plusDays(1));
        ar("AR-NEGATIVE", "R-ALLOWED", "客户二", "张三", "S001", "-20", TODAY.minusDays(1));
        ar("AR-ZERO", "R-ALLOWED", "客户二", "张三", "S001", "0", TODAY.minusDays(1));
        ar("AR-NO-DUE", "R-ALLOWED", "客户二", "张三", "S001", "70", null);
        ar("AR-CANCELLED", "R-ALLOWED", "客户二", "张三", "S001", "90", TODAY.minusDays(1));
        jdbc.update("UPDATE fin_ar SET status='CANCELLED' WHERE ar_no='AR-CANCELLED'");
        ar("AR-SCOPE", "R-SCOPE", "客户一", "张三", "S001", "500", TODAY.minusDays(1));
        ar("AR-WAREHOUSE", "R-WAREHOUSE", "客户二", "张三", "S001", "600", TODAY.minusDays(1));
        ar("AR-SALESMAN", "R-SALESMAN", "客户二", "李四", "S002", "700", TODAY.minusDays(1));

        Map<String, Object> out = performance.summary("MONTH", TODAY);

        assertThat((BigDecimal) out.get("overdueArBalance")).isEqualByComparingTo("120.00");
        Map<String, Object> lastMonth = performance.summary("LAST_MONTH", TODAY);
        assertThat((BigDecimal) lastMonth.get("overdueArBalance")).isEqualByComparingTo("120.00");
    }

    @Test
    void invalidPeriodIsRejected() {
        assertThatThrownBy(() -> performance.summary("WEEK", TODAY))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("期间参数不合法");
    }

    private static List<String> customerCodesOf(List<Map<String, Object>> rows) {
        return rows.stream().map(r -> String.valueOf(r.get("customerCode"))).toList();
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

    private void order(String id, String customerCode, String customerName, String salesman,
                       String code, String warehouse, LocalDate billDate, String amount, String status) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,"
                        + "salesman_code,warehouse,bill_date,amount,status) VALUES(?,?,?,?,?,?,?,?,?,?)",
                id, id, customerCode, customerName, salesman, code, warehouse,
                Date.valueOf(billDate), new BigDecimal(amount), status);
    }

    private void orderDetail(String id, String orderId, String goodsCode, String goodsName,
                             String qty, String amount) {
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,"
                        + "qty,price,amount) VALUES(?,?,?,?,'箱',?,?,?)",
                id, orderId, goodsCode, goodsName, new BigDecimal(qty), new BigDecimal(amount),
                new BigDecimal(amount));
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
                new BigDecimal(balance), dueDate == null ? null : Date.valueOf(dueDate));
    }

    private void reconcile(String id, String arNo, LocalDate receiptDate, String amount) {
        jdbc.update("INSERT INTO fin_reconcile_record(record_id,receipt_no,receipt_date,business_no,"
                        + "business_type,counterparty_type,counterparty_code,counterparty_name,"
                        + "reconcile_amount,ar_no) VALUES(?,?,?,?,?,?,?,?,?,?)",
                id, "PAY-" + id, Date.valueOf(receiptDate), arNo, "SALES_RECEIPT", "CUSTOMER",
                "C1", "客户一", new BigDecimal(amount), arNo);
    }
}
