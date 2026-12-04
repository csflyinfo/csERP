package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.FieldMasker;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.sales.SalesPriceService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.sql.Date;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** APP 移动选品：客户归属、商品数据范围、权威取价和当前仓可用量在同一服务边界内完成。 */
@Service
public class SalesAppGoodsService {

    private static final Map<String, String> MASK_FIELDS = Map.of(
            "price", "VIEW_SALE_PRICE",
            "standardPrice", "VIEW_SALE_PRICE",
            "customerPrice", "VIEW_CUSTOMER_PRICE",
            "priceGroupPrice", "VIEW_PRICE_GROUP",
            "minPrice", "VIEW_MIN_PRICE",
            "availableQty", "VIEW_STOCK_AMOUNT",
            "baseAvailableQty", "VIEW_STOCK_AMOUNT");

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final DataScopeService dataScope;
    private final FieldMasker fieldMasker;
    private final SalesPriceService prices;
    private final ObjectMapper objectMapper = new ObjectMapper();

    public SalesAppGoodsService(JdbcTemplate jdbc, SalesAppContext context,
                                SalesAppCustomerService customers, DataScopeService dataScope,
                                FieldMasker fieldMasker, SalesPriceService prices) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
        this.dataScope = dataScope;
        this.fieldMasker = fieldMasker;
        this.prices = prices;
    }

    public PageResult<Map<String, Object>> page(PageRequest request) {
        return page(request, LocalDate.now());
    }

    PageResult<Map<String, Object>> page(PageRequest request, LocalDate today) {
        SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        String customerCode = text(filters.get("customerCode"));
        customers.requireOwnedCustomer(customerCode);

        QueryPart base = goodsQuery(identity, customerCode, filters, today, false, true);
        Long total = jdbc.queryForObject("SELECT COUNT(*) " + base.sql, Long.class, base.args.toArray());
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();
        StringBuilder dataSql = new StringBuilder(
                "SELECT g.goods_id, g.goods_code, g.goods_name, g.spec, g.category_name, g.brand_name, "
                        + "g.base_unit, g.barcode, g.simple_code, g.tax_rate, g.standard_price, g.min_sale_price, g.unit_config, "
                        + "lo.last_order_time AS last_order_time ")
                .append(base.sql)
                .append(" ORDER BY CASE WHEN lo.last_order_time IS NULL THEN 1 ELSE 0 END, "
                        + "lo.last_order_time DESC, g.goods_code ASC LIMIT ? OFFSET ?");
        List<Object> args = new ArrayList<>(base.args);
        args.add(pageSize);
        args.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> records = jdbc.query(dataSql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("goodsId", rs.getString("goods_id"));
            row.put("goodsCode", rs.getString("goods_code"));
            row.put("goodsName", rs.getString("goods_name"));
            row.put("spec", rs.getString("spec"));
            row.put("categoryName", rs.getString("category_name"));
            row.put("brandName", rs.getString("brand_name"));
            row.put("baseUnit", rs.getString("base_unit"));
            row.put("barcode", rs.getString("barcode"));
            row.put("simpleCode", rs.getString("simple_code"));
            row.put("taxRate", rs.getString("tax_rate"));
            row.put("standardPrice", rs.getBigDecimal("standard_price"));
            row.put("minSalePrice", rs.getBigDecimal("min_sale_price"));
            row.put("unitConfig", rs.getString("unit_config"));
            var lastOrderTime = rs.getTimestamp("last_order_time");
            row.put("lastOrderedAt", lastOrderTime == null ? null : lastOrderTime.toLocalDateTime().toString());
            row.put("hasSold", lastOrderTime != null);
            return row;
        }, args.toArray());

        Set<String> returned = SalesAppGoodsHistory.returnedGoodsCodes(jdbc, identity, customerCode,
                records.stream().map(r -> (String) r.get("goodsCode")).toList());
        Map<String, BigDecimal> stocks = availableStocks(identity, records);
        for (Map<String, Object> goods : records) {
            String goodsCode = (String) goods.get("goodsCode");
            BigDecimal baseAvailable = stocks.getOrDefault(goodsCode, BigDecimal.ZERO);
            goods.put("baseAvailableQty", baseAvailable);
            goods.put("hasReturned", returned.contains(goodsCode));
            goods.put("units", saleUnits(goods, customerCode, baseAvailable));
            goods.remove("unitConfig");
            goods.remove("minSalePrice");
        }
        fieldMasker.mask(records, MASK_FIELDS);
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total,
                Map.of("customerCode", customerCode, "warehouseName", identity.warehouseName()));
    }

    public Map<String, Object> filters(String customerCode) {
        SalesIdentity identity = context.requireIdentity();
        customers.requireOwnedCustomer(customerCode);
        QueryPart base = goodsQuery(identity, customerCode, Map.of(), LocalDate.now(), true);
        List<String> categories = jdbc.queryForList(
                "SELECT DISTINCT g.category_name " + base.sql
                        + " AND g.category_name IS NOT NULL AND g.category_name <> '' "
                        + "ORDER BY g.category_name", String.class, base.args.toArray());
        List<String> brands = jdbc.queryForList(
                "SELECT DISTINCT g.brand_name " + base.sql
                        + " AND g.brand_name IS NOT NULL AND g.brand_name <> '' "
                        + "ORDER BY g.brand_name", String.class, base.args.toArray());
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("categories", categories);
        result.put("brands", brands);
        result.put("categoryTree", SalesAppCategoryTree.build(jdbc, base.sql, base.args()));
        return result;
    }

    public List<Map<String, Object>> recentPrices(String customerCode, String goodsCode, Integer unitLevel) {
        SalesIdentity identity = context.requireIdentity();
        customers.requireOwnedCustomer(customerCode);
        requireVisibleGoods(goodsCode);
        int level = unitLevel == null ? 1 : unitLevel;
        if (level < 1 || level > 3) throw new IllegalArgumentException("单位级别不正确");
        StringBuilder sql = new StringBuilder(
                "SELECT d.price, d.unit_name, o.order_no, o.bill_date, o.create_time "
                        + "FROM sales_order o JOIN sales_order_detail d ON d.order_id = o.order_id "
                        + "WHERE o.customer_code = ? AND o.warehouse = ? AND d.goods_code = ? "
                        + "AND d.price > 0 AND o.status NOT IN ('CANCELLED', 'DELETED') ");
        List<Object> args = new ArrayList<>(List.of(customerCode, identity.warehouseName(), goodsCode));
        SalesAppDashboardService.appendOwnership(sql, args, "o.salesman", "o.salesman_code", identity);
        // 历史明细没有 unit_level，按当前商品该级单位名称匹配，避免把箱价与瓶价混成最近价。
        String unitName = currentUnitName(goodsCode, level);
        if (unitName != null && !unitName.isBlank()) {
            sql.append(" AND d.unit_name = ?");
            args.add(unitName);
        }
        sql.append(" ORDER BY o.create_time DESC, o.order_id DESC, d.detail_id DESC LIMIT 5");
        List<Map<String, Object>> rows = jdbc.query(sql.toString(), (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("price", rs.getBigDecimal("price"));
            row.put("unitName", rs.getString("unit_name"));
            row.put("orderNo", rs.getString("order_no"));
            Date billDate = rs.getDate("bill_date");
            row.put("billDate", billDate == null ? null : billDate.toLocalDate().toString());
            var createTime = rs.getTimestamp("create_time");
            row.put("createdAt", createTime == null ? null : createTime.toLocalDateTime().toString());
            return row;
        }, args.toArray());
        fieldMasker.mask(rows, MASK_FIELDS);
        return rows;
    }

    private QueryPart goodsQuery(SalesIdentity identity, String customerCode,
                                 Map<String, Object> filters, LocalDate today, boolean ignoreFilters) {
        return goodsQuery(identity, customerCode, filters, today, ignoreFilters, false);
    }

    private QueryPart goodsQuery(SalesIdentity identity, String customerCode,
                                 Map<String, Object> filters, LocalDate today, boolean ignoreFilters,
                                 boolean withLastOrder) {
        StringBuilder sql = new StringBuilder("FROM base_goods g ");
        List<Object> args = new ArrayList<>();
        if (withLastOrder) {
            SalesAppGoodsHistory.LastOrderJoin lastOrder = SalesAppGoodsHistory.lastOrderJoin(identity, customerCode);
            sql.append(lastOrder.sql());
            args.addAll(lastOrder.args());
        }
        sql.append("WHERE g.status = 'NORMAL' AND COALESCE(g.can_sale, TRUE) = TRUE ");
        var scope = dataScope.target().goodsColumn("g.goods_code").archiveMode().build();
        if (scope.isDenyAll()) {
            sql.append(" AND 1 = 0");
        } else {
            scope.appendTo(sql, args);
        }
        if (!ignoreFilters) {
            String keyword = text(filters.get("keyword"));
            if (keyword.isEmpty()) keyword = text(filters.get("_keyword"));
            if (!keyword.isEmpty()) {
                String like = "%" + keyword.toUpperCase(Locale.ROOT) + "%";
                sql.append(" AND (UPPER(g.goods_code) LIKE ? OR UPPER(g.goods_name) LIKE ? "
                        + "OR UPPER(g.barcode) LIKE ? OR UPPER(g.simple_code) LIKE ? "
                        + "OR UPPER(g.unit_config) LIKE ?)");
                for (int i = 0; i < 5; i++) args.add(like);
            }
            if (filters.get("categoryNames") instanceof List<?> rawCategories) {
                // 父分类展开后代筛选：前端传父分类+后代分类名数组，精确 IN
                List<String> categories = rawCategories.stream().map(v -> text(v))
                        .filter(v -> !v.isEmpty() && !"ALL".equalsIgnoreCase(v) && !"FAV".equalsIgnoreCase(v))
                        .distinct().toList();
                if (!categories.isEmpty()) {
                    sql.append(" AND g.category_name IN (")
                            .append(String.join(",", categories.stream().map(v -> "?").toList()))
                            .append(")");
                    args.addAll(categories);
                }
            } else {
                appendExact(sql, args, "g.category_name", filters.get("categoryName"));
            }
            if (filters.get("brandNames") instanceof List<?> rawBrands) {
                List<String> brands = rawBrands.stream().map(v -> text(v))
                        .filter(v -> !v.isEmpty()).distinct().toList();
                if (!brands.isEmpty()) {
                    sql.append(" AND g.brand_name IN (")
                            .append(String.join(",", brands.stream().map(v -> "?").toList()))
                            .append(")");
                    args.addAll(brands);
                }
            } else {
                // 兼容旧客户端单品牌筛选；新客户端通过 brandNames 真实多选。
                appendExact(sql, args, "g.brand_name", filters.get("brandName"));
            }
            if (bool(filters.get("favoriteOnly"), false)
                    || "FAV".equalsIgnoreCase(text(filters.get("categoryName")))) {
                sql.append(" AND EXISTS (SELECT 1 FROM sales_order fo "
                        + "JOIN sales_order_detail fd ON fd.order_id = fo.order_id "
                        + "WHERE fd.goods_code = g.goods_code AND fo.customer_code = ? "
                        + "AND fo.warehouse = ? AND fo.status = 'APPROVED' AND fo.bill_date BETWEEN ? AND ? ");
                args.add(customerCode);
                args.add(identity.warehouseName());
                args.add(Date.valueOf(today.minusDays(89)));
                args.add(Date.valueOf(today));
                SalesAppDashboardService.appendOwnership(sql, args, "fo.salesman", "fo.salesman_code", identity);
                sql.append(")");
            }
            // inStock：null/缺省不过滤；true 当前仓有可用库存；false 无可用库存（含无库存余额行）
            Object rawInStock = filters.get("inStock");
            if (rawInStock != null && !text(rawInStock).isEmpty()) {
                if (bool(rawInStock, false)) {
                    sql.append(" AND COALESCE((SELECT SUM(COALESCE(s.available_qty, 0)) FROM inv_stock_balance s "
                            + "WHERE s.goods_code = g.goods_code AND s.warehouse = ?), 0) > 0");
                } else {
                    sql.append(" AND COALESCE((SELECT SUM(COALESCE(s.available_qty, 0)) FROM inv_stock_balance s "
                            + "WHERE s.goods_code = g.goods_code AND s.warehouse = ?), 0) <= 0");
                }
                args.add(identity.warehouseName());
            }
        }
        return new QueryPart(sql, args);
    }

    private Map<String, BigDecimal> availableStocks(SalesIdentity identity,
                                                     List<Map<String, Object>> records) {
        if (records.isEmpty()) return Map.of();
        List<String> codes = records.stream().map(r -> (String) r.get("goodsCode")).toList();
        String placeholders = String.join(",", codes.stream().map(c -> "?").toList());
        StringBuilder sql = new StringBuilder(
                "SELECT s.goods_code, COALESCE(SUM(COALESCE(s.available_qty, 0)), 0) AS available_qty "
                        + "FROM inv_stock_balance s WHERE s.warehouse = ? AND s.goods_code IN ("
                        + placeholders + ") ");
        List<Object> args = new ArrayList<>();
        args.add(identity.warehouseName());
        args.addAll(codes);
        var scope = dataScope.target().warehouse("s.warehouse").goodsColumn("s.goods_code").build();
        if (scope.isDenyAll()) return Map.of();
        scope.appendTo(sql, args);
        sql.append(" GROUP BY s.goods_code");
        Map<String, BigDecimal> result = new LinkedHashMap<>();
        jdbc.query(sql.toString(), rs -> {
            result.put(rs.getString("goods_code"), rs.getBigDecimal("available_qty"));
        }, args.toArray());
        return result;
    }

    private List<Map<String, Object>> saleUnits(Map<String, Object> goods, String customerCode,
                                                 BigDecimal baseAvailable) {
        String goodsCode = (String) goods.get("goodsCode");
        List<Map<String, Object>> units = parseUnits((String) goods.get("unitConfig"),
                (String) goods.get("baseUnit"), goods.get("standardPrice"));
        List<Map<String, Object>> result = new ArrayList<>();
        for (int index = 0; index < Math.min(units.size(), 3); index++) {
            Map<String, Object> source = units.get(index);
            boolean enabled = index == 0 || bool(source.get("enabled"), false);
            if (!enabled || !bool(source.get("isSaleUnit"), true)) continue;
            String unitName = text(source.get("unitName"));
            if (unitName.isEmpty() && index == 0) unitName = text(goods.get("baseUnit"));
            if (unitName.isEmpty()) continue;
            BigDecimal convertQty = index == 0 ? BigDecimal.ONE : decimal(source.get("convertQty"));
            if (convertQty == null || convertQty.signum() <= 0) {
                throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的单位换算率必须大于 0");
            }
            SalesPriceService.PriceQuote quote = prices.resolve(goodsCode, customerCode, index + 1);
            Map<String, Object> unit = new LinkedHashMap<>();
            unit.put("unitLevel", index + 1);
            unit.put("unitName", unitName);
            unit.put("convertQty", convertQty);
            unit.put("barcode", text(source.get("barcode")).isEmpty() && index == 0
                    ? goods.get("barcode") : source.get("barcode"));
            unit.put("minOrderQty", decimal(source.get("minOrderQty")));
            BigDecimal minPrice = decimal(source.get("minPrice"));
            // 单位未单设最低价时回退商品档案最低价，与服务端 LOW_PRICE 红线使用同一基准。
            unit.put("minPrice", minPrice == null ? goods.get("minSalePrice") : minPrice);
            unit.put("standardPrice", quote.standardPrice());
            unit.put("customerPrice", quote.customerPrice());
            unit.put("priceGroupPrice", quote.priceGroupPrice());
            unit.put("priceGroupCode", quote.priceGroupCode());
            unit.put("price", quote.price());
            unit.put("priceSource", quote.priceSource());
            unit.put("priceSourceText", quote.priceSourceText());
            unit.put("availableQty", baseAvailable.divide(convertQty, 4, RoundingMode.DOWN));
            result.add(unit);
        }
        return result;
    }

    private List<Map<String, Object>> parseUnits(String raw, String baseUnit, Object standardPrice) {
        if (raw == null || raw.isBlank()) {
            Map<String, Object> unit = new LinkedHashMap<>();
            unit.put("unitName", baseUnit);
            unit.put("convertQty", BigDecimal.ONE);
            unit.put("standardPrice", standardPrice);
            unit.put("enabled", true);
            unit.put("isSaleUnit", true);
            return List.of(unit);
        }
        try {
            List<Map<String, Object>> units = objectMapper.readValue(raw, List.class);
            if (units.isEmpty()) return parseUnits(null, baseUnit, standardPrice);
            return units;
        } catch (Exception ex) {
            throw new IllegalArgumentException("商品多单位档案格式不正确，请先维护商品档案", ex);
        }
    }

    /** 开单服务端重建明细：客户归属、商品数据范围、可售单位和权威价全部重新校验。 */
    public Map<String, Object> requirePricedSaleUnit(String customerCode, String goodsCode, int unitLevel) {
        customers.requireOwnedCustomer(customerCode);
        requireVisibleGoods(goodsCode);
        if (unitLevel < 1 || unitLevel > 3) throw new IllegalArgumentException("单位级别不正确");
        List<Map<String, Object>> rows = jdbc.query(
                "SELECT goods_code, goods_name, base_unit, barcode, tax_rate, standard_price, unit_config "
                        + "FROM base_goods WHERE goods_code = ?", (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("goodsCode", rs.getString("goods_code"));
                    row.put("goodsName", rs.getString("goods_name"));
                    row.put("baseUnit", rs.getString("base_unit"));
                    row.put("barcode", rs.getString("barcode"));
                    row.put("taxRate", rs.getString("tax_rate"));
                    row.put("standardPrice", rs.getBigDecimal("standard_price"));
                    row.put("unitConfig", rs.getString("unit_config"));
                    return row;
                }, goodsCode);
        if (rows.size() != 1) throw new IllegalArgumentException("商品不存在或不在当前数据范围");
        Map<String, Object> goods = rows.get(0);
        Map<String, Object> selected = null;
        for (Map<String, Object> unit : saleUnits(goods, customerCode, BigDecimal.ZERO)) {
            if (((Integer) unit.get("unitLevel")) == unitLevel) {
                selected = unit;
                break;
            }
        }
        if (selected == null) {
            throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的所选单位不可销售或已停用");
        }
        BigDecimal price = (BigDecimal) selected.get("price");
        if (price == null || price.signum() <= 0) {
            throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的所选单位未维护销售价格");
        }
        goods.remove("unitConfig");
        goods.put("unit", selected);
        return goods;
    }

    private String currentUnitName(String goodsCode, int level) {
        List<Map<String, Object>> rows = jdbc.query(
                "SELECT base_unit, barcode, standard_price, unit_config FROM base_goods WHERE goods_code = ?",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("baseUnit", rs.getString("base_unit"));
                    row.put("standardPrice", rs.getBigDecimal("standard_price"));
                    row.put("unitConfig", rs.getString("unit_config"));
                    return row;
                }, goodsCode);
        if (rows.isEmpty()) return null;
        List<Map<String, Object>> units = parseUnits((String) rows.get(0).get("unitConfig"),
                (String) rows.get(0).get("baseUnit"), rows.get(0).get("standardPrice"));
        if (level > units.size()) return null;
        String unitName = text(units.get(level - 1).get("unitName"));
        return unitName.isEmpty() && level == 1 ? text(rows.get(0).get("baseUnit")) : unitName;
    }

    private void requireVisibleGoods(String goodsCode) {
        String code = text(goodsCode);
        if (code.isEmpty()) throw new IllegalArgumentException("商品编码不能为空");
        StringBuilder sql = new StringBuilder(
                "SELECT g.goods_code FROM base_goods g WHERE g.goods_code = ? "
                        + "AND g.status = 'NORMAL' AND COALESCE(g.can_sale, TRUE) = TRUE ");
        List<Object> args = new ArrayList<>();
        args.add(code);
        var scope = dataScope.target().goodsColumn("g.goods_code").archiveMode().build();
        if (scope.isDenyAll()) sql.append(" AND 1 = 0"); else scope.appendTo(sql, args);
        if (jdbc.queryForList(sql.toString(), String.class, args.toArray()).size() != 1) {
            throw new IllegalArgumentException("商品不存在或不在当前数据范围");
        }
    }

    private static void appendExact(StringBuilder sql, List<Object> args, String column, Object raw) {
        String value = text(raw);
        if (value.isEmpty() || "ALL".equalsIgnoreCase(value) || "FAV".equalsIgnoreCase(value)) return;
        sql.append(" AND ").append(column).append(" = ?");
        args.add(value);
    }

    private static boolean bool(Object value, boolean fallback) {
        if (value == null) return fallback;
        if (value instanceof Boolean b) return b;
        String text = String.valueOf(value).trim();
        if (text.isEmpty()) return fallback;
        return "true".equalsIgnoreCase(text) || "1".equals(text) || "Y".equalsIgnoreCase(text);
    }

    private static BigDecimal decimal(Object value) {
        if (value == null || String.valueOf(value).isBlank()) return null;
        try {
            return new BigDecimal(String.valueOf(value));
        } catch (NumberFormatException ex) {
            return null;
        }
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private record QueryPart(StringBuilder sql, List<Object> args) {}
}
