package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.CurrentUser;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.PermissionService;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.SalesPriceService;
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

/** 移动选品的真实迁移 + H2 行为验证，不 mock 价格表、库存表或归属 SQL。 */
class SalesAppGoodsServiceTest {

    private static final AtomicInteger DB_SEQ = new AtomicInteger();
    private static final LocalDate TODAY = LocalDate.of(2026, 10, 30);

    private JdbcTemplate jdbc;
    private SalesAppGoodsService goods;

    @BeforeEach
    void setUp() {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
                "jdbc:h2:mem:sales_app_goods_" + DB_SEQ.incrementAndGet()
                        + ";MODE=MySQL;CASE_INSENSITIVE_IDENTIFIERS=TRUE;DB_CLOSE_DELAY=-1", "sa", "");
        dataSource.setDriverClassName("org.h2.Driver");
        Flyway.configure().dataSource(dataSource).locations("classpath:db/migration")
                .baselineOnMigrate(true).baselineVersion("0").load().migrate();
        jdbc = new JdbcTemplate(dataSource);
        jdbc.update("INSERT INTO base_employee(employee_id,employee_code,employee_name,status) "
                + "VALUES('E1','S001','张三','NORMAL'),('E2','S002','李四','NORMAL')");
        jdbc.update("INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status) "
                + "VALUES('W1','WH1','华东仓','NORMAL'),('W2','WH2','城南仓','NORMAL')");
        CurrentUser.set(CurrentUser.of("U1", "sales", "张三", "E1",
                Set.of("SALES_APP_ROLE"), "SALES_APP_ROLE", "SALES_APP", "W1"));
        SalesAppContext context = new SalesAppContext(jdbc);
        SalesAppCustomerService customers = new SalesAppCustomerService(
                jdbc, context, new DataScopeService(jdbc), mock(FieldMasker.class));
        goods = new SalesAppGoodsService(jdbc, context, customers, new DataScopeService(jdbc),
                mock(FieldMasker.class), new SalesPriceService(jdbc));
        seed();
    }

    @AfterEach
    void tearDown() {
        CurrentUser.clear();
    }

    @Test
    void selectsSaleUnitsAuthoritativePricesAndCurrentWarehouseStock() {
        PageResult<Map<String, Object>> page = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        assertThat(page.total()).isEqualTo(3);
        Map<String, Object> g1 = page.records().get(0);
        List<Map<String, Object>> units = (List<Map<String, Object>>) g1.get("units");
        assertThat(units).hasSize(2);
        assertThat(units.get(0)).containsEntry("unitName", "瓶")
                .containsEntry("priceSource", "CUSTOMER")
                .containsEntry("barcode", "B1");
        assertThat((BigDecimal) units.get(0).get("price")).isEqualByComparingTo("1.80");
        assertThat((BigDecimal) units.get(0).get("availableQty")).isEqualByComparingTo("96");
        assertThat(units.get(1)).containsEntry("unitName", "箱")
                .containsEntry("priceSource", "PRICE_GROUP")
                .containsEntry("barcode", "B24");
        assertThat((BigDecimal) units.get(1).get("price")).isEqualByComparingTo("34");
        assertThat((BigDecimal) units.get(1).get("availableQty")).isEqualByComparingTo("4.0000");
        assertThat((BigDecimal) g1.get("baseAvailableQty")).isEqualByComparingTo("96");

        Map<String, Object> g2 = page.records().get(1);
        Map<String, Object> g2Unit = ((List<Map<String, Object>>) g2.get("units")).get(0);
        assertThat(g2Unit).containsEntry("priceSource", "PRICE_GROUP");
        assertThat((BigDecimal) g2Unit.get("price")).isEqualByComparingTo("9");
        assertThat((BigDecimal) g2Unit.get("availableQty")).isEqualByComparingTo("0");
        Map<String, Object> g3Unit = ((List<Map<String, Object>>) page.records().get(2).get("units")).get(0);
        assertThat(g3Unit).containsEntry("priceSource", "GOODS_STANDARD");
        assertThat((BigDecimal) g3Unit.get("price")).isEqualByComparingTo("10");

        PageResult<Map<String, Object>> barcode = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "B24")), TODAY);
        assertThat(barcode.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1");
        PageResult<Map<String, Object>> favorite = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "favoriteOnly", true)), TODAY);
        assertThat(favorite.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1");
        PageResult<Map<String, Object>> brands = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-",
                "brandNames", List.of("测试品牌", "其他品牌"))), TODAY);
        assertThat(brands.records()).extracting(r -> r.get("goodsCode"))
                .containsExactly("APP-G1", "APP-G2");
        PageResult<Map<String, Object>> legacyBrand = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "brandName", "第三品牌")), TODAY);
        assertThat(legacyBrand.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G3");
        assertThat(goods.filters("C1").get("categories")).asList().contains("饮料");
        assertThat(goods.filters("C1").get("brands")).asList().contains("测试品牌");

        List<Map<String, Object>> recent = goods.recentPrices("C1", "APP-G1", 1);
        assertThat(recent).hasSize(5);
        assertThat(recent).extracting(r -> ((BigDecimal) r.get("price")).intValue())
                .containsExactly(10, 11, 12, 13, 14);
        assertThat(recent.get(0)).containsEntry("unitName", "瓶").containsEntry("orderNo", "APPO0");

        assertThatThrownBy(() -> goods.page(request(Map.of("customerCode", "C2")), TODAY))
                .isInstanceOf(IllegalArgumentException.class).hasMessageContaining("不属于当前业务员");
    }

    @Test
    void masksNestedPricesAndStockWithoutTurningThemIntoZero() {
        SalesAppContext context = new SalesAppContext(jdbc);
        FieldMasker denyAll = denyAllMasker();
        SalesAppCustomerService customers = new SalesAppCustomerService(
                jdbc, context, new DataScopeService(jdbc), denyAll);
        SalesAppGoodsService maskedGoods = new SalesAppGoodsService(jdbc, context, customers,
                new DataScopeService(jdbc), denyAll, new SalesPriceService(jdbc));

        Map<String, Object> row = maskedGoods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-G1")), TODAY).records().get(0);
        assertThat(row).containsEntry("baseAvailableQty", null);
        Map<String, Object> unit = ((List<Map<String, Object>>) row.get("units")).get(0);
        assertThat(unit).containsEntry("price", null)
                .containsEntry("standardPrice", null)
                .containsEntry("customerPrice", null)
                .containsEntry("minPrice", null)
                .containsEntry("availableQty", null);
        assertThat(maskedGoods.recentPrices("C1", "APP-G1", 1).get(0)).containsEntry("price", null);
    }

    @Test
    void unitMinPriceFallsBackToGoodsArchiveWithoutOverridingUnitSpecificValue() {
        jdbc.update("UPDATE base_goods SET min_sale_price=1.25 WHERE goods_code='APP-G1'");
        jdbc.update("UPDATE base_goods SET min_sale_price=9.50 WHERE goods_code='APP-G2'");

        PageResult<Map<String, Object>> page = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        List<Map<String, Object>> g1Units = (List<Map<String, Object>>) page.records().get(0).get("units");
        assertThat((BigDecimal) g1Units.get(0).get("minPrice")).isEqualByComparingTo("1.50");
        assertThat((BigDecimal) g1Units.get(1).get("minPrice")).isEqualByComparingTo("30");
        Map<String, Object> g2 = page.records().get(1);
        Map<String, Object> g2Unit = ((List<Map<String, Object>>) g2.get("units")).get(0);
        assertThat((BigDecimal) g2Unit.get("minPrice")).isEqualByComparingTo("9.50");
        assertThat(g2).doesNotContainKey("minSalePrice");
    }

    @Test
    void categoryTreeFromRealArchiveAndParentDescendantCategoryNamesFilter() {
        jdbc.update("INSERT INTO base_category(category_id,category_code,category_name,parent_id,parent_code,status) "
                + "VALUES('CATE1','DRINK','饮料',NULL,NULL,'NORMAL'),"
                + "('CATE2','DRINK-W','矿泉水','CATE1','DRINK','NORMAL'),"
                + "('CATE3','SNACK','零食',NULL,NULL,'NORMAL')");
        jdbc.update("UPDATE base_goods SET category_name='矿泉水' WHERE goods_code='APP-G2'");
        jdbc.update("UPDATE base_goods SET category_name='零食' WHERE goods_code='APP-G3'");

        Map<String, Object> filters = goods.filters("C1");
        assertThat(filters.get("categories")).asList().contains("饮料", "矿泉水", "零食");
        assertThat(filters.get("brands")).asList().contains("测试品牌");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> tree = (List<Map<String, Object>>) filters.get("categoryTree");
        assertThat(tree).extracting(n -> n.get("categoryName")).containsExactlyInAnyOrder("饮料", "零食");
        Map<String, Object> drink = tree.stream()
                .filter(n -> "饮料".equals(n.get("categoryName"))).findFirst().orElseThrow();
        assertThat((List<?>) drink.get("children")).extracting(c -> ((Map<String, Object>) c).get("categoryName"))
                .containsExactly("矿泉水");
        // 平铺分类如实无 children，不伪造层级
        Map<String, Object> snack = tree.stream()
                .filter(n -> "零食".equals(n.get("categoryName"))).findFirst().orElseThrow();
        assertThat((List<?>) snack.get("children")).isEmpty();

        // 父分类展开后代筛选：categoryNames 数组精确 IN
        PageResult<Map<String, Object>> expand = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "categoryNames", List.of("饮料", "矿泉水"))), TODAY);
        assertThat(expand.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1", "APP-G2");
        PageResult<Map<String, Object>> childOnly = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "categoryNames", List.of("矿泉水"))), TODAY);
        assertThat(childOnly.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G2");
        // 空数组不过滤
        PageResult<Map<String, Object>> empty = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "categoryNames", List.of())), TODAY);
        assertThat(empty.total()).isEqualTo(3);
        // 单值 categoryName 与 FAV/ALL 兼容
        PageResult<Map<String, Object>> legacy = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "categoryName", "零食")), TODAY);
        assertThat(legacy.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G3");
        PageResult<Map<String, Object>> fav = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "categoryName", "FAV")), TODAY);
        assertThat(fav.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1");
        PageResult<Map<String, Object>> all = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "categoryName", "ALL")), TODAY);
        assertThat(all.total()).isEqualTo(3);

        // 父分类没有直接商品、仅子分类有商品时仍必须保留父节点。
        jdbc.update("UPDATE base_goods SET category_name='矿泉水' WHERE category_name='饮料'");
        Map<String, Object> childOnlyFilters = goods.filters("C1");
        assertThat(childOnlyFilters.get("categories")).asList().doesNotContain("饮料");
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> childOnlyTree =
                (List<Map<String, Object>>) childOnlyFilters.get("categoryTree");
        Map<String, Object> structuralParent = childOnlyTree.stream()
                .filter(n -> "饮料".equals(n.get("categoryName"))).findFirst().orElseThrow();
        assertThat((List<?>) structuralParent.get("children"))
                .extracting(c -> ((Map<String, Object>) c).get("categoryName"))
                .containsExactly("矿泉水");
    }

    @Test
    void recentOrderSortingAndHistoryIsolatedByWarehouseSalesmanAndCustomer() {
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code,"
                + "status,price_group_code) VALUES('C3','C3','客户三','张三','S001','NORMAL','PG01')");
        // 隔离历史：其他仓、其他业务员、其他客户（都更近），不得影响本页排序与标识
        orderFor("APP-ISO-W", "APP-ISO-W", "APP-G2", "C1", "客户一", "城南仓", "S001",
                TODAY, Timestamp.valueOf(TODAY.atTime(11, 0)));
        orderFor("APP-ISO-S", "APP-ISO-S", "APP-G2", "C1", "客户一", "华东仓", "S002",
                TODAY, Timestamp.valueOf(TODAY.atTime(11, 0)));
        orderFor("APP-ISO-C", "APP-ISO-C", "APP-G2", "C3", "客户三", "华东仓", "S001",
                TODAY, Timestamp.valueOf(TODAY.atTime(11, 0)));

        PageResult<Map<String, Object>> page = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        // APP-G1 最近已审核订单 9:00 最前；APP-G2/APP-G3 未购在后，再按 goods_code 升序
        assertThat(page.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1", "APP-G2", "APP-G3");
        Map<String, Object> g1 = page.records().get(0);
        assertThat(g1.get("lastOrderedAt")).isEqualTo("2026-10-30T09:00");
        assertThat(g1.get("hasSold")).isEqualTo(true);
        assertThat(g1.get("hasReturned")).isEqualTo(false);
        assertThat(page.records().get(1).get("lastOrderedAt")).isNull();
        assertThat(page.records().get(1).get("hasSold")).isEqualTo(false);
        assertThat(page.records().get(2).get("hasSold")).isEqualTo(false);

        // 本人/当前仓/当前客户的最近订单改变排序：APP-G2 10:00 提到最前
        orderFor("APP-LATE", "APP-LATE", "APP-G2", "C1", "客户一", "华东仓", "S001",
                TODAY, Timestamp.valueOf(TODAY.atTime(10, 0)));
        PageResult<Map<String, Object>> again = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        assertThat(again.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G2", "APP-G1", "APP-G3");
        assertThat(again.records().get(0).get("lastOrderedAt")).isEqualTo("2026-10-30T10:00");
        assertThat(again.records().get(0).get("hasSold")).isEqualTo(true);
    }

    @Test
    void hasReturnedReflectsValidApplyIsolatedByCustomerWarehouseAndSalesman() {
        // 有效申请正例：APP-G1（C1/华东仓/本人）
        returnApply("RA1", "APP-G1", "C1", "客户一", "华东仓", "S001", "PENDING");
        // 隔离：其他仓、其他业务员、已撤回的申请都不构成 APP-G2 的退货事实
        returnApply("RA2", "APP-G2", "C1", "客户一", "城南仓", "S001", "PENDING");
        returnApply("RA3", "APP-G2", "C1", "客户一", "华东仓", "S002", "PENDING");
        returnApply("RA4", "APP-G2", "C1", "客户一", "华东仓", "S001", "CANCELLED");
        // 隔离：其他客户的申请、已驳回的申请都不构成 APP-G3 的退货事实
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code,"
                + "status,price_group_code) VALUES('C3','C3','客户三','张三','S001','NORMAL','PG01')");
        returnApply("RA5", "APP-G3", "C3", "客户三", "华东仓", "S001", "PENDING");
        returnApply("RA6", "APP-G3", "C1", "客户一", "华东仓", "S001", "REJECTED");

        PageResult<Map<String, Object>> page = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        Map<String, Map<String, Object>> byCode = page.records().stream().collect(
                java.util.stream.Collectors.toMap(r -> (String) r.get("goodsCode"), r -> r));
        assertThat(byCode.get("APP-G1").get("hasReturned")).isEqualTo(true);
        assertThat(byCode.get("APP-G2").get("hasReturned")).isEqualTo(false);
        assertThat(byCode.get("APP-G3").get("hasReturned")).isEqualTo(false);

        // 有效申请出现后翻转正例
        returnApply("RA7", "APP-G2", "C1", "客户一", "华东仓", "S001", "PENDING");
        PageResult<Map<String, Object>> again = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        Map<String, Map<String, Object>> againByCode = again.records().stream().collect(
                java.util.stream.Collectors.toMap(r -> (String) r.get("goodsCode"), r -> r));
        assertThat(againByCode.get("APP-G2").get("hasReturned")).isEqualTo(true);
    }

    @Test
    void inStockFilterAppliesBeforeCountAndKeepsPaginationTotalCorrect() {
        // APP-G2 两条批次余额相加为 0，必须按页面展示的合计库存判为无货，不能被单行正库存误判。
        jdbc.update("INSERT INTO inv_stock_balance(balance_id,goods_code,goods_name,warehouse,physical_qty,"
                + "locked_qty,frozen_qty,available_qty) VALUES('STZ1','APP-G2','商品二','华东仓',5,0,0,5),"
                + "('STZ2','APP-G2','商品二','华东仓',0,5,0,-5)");
        // 当前登录仓华东仓：APP-G1 有可用库存 96；APP-G2 合计为 0；APP-G3 无余额行
        PageResult<Map<String, Object>> hasStock = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "inStock", true)), TODAY);
        assertThat(hasStock.total()).isEqualTo(1);
        assertThat(hasStock.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1");

        PageResult<Map<String, Object>> noStock = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-", "inStock", false)), TODAY);
        assertThat(noStock.total()).isEqualTo(2);
        assertThat(noStock.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G2", "APP-G3");

        // inStock 缺省不过滤
        PageResult<Map<String, Object>> unfiltered = goods.page(request(Map.of(
                "customerCode", "C1", "keyword", "APP-")), TODAY);
        assertThat(unfiltered.total()).isEqualTo(3);

        // 库存筛选发生在 COUNT/LIMIT 之前：pageSize=1 时 total 仍是过滤后全量，翻页不丢行
        PageResult<Map<String, Object>> page1 = goods.page(new PageRequest(1, 1, null, null, Map.of(
                "customerCode", "C1", "keyword", "APP-", "inStock", true)), TODAY);
        assertThat(page1.total()).isEqualTo(1);
        assertThat(page1.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G1");
        PageResult<Map<String, Object>> page2 = goods.page(new PageRequest(2, 1, null, null, Map.of(
                "customerCode", "C1", "keyword", "APP-", "inStock", false)), TODAY);
        assertThat(page2.total()).isEqualTo(2);
        assertThat(page2.records()).extracting(r -> r.get("goodsCode")).containsExactly("APP-G3");
    }

    private void seed() {
        jdbc.update("UPDATE base_price_group SET enabled=TRUE WHERE price_group_code='PG01'");
        jdbc.update("INSERT INTO base_customer(customer_id,customer_code,customer_name,salesman,salesman_code,"
                        + "status,price_group_code) VALUES('C1','C1','客户一','张三','S001','NORMAL','PG01'),"
                        + "('C2','C2','客户二','李四','S002','NORMAL','PG01')");
        String units = "["
                + "{\"unitName\":\"瓶\",\"convertQty\":1,\"standardPrice\":2,\"minPrice\":1.5,"
                + "\"barcode\":\"B1\",\"enabled\":true,\"isSaleUnit\":true},"
                + "{\"unitName\":\"箱\",\"convertQty\":24,\"standardPrice\":36,\"minPrice\":30,"
                + "\"barcode\":\"B24\",\"enabled\":true,\"isSaleUnit\":true},"
                + "{\"unitName\":\"托盘\",\"convertQty\":240,\"standardPrice\":300,"
                + "\"enabled\":true,\"isSaleUnit\":false}]";
        goods("APP-G1", "饮用水", 2, units);
        goods("APP-G2", "价格组商品", 12, null);
        goods("APP-G3", "标准价商品", 10, null);
        jdbc.update("UPDATE base_goods SET brand_name='其他品牌' WHERE goods_code='APP-G2'");
        jdbc.update("UPDATE base_goods SET brand_name='第三品牌' WHERE goods_code='APP-G3'");
        jdbc.update("INSERT INTO base_price_group_item(id,goods_code,price_group_code,unit_level,price,is_active) "
                + "VALUES('PGI1','APP-G1','PG01',1,1.90,TRUE),('PGI2','APP-G1','PG01',2,34,TRUE),"
                + "('PGI3','APP-G2','PG01',1,9,TRUE)");
        jdbc.update("INSERT INTO base_customer_price_adjust(adjust_id,adjust_no,customer_code,customer_name,"
                + "bill_date,effective_mode,status) VALUES('PA1','PA1','C1','客户一',?,'IMMEDIATE','APPROVED')",
                Date.valueOf(TODAY));
        jdbc.update("INSERT INTO base_customer_price_item(id,customer_code,goods_code,unit_level,price,adjust_no,"
                + "is_active) VALUES('CPI1','C1','APP-G1',1,1.80,'PA1',TRUE)");
        jdbc.update("INSERT INTO inv_stock_balance(balance_id,goods_code,goods_name,warehouse,physical_qty,"
                        + "locked_qty,frozen_qty,available_qty) VALUES('ST1','APP-G1','饮用水','华东仓',120,24,0,96),"
                        + "('ST2','APP-G1','饮用水','城南仓',999,0,0,999)");
        for (int i = 0; i < 6; i++) {
            pastOrder("APPO" + i, "华东仓", "S001", TODAY.minusDays(i), 10 + i);
        }
        pastOrder("APPO-OTHER-W", "城南仓", "S001", TODAY.plusDays(1), 999);
        pastOrder("APPO-OTHER-S", "华东仓", "S002", TODAY.plusDays(1), 888);
    }

    private void goods(String code, String name, int standardPrice, String unitConfig) {
        jdbc.update("INSERT INTO base_goods(goods_id,goods_code,goods_name,spec,category_name,brand_name,"
                        + "base_unit,barcode,standard_price,can_sale,status,unit_config) "
                        + "VALUES(?,?,?,?,?,?,'瓶',?,?,TRUE,'NORMAL',?)",
                code, code, name, "测试规格", "饮料", "测试品牌", code + "-BASE",
                new BigDecimal(standardPrice), unitConfig);
    }

    private void orderFor(String id, String orderNo, String goodsCode, String customerCode, String customerName,
                          String warehouse, String salesmanCode, LocalDate date, Timestamp createTime) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,salesman_code,"
                        + "warehouse,bill_date,amount,status,create_time) VALUES(?,?,?,?,?, ?,?, ?,?,'APPROVED',?)",
                id, orderNo, customerCode, customerName,
                "S002".equals(salesmanCode) ? "李四" : "张三", salesmanCode, warehouse,
                Date.valueOf(date), new BigDecimal("1"), createTime);
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,qty,price,amount) "
                + "VALUES(?,?,?,?, '瓶', 1, 1, 1)", "D" + id, id, goodsCode, "测试商品");
    }

    private void returnApply(String applyId, String goodsCode, String customerCode, String customerName,
                             String warehouse, String salesmanCode, String status) {
        jdbc.update("INSERT INTO sales_return_apply(apply_id,apply_no,customer_code,customer_name,warehouse,"
                        + "bill_date,qty,amount,return_reason,status,return_type,logistics_status,"
                        + "salesman,salesman_code,creator_name,creator_employee_id,source_type) "
                        + "VALUES(?,?,?,?,?,?,0,0,'质量原因',?,'WAREHOUSE','未安排',?,?,?,'E1','BY_GOODS')",
                applyId, applyId, customerCode, customerName, warehouse, Date.valueOf(TODAY),
                status, "S002".equals(salesmanCode) ? "李四" : "张三", salesmanCode, "张三");
        jdbc.update("INSERT INTO sales_return_apply_detail(detail_id,apply_id,goods_code,goods_name,qty,price,amount) "
                + "VALUES(?,?,?,?,1,1,1)", "RD" + applyId, applyId, goodsCode, "测试商品");
    }

    private void pastOrder(String id, String warehouse, String salesmanCode,
                           LocalDate date, int price) {
        jdbc.update("INSERT INTO sales_order(order_id,order_no,customer_code,customer,salesman,salesman_code,"
                        + "warehouse,bill_date,amount,status,create_time) VALUES(?,?,'C1','客户一',?, ?,?, ?,?,'APPROVED',?)",
                id, id, "S002".equals(salesmanCode) ? "李四" : "张三", salesmanCode, warehouse,
                Date.valueOf(date), new BigDecimal(price), Timestamp.valueOf(date.atTime(9, 0)));
        jdbc.update("INSERT INTO sales_order_detail(detail_id,order_id,goods_code,goods_name,unit_name,qty,price,amount) "
                + "VALUES(?,?,'APP-G1','饮用水','瓶',1,?,?)", "D" + id, id, price, price);
    }

    private static PageRequest request(Map<String, Object> filters) {
        return new PageRequest(1, 20, null, null, filters);
    }

    private static FieldMasker denyAllMasker() {
        PermissionService permissions = mock(PermissionService.class);
        when(permissions.currentFieldCodes()).thenReturn(Set.of());
        return new FieldMasker(mock(SensitiveFieldRegistry.class), permissions);
    }
}
