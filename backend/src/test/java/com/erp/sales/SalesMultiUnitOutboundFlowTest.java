package com.erp.sales;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.approval.ApprovalService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.finance.dayclose.BizDayCloseGuard;
import com.erp.finance.gl.GlHookService;
import com.erp.inventory.service.InventoryCostService;
import com.erp.system.OperationLogService;
import com.erp.system.SysParamService;
import com.erp.wms.WmsOutboundService;
import com.erp.wms.WmsWarehouseResolver;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;

import java.math.BigDecimal;
import java.sql.Date;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** 2 箱 × 24 = 48 基本单位，贯通人工出库、编辑、审核与 WMS 自动链。 */
class SalesMultiUnitOutboundFlowTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();

    private JdbcTemplate jdbc;
    private InventoryCostService inventory;
    private SalesOutboundController outbounds;
    private WmsOutboundService wms;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_multi_unit_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        seedBase();
        inventory = mock(InventoryCostService.class);
        when(inventory.getCurrentCostPrice(anyString(), anyString())).thenReturn(new BigDecimal("5"));
        SalesReceiptController receipts = mock(SalesReceiptController.class);
        when(receipts.generateFromOutbound(anyString())).thenReturn("FH-TEST");
        BillNoGenerator billNos = new BillNoGenerator(jdbc);
        outbounds = new SalesOutboundController(jdbc, inventory, receipts, billNos,
                mock(OperationLogService.class), mock(GlHookService.class), mock(ApprovalService.class),
                mock(DataScopeService.class), mock(FieldMasker.class), mock(BizDayCloseGuard.class));
        SysParamService params = mock(SysParamService.class);
        when(params.getInt(anyString(), anyInt(), anyInt(), anyInt()))
                .thenAnswer(invocation -> invocation.getArgument(1));
        when(params.get(anyString(), anyString())).thenAnswer(invocation -> invocation.getArgument(1));
        wms = new WmsOutboundService(jdbc, inventory, outbounds, billNos, params,
                new WmsWarehouseResolver(jdbc));
    }

    @AfterEach
    void tearDown() {
        clearInvocations(inventory);
    }

    @Test
    void manualPrefillRemainingCreateAndAuditAllUseBaseQuantity() {
        order("O1");
        // 已审核出库 1 箱 = 24 基本单位，预填应剩 1 箱，而不是剩 -22 箱或 46 箱。
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,bill_date,"
                + "qty,amount,status,delivery_type) VALUES('OLD','OLD','O1','客户一','华东仓',?,1,30,'APPROVED','DELIVERY')",
                Date.valueOf(LocalDate.of(2026, 10, 31)));
        jdbc.update("INSERT INTO sales_outbound_detail(detail_id,outbound_id,goods_code,goods_name,warehouse,"
                + "unit_name,qty,price,amount,small_unit_name,small_unit_qty) VALUES('OLDD','OLD','G1','饮用水',"
                + "'华东仓','箱',1,30,30,'瓶',24)");
        Map<String, Object> prefill = outbounds.fromOrder("O1").data();
        Map<String, Object> prefillLine = ((List<Map<String, Object>>) prefill.get("details")).get(0);
        assertThat((BigDecimal) prefillLine.get("orderBaseQty")).isEqualByComparingTo("48");
        assertThat((BigDecimal) prefillLine.get("outboundedBaseQty")).isEqualByComparingTo("24");
        assertThat((BigDecimal) prefillLine.get("remainBaseQty")).isEqualByComparingTo("24");
        assertThat((BigDecimal) prefillLine.get("outboundedQty")).isEqualByComparingTo("1");
        assertThat((BigDecimal) prefillLine.get("remainQty")).isEqualByComparingTo("1");

        order("O2");
        // 商品档案后来改成 1 箱 12 瓶，也不能改变旧订单已保存的 1 箱 24 瓶快照。
        jdbc.update("UPDATE base_goods SET unit_config='[{\"unitName\":\"瓶\",\"convertQty\":1},"
                + "{\"unitName\":\"箱\",\"convertQty\":12}]' WHERE goods_code='G1'");
        assertThatThrownBy(() -> outbounds.create(request("O2", 3)))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("本次出库基本单位 72").hasMessageContaining("剩余基本单位 48");
        ApiResponse<Map<String, Object>> created = outbounds.create(request("O2", 2));
        assertThat(created.code()).isEqualTo("0");
        String outboundId = String.valueOf(created.data().get("outboundId"));
        verify(inventory).lockBatch(eq("G1"), eq("华东仓"), eq("B1"), baseQty("48"));
        Map<String, Object> saved = jdbc.queryForMap(
                "SELECT qty,small_unit_qty,cost_amount,amount FROM sales_outbound_detail WHERE outbound_id=?", outboundId);
        assertThat((BigDecimal) saved.get("QTY")).isEqualByComparingTo("2");
        assertThat((BigDecimal) saved.get("SMALL_UNIT_QTY")).isEqualByComparingTo("48");
        assertThat((BigDecimal) saved.get("AMOUNT")).isEqualByComparingTo("60");
        assertThat((BigDecimal) saved.get("COST_AMOUNT")).isEqualByComparingTo("240");

        clearInvocations(inventory);
        outbounds.auditOutbound(outboundId, "多单位审核测试");
        verify(inventory).releaseBatchLock(eq("G1"), eq("华东仓"), eq("B1"), baseQty("48"));
        verify(inventory).releaseLock(eq("G1"), eq("华东仓"), baseQty("48"));
        verify(inventory).salesOutbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B1"),
                baseQty("48"), anyString(), eq(false));
    }

    @Test
    void pendingOutboundEditRevalidatesAndRelocksInBaseQuantity() {
        order("O1");
        String outboundId = String.valueOf(outbounds.create(request("O1", 2)).data().get("outboundId"));
        Map<String, Object> invalid = new HashMap<>();
        invalid.put("outboundId", outboundId);
        invalid.put("details", new ArrayList<>(List.of(line(3))));
        assertThatThrownBy(() -> outbounds.update(invalid)).isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("本次出库基本单位 72");

        clearInvocations(inventory);
        Map<String, Object> valid = new HashMap<>();
        valid.put("outboundId", outboundId);
        valid.put("details", new ArrayList<>(List.of(line(1))));
        assertThat(outbounds.update(valid).code()).isEqualTo("0");
        verify(inventory).releaseBatchLock(eq("G1"), eq("华东仓"), eq("B1"), baseQty("48"));
        verify(inventory).lockBatch(eq("G1"), eq("华东仓"), eq("B1"), baseQty("24"));
        Map<String, Object> saved = jdbc.queryForMap(
                "SELECT qty,small_unit_qty,cost_amount,amount FROM sales_outbound_detail WHERE outbound_id=?", outboundId);
        assertThat((BigDecimal) saved.get("QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) saved.get("SMALL_UNIT_QTY")).isEqualByComparingTo("24");
        assertThat((BigDecimal) saved.get("AMOUNT")).isEqualByComparingTo("30");
        assertThat((BigDecimal) saved.get("COST_AMOUNT")).isEqualByComparingTo("120");
    }

    @Test
    void wmsAllocatesPicksCostsAndPostsBaseQuantityButKeepsSalesAmount() {
        order("O1");
        jdbc.update("INSERT INTO inv_batch_stock(batch_stock_id,goods_code,goods_name,warehouse,batch_no,"
                + "qty,cost_price) VALUES('BS1','G1','饮用水','华东仓','B1',100,5)");
        Map<String, Object> released = wms.release(Map.of("orderNos", List.of("O1"), "warehouse", "华东仓",
                "pickMode", "ORDER", "batchStrategy", "FIFO"));
        assertThat((BigDecimal) released.get("totalQty")).isEqualByComparingTo("48");
        verify(inventory).lockBatch(eq("G1"), eq("华东仓"), eq("B1"), baseQty("48"));
        Map<String, Object> waveLine = jdbc.queryForMap(
                "SELECT required_qty,unit_name FROM wms_wave_detail WHERE source_order_no='O1'");
        assertThat((BigDecimal) waveLine.get("REQUIRED_QTY")).isEqualByComparingTo("48");
        assertThat(waveLine.get("UNIT_NAME")).isEqualTo("瓶");

        clearInvocations(inventory);
        String receiptNo = outbounds.createAndAuditForWms("O1", "华东仓",
                List.of(Map.of("goodsCode", "G1", "qty", 48, "batchNo", "B1")), "多单位 WMS 测试");
        assertThat(receiptNo).isEqualTo("FH-TEST");
        verify(inventory).releaseBatchLock(eq("G1"), eq("华东仓"), eq("B1"), baseQty("48"));
        verify(inventory).releaseLock(eq("G1"), eq("华东仓"), baseQty("48"));
        verify(inventory).salesOutbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B1"),
                baseQty("48"), anyString(), eq(false));
        Map<String, Object> saved = jdbc.queryForMap("SELECT h.qty,h.amount,h.cost_amount,d.small_unit_qty "
                + "FROM sales_outbound h JOIN sales_outbound_detail d ON d.outbound_id=h.outbound_id "
                + "WHERE h.source_order='O1'");
        assertThat((BigDecimal) saved.get("QTY")).isEqualByComparingTo("2");
        assertThat((BigDecimal) saved.get("SMALL_UNIT_QTY")).isEqualByComparingTo("48");
        assertThat((BigDecimal) saved.get("AMOUNT")).isEqualByComparingTo("60");
        assertThat((BigDecimal) saved.get("COST_AMOUNT")).isEqualByComparingTo("240");
    }

    @Test
    void rejectedCasesReturnInventoryAndCostInBaseQuantity() {
        order("O1");
        jdbc.update("INSERT INTO sales_outbound(outbound_id,outbound_no,source_order,customer,warehouse,bill_date,"
                + "qty,amount,cost_amount,status,delivery_type) VALUES('OB1','OB1','O1','客户一','华东仓',?,"
                + "2,60,240,'APPROVED','DELIVERY')", Date.valueOf(LocalDate.of(2026, 10, 31)));
        jdbc.update("INSERT INTO sales_outbound_detail(detail_id,outbound_id,goods_code,goods_name,warehouse,"
                + "unit_name,qty,price,amount,cost_price,cost_amount,small_unit_name,small_unit_qty,batch_no,production_date) "
                + "VALUES('OBD1','OB1','G1','饮用水','华东仓','箱',2,30,60,5,240,'瓶',48,'B1',?)",
                Date.valueOf(LocalDate.of(2026, 10, 1)));
        jdbc.update("INSERT INTO sales_receipt(receipt_id,receipt_no,source_outbound_no,source_order_no,"
                + "customer_code,customer_name,warehouse,receipt_date,deliver_amount,status,delivery_type) "
                + "VALUES('R1','R1','OB1','O1','C1','客户一','华东仓',?,60,'PENDING','DELIVERY')",
                Date.valueOf(LocalDate.of(2026, 10, 31)));
        jdbc.update("INSERT INTO sales_receipt_detail(detail_id,receipt_id,goods_code,goods_name,unit_name,"
                + "qty,price,amount,signed_qty,reject_qty) VALUES('RD1','R1','G1','饮用水','箱',2,30,60,1,1)");
        RejectInboundController rejects = new RejectInboundController(jdbc, inventory, new BillNoGenerator(jdbc),
                mock(OperationLogService.class), mock(DataScopeService.class), mock(FieldMasker.class),
                mock(BizDayCloseGuard.class));

        String rejectNo = rejects.generateFromReceipt("R1");
        Map<String, Object> generated = jdbc.queryForMap(
                "SELECT h.source_order_no,d.qty,d.amount,d.cost_amount FROM inv_reject_inbound h "
                        + "JOIN inv_reject_inbound_detail d ON d.reject_inbound_id=h.reject_inbound_id "
                        + "WHERE h.inbound_no=?", rejectNo);
        assertThat((BigDecimal) generated.get("QTY")).isEqualByComparingTo("1");
        assertThat((BigDecimal) generated.get("AMOUNT")).isEqualByComparingTo("30");
        assertThat((BigDecimal) generated.get("COST_AMOUNT")).isEqualByComparingTo("120");

        Map<String, Object> edit = new HashMap<>();
        edit.put("inboundId", rejectNo);
        edit.put("details", List.of(Map.of("detailId", jdbc.queryForObject(
                "SELECT detail_id FROM inv_reject_inbound_detail d JOIN inv_reject_inbound h "
                        + "ON h.reject_inbound_id=d.reject_inbound_id WHERE h.inbound_no=?", String.class, rejectNo),
                "qty", new BigDecimal("0.5"))));
        assertThat(rejects.update(edit).code()).isEqualTo("0");
        assertThat((BigDecimal) jdbc.queryForObject("SELECT d.cost_amount FROM inv_reject_inbound_detail d "
                + "JOIN inv_reject_inbound h ON h.reject_inbound_id=d.reject_inbound_id WHERE h.inbound_no=?",
                BigDecimal.class, rejectNo)).isEqualByComparingTo("60");

        clearInvocations(inventory);
        rejects.audit(new RejectInboundController.AuditRequest(rejectNo, "多单位拒收回库"));
        verify(inventory).purchaseInbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B1"),
                baseQty("12"), baseQty("5"), eq(rejectNo), eq(LocalDate.of(2026, 10, 1)));
        jdbc.update("INSERT INTO inv_batch_stock(batch_stock_id,goods_code,goods_name,warehouse,batch_no,"
                + "qty,cost_price) VALUES('BS-REJECT','G1','饮用水','华东仓','B1',100,5)");
        rejects.reverseAudit(new RejectInboundController.AuditRequest(rejectNo, "多单位拒收反审核"));
        verify(inventory).salesOutbound(eq("G1"), eq("饮用水"), eq("华东仓"), eq("B1"),
                baseQty("12"), eq(rejectNo + "(反审核)"));
    }

    private Map<String, Object> request(String orderNo, int qty) {
        Map<String, Object> request = new HashMap<>();
        request.put("sourceOrder", orderNo);
        request.put("warehouse", "华东仓");
        request.put("details", new ArrayList<>(List.of(line(qty))));
        return request;
    }

    private static Map<String, Object> line(int qty) {
        Map<String, Object> line = new HashMap<>();
        line.put("goodsCode", "G1");
        line.put("goodsName", "饮用水");
        line.put("unitName", "箱");
        line.put("qty", qty);
        line.put("price", 30);
        line.put("batchNo", "B1");
        return line;
    }

    private static BigDecimal baseQty(String expected) {
        return argThat(actual -> actual != null && actual.compareTo(new BigDecimal(expected)) == 0);
    }

    private void order(String id) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,salesman_code,"
                + "warehouse,bill_date,amount,status,delivery_type) VALUES(?,?,'C1','客户一','张三','S001',"
                + "'华东仓',?,60,'APPROVED','DELIVERY')", id, id, Date.valueOf(LocalDate.of(2026, 10, 31)));
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,"
                + "unit_level,convert_qty,qty,base_qty,price,amount,tax_rate) VALUES(?,?,'G1','饮用水','箱',"
                + "2,24,2,48,30,60,'13%')", "D-" + id, id);
    }

    private void seedBase() {
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL')");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code,status) "
                + "VALUES('C1','C1','客户一','张三','S001','NORMAL')");
        String units = "[{\"unitName\":\"瓶\",\"convertQty\":1},{\"unitName\":\"箱\",\"convertQty\":24}]";
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,can_sale,status,"
                + "unit_config) VALUES('G1','G1','饮用水','瓶',2,TRUE,'NORMAL',?)", units);
    }
}
