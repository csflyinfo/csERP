package com.erp.report;

import com.erp.common.security.CurrentUser;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.finance.account.CustomerAccountService;
import com.erp.report.common.ReportCamel;
import com.erp.report.common.ReportQueryRequest;
import com.erp.report.dws.SalesDwsService;
import com.erp.report.finance.ArAgingDefinition;
import com.erp.report.finance.CustomerArSummaryDefinition;
import com.erp.report.meta.Plan;
import com.erp.report.meta.ReportDefinition;
import com.erp.report.sales.SalesGoodsSummaryDefinition;
import com.erp.report.sales.SalesMoveDetailDefinition;
import com.erp.report.sales.SalesmanSummaryDefinition;
import com.erp.system.OperationLogService;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.Mockito.mock;

/** V137 报表与客户账户归属：真实全量迁移后的 H2 行为测试。 */
class ReportSalesmanOwnershipTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private DataScopeService dataScope;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:rpt_sales_owner_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        dataScope = new DataScopeService(jdbc);
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void arReportsFollowSourceChainAndRestrictedSalesmanScope() {
        employee("E1", "E001", "业务员一", "销售一部", "上级甲");
        employee("E2", "E002", "当前负责人", "销售二部", "上级乙");
        // 发货头没有归属、甚至没有订单号：必须沿出库单找到原订单，而非取客户当前负责人。
        seedSale("1", "C001", "E001", "开单时姓名", "E002", "当前负责人", "100", false);
        insertAr("AR1", "SR1", "100", "30", "70");
        reconcile("RR1", "AR1", "30");

        loginSelf("U1", "E1", "业务员一");
        Map<String, Object> dwd = ReportCamel.camelize(jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM v_rpt_ar_bill WHERE ar_no='AR1'"));
        assertThat(dwd).containsEntry("salesman", "业务员一").containsEntry("salesmanCode", "E001");

        Map<String, Object> agingBody = rangeBody();
        agingBody.put("filters", Map.of("viewMode", "bill", "includeSettled", "1", "cutoff", "2026-09-30"));
        List<Map<String, Object>> aging = query(new ArAgingDefinition(dataScope), agingBody);
        assertThat(aging).hasSize(1);
        assertThat(aging.get(0)).containsEntry("arNo", "AR1").containsEntry("salesman", "业务员一");
        assertThat(bd(aging.get(0).get("receivedAmount"))).isEqualByComparingTo("30");

        Map<String, Object> arBody = rangeBody();
        arBody.put("filters", Map.of("includeSettled", "1"));
        List<Map<String, Object>> customerAr = query(new CustomerArSummaryDefinition(dataScope), arBody);
        assertThat(customerAr).hasSize(1);
        assertThat(customerAr.get(0)).containsEntry("customerCode", "C001")
                .containsEntry("salesman", "业务员一");
        assertThat(bd(customerAr.get(0).get("newAmount"))).isEqualByComparingTo("100");
        assertThat(bd(customerAr.get(0).get("receivedAmount"))).isEqualByComparingTo("30");

        // 客户现在已转给 E002，也不能让 E002 看到 E001 的历史应收。
        loginSelf("U2", "E2", "当前负责人");
        assertThat(query(new ArAgingDefinition(dataScope), agingBody)).isEmpty();
        assertThat(query(new CustomerArSummaryDefinition(dataScope), arBody)).isEmpty();
    }

    @Test
    void salesDwdAndDefaultWindowUseTheSameHistoricalOwner() {
        employee("E1", "E001", "业务员一", "销售一部", "上级甲");
        employee("E2", "E002", "当前负责人", "销售二部", "上级乙");
        seedSale("1", "C001", "E001", "开单时姓名", "E002", "当前负责人", "100", true);
        loginSelf("U1", "E1", "业务员一");

        List<Map<String, Object>> dwd = ReportCamel.camelize(jdbc.queryForList(
                "SELECT bill_no,salesman,salesman_code,amount FROM v_rpt_sales_detail ORDER BY bill_no"));
        assertThat(dwd).hasSize(2);
        assertThat(dwd).allSatisfy(row -> {
            assertThat(row).containsEntry("salesman", "业务员一").containsEntry("salesmanCode", "E001");
        });

        SalesMoveDetailDefinition definition = new SalesMoveDetailDefinition(dataScope);
        ReportQueryRequest defaultReq = ReportQueryRequest.from(rangeBody());
        Plan windowPlan = definition.build(defaultReq);
        assertThat(windowPlan.customPageSql).isNotNull();
        Long count = jdbc.queryForObject(windowPlan.customPageSql.countSql(), Long.class,
                windowPlan.customPageSql.countArgs().toArray());
        assertThat(count).isEqualTo(2);
        List<Map<String, Object>> window = ReportCamel.camelize(jdbc.queryForList(
                windowPlan.customPageSql.listSql(0, 20),
                windowPlan.customPageSql.listArgs(0, 20).toArray()));

        Map<String, Object> sortedBody = rangeBody();
        sortedBody.put("sortField", "amount");
        sortedBody.put("sortOrder", "desc");
        List<Map<String, Object>> view = query(definition, sortedBody);
        assertThat(window).hasSize(2);
        assertThat(byBill(window)).isEqualTo(byBill(view));
        assertThat(byBill(window).get("SR1")).containsEntry("salesman", "业务员一");
        assertThat(bd(byBill(window).get("RI1").get("amount"))).isEqualByComparingTo("-40");

        loginSelf("U2", "E2", "当前负责人");
        Plan otherPlan = definition.build(ReportQueryRequest.from(rangeBody()));
        Long otherCount = jdbc.queryForObject(otherPlan.customPageSql.countSql(), Long.class,
                otherPlan.customPageSql.countArgs().toArray());
        assertThat(otherCount).isZero();
    }

    @Test
    void dwsAndSummariesGroupByCodeEvenWhenDisplayNamesAreIdentical() {
        employee("E1", "E001", "同名业务员", "销售一部", "上级甲");
        employee("E2", "E002", "同名业务员", "销售二部", "上级乙");
        seedSale("1", "C001", "E001", "同名业务员", "E002", "同名业务员", "100", false);
        seedSale("2", "C002", "E002", "同名业务员", "E001", "同名业务员", "200", false);
        insertAr("AR1", "SR1", "100", "30", "70");
        reconcile("RR1", "AR1", "30");

        int lines = new SalesDwsService(jdbc).refreshRange(
                LocalDate.of(2026, 9, 1), LocalDate.of(2026, 9, 30));
        assertThat(lines).isEqualTo(2);
        assertThat(jdbc.queryForList("SELECT DISTINCT salesman_code FROM rpt_dws_sales_d", String.class))
                .containsExactlyInAnyOrder("E001", "E002");
        assertThat(jdbc.queryForList("SELECT salesman_code FROM rpt_dws_sales_bill_d", String.class))
                .containsExactlyInAnyOrder("E001", "E002");

        Map<String, Object> goodsBody = rangeBody();
        goodsBody.put("groupBy", List.of("salesman"));
        assertThat(query(new SalesGoodsSummaryDefinition(dataScope), goodsBody)).hasSize(2);

        List<Map<String, Object>> summary = query(new SalesmanSummaryDefinition(dataScope), rangeBody());
        assertThat(summary).hasSize(2);
        Map<String, Map<String, Object>> byDepartment = new LinkedHashMap<>();
        summary.forEach(row -> byDepartment.put(String.valueOf(row.get("department")), row));
        assertThat(byDepartment).containsOnlyKeys("销售一部", "销售二部");
        assertThat(byDepartment.get("销售一部")).containsEntry("parentSalesman", "上级甲");
        assertThat(bd(byDepartment.get("销售一部").get("signedAmount"))).isEqualByComparingTo("100");
        assertThat(bd(byDepartment.get("销售一部").get("receivedAmount"))).isEqualByComparingTo("30");
        assertThat(bd(byDepartment.get("销售一部").get("arBalance"))).isEqualByComparingTo("70");
        assertThat(bd(byDepartment.get("销售二部").get("signedAmount"))).isEqualByComparingTo("200");
        assertThat(bd(byDepartment.get("销售二部").get("receivedAmount"))).isEqualByComparingTo("0");
    }

    @Test
    void onlyUniqueLegacyNamesRecoverCodesInReportViews() {
        employee("E1", "E001", "唯一历史", "销售一部", "上级甲");
        employee("E2", "E002", "重名历史", "销售二部", "上级乙");
        employee("E3", "E003", "重名历史", "销售三部", "上级丙");
        seedSale("U", "C001", null, "唯一历史", null, null, "100", false);
        seedSale("D", "C002", null, "重名历史", null, null, "200", false);

        Map<String, Object> unique = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM v_rpt_sales_receipt_owner WHERE receipt_no='SRU'");
        assertThat(unique.get("SALESMAN_CODE")).isEqualTo("E001");
        Map<String, Object> ambiguous = jdbc.queryForMap(
                "SELECT salesman,salesman_code FROM v_rpt_sales_receipt_owner WHERE receipt_no='SRD'");
        assertThat(ambiguous.get("SALESMAN")).isEqualTo("重名历史");
        assertThat(ambiguous.get("SALESMAN_CODE")).isEqualTo("");
    }

    @Test
    void customerAccountRefreshesCurrentCodeWithoutClearingBalances() {
        employee("E1", "E001", "业务员一", "销售一部", "上级甲");
        employee("E2", "E002", "业务员二", "销售二部", "上级乙");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code) "
                + "VALUES('C1','C001','客户一','业务员二','E002')");
        jdbc.update("INSERT INTO fin_customer_account(customer_code,customer_name,salesman,salesman_code,"
                + "ar_balance,advance_balance) VALUES('C001','旧客户名','业务员一','E001',88,22)");
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,ar_amount,received_amount,"
                + "unreceived_amount,created_at) VALUES('AR1','AR001','QCAR-OPEN1','客户一',88,0,88,'2026-09-01')");
        jdbc.update("INSERT INTO fin_customer_account_flow(flow_id,customer_code,customer_name,account_type,"
                + "biz_type,increase_amount,decrease_amount,balance_after,post_date,occurred_at,biz_key) "
                + "VALUES('CAF1','C001','客户一','ADVANCE','ADV_OPENING',22,0,22,'2026-09-01','2026-09-01','ADVO:TEST')");
        CustomerAccountService accounts = new CustomerAccountService(jdbc, mock(OperationLogService.class));

        accounts.ensureAccount("C001");
        Map<String, Object> ensured = jdbc.queryForMap("SELECT * FROM fin_customer_account WHERE customer_code='C001'");
        assertThat(ensured.get("SALESMAN")).isEqualTo("业务员二");
        assertThat(ensured.get("SALESMAN_CODE")).isEqualTo("E002");
        assertThat((BigDecimal) ensured.get("AR_BALANCE")).isEqualByComparingTo("88");
        assertThat((BigDecimal) ensured.get("ADVANCE_BALANCE")).isEqualByComparingTo("22");

        jdbc.update("UPDATE base_customer SET salesman='业务员一',salesman_code='E001' WHERE customer_code='C001'");
        Map<String, Object> repaired = accounts.repair("");
        assertThat((List<?>) repaired.get("mismatches")).isEmpty();
        Map<String, Object> afterRepair = jdbc.queryForMap(
                "SELECT * FROM fin_customer_account WHERE customer_code='C001'");
        assertThat(afterRepair.get("SALESMAN")).isEqualTo("业务员一");
        assertThat(afterRepair.get("SALESMAN_CODE")).isEqualTo("E001");
        assertThat((BigDecimal) afterRepair.get("AR_BALANCE")).isEqualByComparingTo("88");
        assertThat((BigDecimal) afterRepair.get("ADVANCE_BALANCE")).isEqualByComparingTo("22");
    }

    private List<Map<String, Object>> query(ReportDefinition definition, Map<String, Object> body) {
        Plan plan = definition.build(ReportQueryRequest.from(body));
        assertThat(plan.denyAll).isFalse();
        String sql = plan.detailSelect + " " + plan.fromWhere + " " + plan.groupBy + " " + plan.defaultOrder;
        return ReportCamel.camelize(jdbc.queryForList(sql, plan.args.toArray()));
    }

    private static Map<String, Map<String, Object>> byBill(List<Map<String, Object>> rows) {
        Map<String, Map<String, Object>> result = new LinkedHashMap<>();
        rows.forEach(row -> result.put(String.valueOf(row.get("billNo")), row));
        return result;
    }

    private static Map<String, Object> rangeBody() {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("dateRange", Map.of("startDate", "2026-09-01", "endDate", "2026-09-30"));
        body.put("pageNo", 1);
        body.put("pageSize", 100);
        return body;
    }

    private void loginSelf(String userId, String employeeId, String name) {
        CurrentUser.set(CurrentUser.of(userId, userId, name, employeeId,
                Set.of("SALES_ROLE"), "SALES_ROLE", "ERP", null));
        String roleId = "ROLE_" + userId;
        jdbc.update("INSERT INTO sys_role_runtime(role_id,role_code,role_name,status) VALUES(?,?,?,'NORMAL')",
                roleId, roleId, "业务员");
        jdbc.update("INSERT INTO sys_user_role_rel(id,user_id,role_id) VALUES(?,?,?)",
                "UR_" + userId, userId, roleId);
        jdbc.update("INSERT INTO sys_role_data_scope(id,role_id,scope_type,scope_value) VALUES(?,?,'SALESMAN','SELF')",
                "DS_" + userId, roleId);
    }

    private void employee(String id, String code, String name, String department, String parent) {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,department,parent_salesman,status) "
                + "VALUES(?,?,?,?,?,'NORMAL')", id, code, name, department, parent);
    }

    /** 发货头故意留空归属；withOrderNo=false 时还留空发货头订单号，测试出库→订单追溯。 */
    private void seedSale(String key, String customerCode, String ownerCode, String ownerName,
                          String currentCode, String currentName, String amount, boolean withReturn) {
        String customerName = "客户" + key;
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code) "
                + "VALUES(?,?,?,?,?)", "C" + key, customerCode, customerName, currentName, currentCode);
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer,salesman,salesman_code,warehouse,bill_date,amount,status) "
                + "VALUES(?,?,?,?,?,'一仓','2026-09-09',?,'APPROVED')",
                "O" + key, "SO" + key, customerName, ownerName, ownerCode, new BigDecimal(amount));
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,bill_date,amount,status) "
                + "VALUES(?,?,?,?,'一仓','2026-09-10',?,'APPROVED')",
                "OB" + key, "OB" + key, "SO" + key, customerName, new BigDecimal(amount));
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,source_order_no,customer_code,"
                + "customer_name,warehouse,receipt_date,status,sign_status,sign_time,biz_type) "
                + "VALUES(?,?,?,NULL,?,?,'一仓','2026-09-10','APPROVED','已签收','2026-09-10 12:00:00','NORMAL')",
                "R" + key, "SR" + key, "OB" + key, customerCode, customerName);
        jdbc.update("INSERT INTO sales_receipt_detail(detail_id,receipt_id,goods_code,goods_name,unit_name,"
                + "qty,signed_qty,sign_amount) VALUES(?,?,'G001','商品一','瓶',2,2,?)",
                "RD" + key, "R" + key, new BigDecimal(amount));
        if (withReturn) {
            jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,source_outbound_no,customer_code,customer_name,"
                    + "warehouse,bill_date,status) VALUES('RA1','RA1','OB1','C001',?,'一仓','2026-09-11','INBOUNDED')",
                    customerName);
            jdbc.update("INSERT INTO sales_return_inbound(inbound_id,inbound_no,source_apply_no,customer_code,customer_name,"
                    + "warehouse,bill_date,status,stock_updated) VALUES('RI1','RI1','RA1','C001',?,'一仓',"
                    + "'2026-09-12','APPROVED',TRUE)", customerName);
            jdbc.update("INSERT INTO sales_return_inbound_detail(detail_id,inbound_id,goods_code,goods_name,unit_name,"
                    + "qty,amount,cost_amount) VALUES('RID1','RI1','G001','商品一','瓶',1,40,10)");
        }
    }

    private void insertAr(String arNo, String sourceBill, String amount, String received, String unreceived) {
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,ar_amount,received_amount,unreceived_amount,due_date,status) "
                + "VALUES(?,?,?,'客户1',?,?,?,'2026-09-20','UNVERIFIED')",
                "ID_" + arNo, arNo, sourceBill, new BigDecimal(amount), new BigDecimal(received), new BigDecimal(unreceived));
    }

    private void reconcile(String id, String arNo, String amount) {
        jdbc.update("INSERT INTO fin_reconcile_record(record_id,receipt_no,receipt_date,business_no,business_type,"
                + "counterparty_type,counterparty_code,counterparty_name,reconcile_amount,ar_no) "
                + "VALUES(?,?,'2026-09-15',?,'AR_SETTLE','CUSTOMER','C001','客户1',?,?)",
                id, "SK_" + id, arNo, new BigDecimal(amount), arNo);
    }

    private static BigDecimal bd(Object value) {
        return value == null ? BigDecimal.ZERO : new BigDecimal(String.valueOf(value));
    }
}
