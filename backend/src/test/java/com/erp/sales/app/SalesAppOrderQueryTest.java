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

/** 订单列表/详情使用真实全量迁移，验证状态、履约关联、归属与递归脱敏。 */
class SalesAppOrderQueryTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final LocalDate DAY = LocalDate.of(2026, 10, 31);

    private JdbcTemplate jdbc;
    private SalesAppOrderQueryService orders;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_order_query_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code,status,"
                + "shipping_address) VALUES('C1','C1','客户一','张三','S001','NORMAL','上海市世纪大道 1 号'),"
                + "('C2','C2','客户二','李四','S002','NORMAL','城南路 2 号')");
        orders = service(mock(FieldMasker.class));
        login("E1", "W1");
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void pageUsesSnapshotOwnershipWarehouseFiltersAndRealStatusCounts() {
        order("O1", "C1", "客户一", "S001", "华东仓", "PENDING", "SELF_PICKUP", "100", 8);
        order("O2", "C1", "客户一", "S001", "华东仓", "APPROVED", "DELIVERY", "200", 9);
        order("O3", "C1", "客户一", "S001", "华东仓", "APPROVED", "DELIVERY", "300", 10);
        outbound("OB3", "O3", "APPROVED", "DELIVERY");
        receipt("R3", "OB3", "O3", "部分拒收", null, "DELIVERY", "180", "120");
        order("O4", "C1", "客户一", "S001", "华东仓", "APPROVED", "DELIVERY", "400", 11);
        outbound("OB4", "O4", "APPROVED", "DELIVERY");
        receipt("R4", "OB4", "O4", "待签收", "DELIVERING", "DELIVERY", "0", "0");
        order("O5", "C1", "客户一", "S001", "华东仓", "APPROVED", "SELF_PICKUP", "500", 12);
        outbound("OB5", "O5", "APPROVED", "SELF_PICKUP");
        receipt("R5", "OB5", "O5", "待签收", "UNDISPATCHED", "SELF_PICKUP", "0", "0");
        order("O6", "C1", "客户一", "S001", "华东仓", "APPROVED", "DELIVERY", "600", 13);
        outbound("OB6", "O6", "APPROVED", "DELIVERY");
        receipt("R6", "OB6", "O6", "已签收", "COMPLETED", "DELIVERY", "600", "0");
        order("O7", "C1", "客户一", "S001", "华东仓", "CLOSED", "DELIVERY", "700", 14);
        order("O8", "C1", "客户一", "S001", "城南仓", "PENDING", "DELIVERY", "800", 15);
        order("O9", "C2", "客户二", "S002", "华东仓", "PENDING", "DELIVERY", "900", 16);
        order("O10", "C1", "客户一", null, "华东仓", "PENDING", "DELIVERY", "110", 17);
        order("O11", "C1", "客户一", "S001", "华东仓", "APPROVED", "DELIVERY", "1000", 18);
        outbound("OB11", "O11", "APPROVED", "DELIVERY");
        receipt("R11", "OB11", "O11", "全部拒收", "COMPLETED", "DELIVERY", "0", "1000");

        PageResult<Map<String, Object>> all = orders.page(request(Map.of()));
        assertThat(all.total()).isEqualTo(9);
        assertThat(all.records()).extracting(row -> row.get("orderNo"))
                .doesNotContain("O8", "O9");
        assertThat(all.summary().get("statusCounts")).isInstanceOf(Map.class);
        @SuppressWarnings("unchecked")
        Map<String, Long> counts = (Map<String, Long>) all.summary().get("statusCounts");
        assertThat(counts).containsEntry("PENDING", 2L).containsEntry("WAIT_SHIP", 1L)
                .containsEntry("PARTIAL_REJECT", 1L).containsEntry("DELIVERING", 1L)
                .containsEntry("WAIT_SIGN", 1L).containsEntry("SIGNED", 1L)
                .containsEntry("CANCELLED", 1L).containsEntry("REJECTED", 1L);
        assertThat(orders.page(request(Map.of("quick", "WAIT_SHIP"))).records())
                .extracting(row -> row.get("orderNo")).containsExactlyInAnyOrder("O2", "O5");
        assertThat(orders.page(request(Map.of("quick", "SIGNED"))).records())
                .extracting(row -> row.get("orderNo")).containsExactlyInAnyOrder("O3", "O6");
        assertThat(orders.page(request(Map.of("keyword", "O6"))).records())
                .extracting(row -> row.get("orderNo")).containsExactly("O6");
        assertThat(orders.page(request(Map.of("customerCode", "C1", "dateFrom", "2026-10-31",
                "dateTo", "2026-10-31"))).total()).isEqualTo(9);
        assertThat(orders.page(request(Map.of("dateFrom", "2026-11-01"))).total()).isZero();
        assertThatThrownBy(() -> orders.page(request(Map.of("quick", "UNKNOWN"))))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不支持");
        assertThatThrownBy(() -> orders.detail("O8")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不属于当前业务员");
        assertThatThrownBy(() -> orders.detail("O9")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不属于当前业务员");

        // 客户改派不改写历史单据快照归属。
        jdbc.update("UPDATE base_customer SET salesman='李四',salesman_code='S002' WHERE customer_code='C1'");
        assertThat(orders.detail("O1").get("salesmanCode")).isEqualTo("S001");
        // 空编号历史行仅允许全量人员档案同名恰好一条时回退姓名。
        assertThat(orders.detail("O10").get("orderNo")).isEqualTo("O10");
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E3','S003','张三','NORMAL')");
        assertThatThrownBy(() -> orders.detail("O10")).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("不属于当前业务员");
    }

    @Test
    void deliveryDetailAggregatesDispatchRejectReturnByGoodsAndPaymentWithoutLeakingMaskedAmounts() {
        order("D1", "C1", "客户一", "S001", "华东仓", "APPROVED", "DELIVERY", "300", 8);
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,"
                + "unit_level,convert_qty,qty,base_qty,price,amount) VALUES('DD1','D1','G1','饮用水','箱',"
                + "2,24,2,48,150,300)");
        outbound("OB-D1", "D1", "APPROVED", "DELIVERY");
        receipt("R-D1", "OB-D1", "D1", "部分拒收", "DELIVERING", "DELIVERY", "180", "120");
        jdbc.update("INSERT INTO tms_dispatch(dispatch_id,dispatch_no,dispatch_date,status,driver_name,"
                + "arrange_time,depart_time) VALUES('DP1','DD202610310001',?,'DEPARTED','王司机',?,?)",
                Date.valueOf(DAY), Timestamp.valueOf(DAY.atTime(10, 0)), Timestamp.valueOf(DAY.atTime(11, 0)));
        jdbc.update("UPDATE sales_receipt SET dispatch_id='DP1' WHERE receipt_no='R-D1'");
        jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,source_outbound_no,customer_code,"
                + "customer_name,warehouse,bill_date,amount,return_amount,return_reason,status,create_time) "
                + "VALUES('RA1','RA1',NULL,'C1','客户一','华东仓',?,30,20,'破损','INBOUNDED',?)",
                Date.valueOf(DAY), Timestamp.valueOf(DAY.atTime(14, 0)));
        jdbc.update("INSERT INTO sales_return_apply_detail(detail_id,apply_id,return_mode,goods_code,goods_name,"
                + "unit_name,qty,price,amount,source_outbound_no) VALUES('RAD1','RA1','BY_GOODS','G1','饮用水',"
                + "'瓶',2,10,20,'OB-D1')");
        jdbc.update("INSERT INTO sales_return_inbound(inbound_id,inbound_no,source_apply_no,customer_code,"
                + "customer_name,warehouse,bill_date,amount,status,stock_updated,audit_time) "
                + "VALUES('RI1','RI1','RA1','C1','客户一','华东仓',?,20,'APPROVED',TRUE,?)",
                Date.valueOf(DAY), Timestamp.valueOf(DAY.atTime(16, 0)));
        jdbc.update("INSERT INTO fin_ar(ar_id,ar_no,source_bill,customer,salesman,salesman_code,ar_amount,"
                + "received_amount,unreceived_amount,due_date,status) VALUES('AR1','AR1','R-D1','客户一',"
                + "'张三','S001',180,60,120,?,'VERIFIED')", Date.valueOf(DAY.plusDays(7)));
        jdbc.update("INSERT INTO fin_reconcile_record(record_id,receipt_no,receipt_date,business_no,business_type,"
                + "counterparty_type,reconcile_amount,ar_no,created_at) VALUES('RR1','PAY1',?,'AR1',"
                + "'SALES_RECEIPT','CUSTOMER',60,'AR1',?)", Date.valueOf(DAY), Timestamp.valueOf(DAY.atTime(17, 0)));
        jdbc.update("INSERT INTO base_customer_address(address_id,customer_code,detail_address,province,city,"
                + "district,is_default) VALUES('A1','C1','世纪大道 1 号','上海市','上海市','浦东新区',1)");

        Map<String, Object> detail = orders.detail("D1");
        assertThat(detail).containsEntry("progressCode", "PARTIAL_REJECT")
                .containsEntry("progressText", "部分签收，部分拒收")
                .containsEntry("address", "上海市上海市浦东新区世纪大道 1 号");
        assertThat((List<?>) detail.get("details")).hasSize(1);
        assertThat((List<?>) detail.get("outbounds")).hasSize(1);
        assertThat((List<?>) detail.get("shipments")).hasSize(1);
        List<Map<String, Object>> returns = (List<Map<String, Object>>) detail.get("returns");
        assertThat(returns).hasSize(1);
        assertThat((BigDecimal) returns.get(0).get("requestedAmount")).isEqualByComparingTo("30");
        assertThat((BigDecimal) returns.get(0).get("returnAmount")).isEqualByComparingTo("20");
        assertThat(returns.get(0).get("inboundTime")).isEqualTo("2026-10-31T16:00");
        List<Map<String, Object>> receivables = (List<Map<String, Object>>) detail.get("receivables");
        assertThat(receivables).hasSize(1);
        assertThat((List<?>) receivables.get(0).get("reconciliations")).hasSize(1);
        assertThat(timelineCodes(detail)).contains("SUBMITTED", "APPROVED", "OUTBOUND_CREATED",
                "OUTBOUND_APPROVED", "DISPATCHED", "DEPARTED", "SIGNED", "RETURN_APPLIED",
                "RETURN_INBOUNDED", "RECONCILED");
        assertThat(timelineCodes(detail)).doesNotContain("DISPATCH", "SIGN");

        SalesAppOrderQueryService maskedOrders = service(denyAllMasker());
        Map<String, Object> masked = maskedOrders.detail("D1");
        assertThat(masked).containsEntry("amount", null).containsEntry("paidAmount", null);
        assertThat(((List<Map<String, Object>>) masked.get("details")).get(0))
                .containsEntry("price", null).containsEntry("amount", null);
        assertThat(((List<Map<String, Object>>) masked.get("shipments")).get(0))
                .containsEntry("signAmount", null).containsEntry("rejectAmount", null);
        assertThat(((List<Map<String, Object>>) masked.get("returns")).get(0))
                .containsEntry("requestedAmount", null).containsEntry("returnAmount", null);
        assertThat(((List<Map<String, Object>>) masked.get("receivables")).get(0))
                .containsEntry("arAmount", null).containsEntry("unreceivedAmount", null);
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> timeline = (List<Map<String, Object>>) masked.get("timeline");
        assertThat(timeline).allSatisfy(event -> assertThat(String.valueOf(event.get("subtitle")))
                .doesNotContain("¥").doesNotContain("60.00").doesNotContain("180.00"));
        assertThat(maskedOrders.page(request(Map.of())).records().get(0)).containsEntry("amount", null);
    }

    @Test
    void selfPickupSkipsTmsAndWaitsForCustomerSignature() {
        order("S1", "C1", "客户一", "S001", "华东仓", "APPROVED", "SELF_PICKUP", "88", 8);
        outbound("OB-S1", "S1", "APPROVED", "SELF_PICKUP");
        receipt("R-S1", "OB-S1", "S1", "待签收", "UNDISPATCHED", "SELF_PICKUP", "0", "0");

        Map<String, Object> detail = orders.detail("S1");
        assertThat(detail).containsEntry("progressCode", "WAIT_SIGN")
                .containsEntry("progressText", "备货完成，等待客户自提签收");
        assertThat(timelineCodes(detail)).contains("OUTBOUND_APPROVED", "SIGN")
                .doesNotContain("DISPATCH", "DISPATCHED", "DEPARTED");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> timeline = (List<Map<String, Object>>) detail.get("timeline");
        assertThat(timeline).anySatisfy(event -> {
            assertThat(event.get("code")).isEqualTo("SIGN");
            assertThat(event.get("state")).isEqualTo("CURRENT");
            assertThat(event.get("subtitle")).isEqualTo("自提单不进入 TMS 派单");
        });
        assertThat(timeline).allSatisfy(event -> assertThat(String.valueOf(event.get("title")))
                .doesNotContain("等待配送调度"));
    }

    @Test
    void allowedActionsFollowRealStatusAndFulfillment() {
        order("A1", "C1", "客户一", "S001", "华东仓", "PENDING", "SELF_PICKUP", "100", 8);
        order("A2", "C1", "客户一", "S001", "华东仓", "APPROVED", "SELF_PICKUP", "200", 9);
        order("A3", "C1", "客户一", "S001", "华东仓", "CLOSED", "SELF_PICKUP", "300", 10);
        order("A4", "C1", "客户一", "S001", "华东仓", "PENDING", "SELF_PICKUP", "400", 11);
        outbound("OB-A4", "A4", "PENDING", "SELF_PICKUP");

        // PENDING 无出库：可改可撤
        Map<String, Object> pending = orders.detail("A1");
        assertAction(pending, "COPY", true, null);
        assertAction(pending, "EDIT", true, null);
        assertAction(pending, "CANCEL", true, null);
        assertAction(pending, "CHANGE_OR_CANCEL", true, null);
        // APPROVED 无出库：不可改、可撤
        Map<String, Object> approved = orders.detail("A2");
        assertAction(approved, "EDIT", false, "仅待审核订单可修改");
        assertAction(approved, "CANCEL", true, null);
        assertAction(approved, "CHANGE_OR_CANCEL", true, null);
        // CLOSED：改撤全禁，弹层入口给出合并原因
        Map<String, Object> closed = orders.detail("A3");
        assertAction(closed, "EDIT", false, "仅待审核订单可修改");
        assertAction(closed, "CANCEL", false, "当前状态不允许撤销");
        assertAction(closed, "CHANGE_OR_CANCEL", false, "仅待审核订单可修改；当前状态不允许撤销");
        // PENDING 但已有出库单：履约已启动，改撤全禁
        Map<String, Object> fulfilled = orders.detail("A4");
        assertAction(fulfilled, "EDIT", false, "订单已生成出库单，不允许修改");
        assertAction(fulfilled, "CANCEL", false, "订单已生成出库单或发货单，不允许撤销");
        assertAction(fulfilled, "CHANGE_OR_CANCEL", false,
                "订单已生成出库单，不允许修改；订单已生成出库单或发货单，不允许撤销");
    }

    @SuppressWarnings("unchecked")
    private static void assertAction(Map<String, Object> detail, String code, boolean enabled, String reason) {
        Map<String, Object> action = ((List<Map<String, Object>>) detail.get("allowedActions")).stream()
                .filter(a -> code.equals(a.get("code"))).findFirst().orElseThrow();
        assertThat(action.get("enabled")).isEqualTo(enabled);
        if (reason == null) {
            assertThat(action).doesNotContainKey("reason");
        } else {
            assertThat(action.get("reason")).isEqualTo(reason);
        }
    }

    private SalesAppOrderQueryService service(FieldMasker masker) {
        return new SalesAppOrderQueryService(jdbc, new SalesAppContext(jdbc),
                new DataScopeService(jdbc), masker);
    }

    private void order(String id, String customerCode, String customerName, String salesmanCode,
                       String warehouse, String status, String deliveryType, String amount, int hour) {
        String salesman = salesmanCode == null ? "张三" : "S002".equals(salesmanCode) ? "李四" : "张三";
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,salesman_code,"
                + "warehouse,bill_date,amount,status,delivery_type,creator_name,create_time,audit_time,audit_user) "
                + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", id, id, customerCode, customerName, salesman, salesmanCode,
                warehouse, Date.valueOf(DAY), new BigDecimal(amount), status, deliveryType, "张三",
                Timestamp.valueOf(DAY.atTime(hour, 0)),
                "PENDING".equals(status) ? null : Timestamp.valueOf(DAY.atTime(hour, 20)),
                "PENDING".equals(status) ? null : "内勤");
    }

    private void outbound(String id, String orderNo, String status, String deliveryType) {
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,bill_date,"
                + "qty,amount,status,created_at,delivery_type,salesman,salesman_code) "
                + "VALUES(?,?,?,'客户一','华东仓',?,2,300,?,?,?,'张三','S001')", id, id, orderNo,
                Date.valueOf(DAY), status, Timestamp.valueOf(DAY.atTime(9, 0)), deliveryType);
    }

    private void receipt(String id, String outboundNo, String orderNo, String signStatus,
                         String dispatchStatus, String deliveryType, String signAmount, String rejectAmount) {
        boolean signed = !"待签收".equals(signStatus);
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,source_order_no,"
                + "customer_code,customer_name,warehouse,receipt_date,deliver_amount,sign_amount,reject_amount,"
                + "sign_status,sign_time,sign_user,status,ar_status,receive_status,dispatch_status,create_time,"
                + "delivery_type,salesman,salesman_code) VALUES(?,?,?,?,'C1','客户一','华东仓',?,300,?,?,?,?,?,"
                + "'APPROVED','已生成','部分收款',?,?,?,'张三','S001')", id, id, outboundNo, orderNo,
                Date.valueOf(DAY), new BigDecimal(signAmount), new BigDecimal(rejectAmount), signStatus,
                signed ? Timestamp.valueOf(DAY.atTime(15, 0)) : null, signed ? "客户签收人" : null,
                dispatchStatus, Timestamp.valueOf(DAY.atTime(9, 30)), deliveryType);
    }

    @SuppressWarnings("unchecked")
    private static List<String> timelineCodes(Map<String, Object> detail) {
        return ((List<Map<String, Object>>) detail.get("timeline")).stream()
                .map(event -> String.valueOf(event.get("code"))).toList();
    }

    private static PageRequest request(Map<String, Object> filters) {
        return new PageRequest(1, 20, null, null, filters);
    }

    private static FieldMasker denyAllMasker() {
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.currentFieldCodes()).thenReturn(Set.of());
        return new FieldMasker(mock(SensitiveFieldRegistry.class), permissions);
    }

    private static void login(String employeeId, String warehouseId) {
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", employeeId,
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", warehouseId));
    }
}
