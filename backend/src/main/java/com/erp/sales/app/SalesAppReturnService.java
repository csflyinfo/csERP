package com.erp.sales.app;

import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.datascope.DataScopeService;
import com.erp.common.util.BillNoGenerator;
import com.erp.sales.SalesPriceService;
import com.erp.system.OperationLogService;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.time.LocalDate;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/**
 * 业务员端销售退货（批二）：按单退货 BY_BILL / 按品退货 BY_GOODS。
 *
 * <p>身份、客户、仓库、来源归属、单位与价格全部服务端决定：
 * 身份只认 {@link SalesAppContext#requireIdentity()} 的 JWT 员工/仓库，
 * 客户归属走 {@link SalesAppCustomerService#requireOwnedCustomer}，
 * 来源发货单归属走历史 salesman_code 优先、唯一姓名兜底；
 * 申请头与明细的 applicant/归属字段不接受请求体覆盖。</p>
 *
 * <p>创建的退货单恒为 PENDING（待确认），由后台确认后复用现有
 * 推送仓库 → WMS 实收 → 实际入库 → 负向应收全链，APP 不绕过任何一步。
 * 按品退货的异常（超期/超量/无历史出库）只标记 exception_flag/exception_reason
 * 并停留 PENDING 待后台审核，绝不直接拒绝。</p>
 *
 * <p>金额/数量口径：数量 DECIMAL(18,4)、金额 DECIMAL(18,2)、换算率 DECIMAL(18,6)；
 * 明细落库 unit_level/convert_qty/base_qty 快照，入库/库存/金额全链同口径。</p>
 */
@Component
public class SalesAppReturnService {

    private static final List<String> RETURN_MODES = List.of("BY_BILL", "BY_GOODS");
    private static final List<String> STATUSES = List.of("DRAFT", "PENDING", "CONFIRMED", "APPROVED", "CANCELLED", "REJECTED");
    private static final BigDecimal ZERO = BigDecimal.ZERO;

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final SalesPriceService prices;
    private final BillNoGenerator billNoGen;
    private final OperationLogService opLog;
    private final DataScopeService dataScope;
    private final ObjectMapper objectMapper = new ObjectMapper();

    public SalesAppReturnService(JdbcTemplate jdbc, SalesAppContext context,
                                 SalesAppCustomerService customers, SalesPriceService prices,
                                 BillNoGenerator billNoGen, OperationLogService opLog,
                                 DataScopeService dataScope) {
        this.jdbc = jdbc;
        this.context = context;
        this.customers = customers;
        this.prices = prices;
        this.billNoGen = billNoGen;
        this.opLog = opLog;
        this.dataScope = dataScope;
    }

    // ========================================================================
    //  1. 可退发货单列表（本人 + 当前仓 + 归属客户 + 已审核 + 仍有可退行）
    // ========================================================================

    public PageResult<Map<String, Object>> outboundPage(PageRequest request) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();

        String customerCode = text(filters.get("customerCode")).trim();
        String customerName = null;
        if (!customerCode.isEmpty()) {
            customerName = str(customers.requireOwnedCustomer(customerCode).get("customerName"));
        }

        StringBuilder where = new StringBuilder(
                " FROM sales_outbound h WHERE h.status='APPROVED' AND h.warehouse = ? ");
        List<Object> args = new ArrayList<>();
        args.add(identity.warehouseName());
        appendOwnership(where, args, "h.salesman", "h.salesman_code", identity);
        if (customerName != null) {
            where.append(" AND h.customer = ?");
            args.add(customerName);
        }
        // 只剩可退行的发货单才展示（行已退完的单子列表不出现）
        where.append(" AND EXISTS (SELECT 1 FROM sales_outbound_detail d WHERE d.outbound_id = h.outbound_id "
                + "AND d.qty > COALESCE((SELECT SUM(rd.qty) FROM sales_return_apply_detail rd "
                + "JOIN sales_return_apply rh ON rh.apply_id = rd.apply_id "
                + "WHERE rd.source_detail_id = d.detail_id AND rh.status NOT IN ('CANCELLED','REJECTED')), 0))");

        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT h.outbound_id, h.outbound_no, h.bill_date, h.customer, h.warehouse, h.qty, h.amount "
                        + where + " ORDER BY h.bill_date DESC, h.outbound_no DESC LIMIT ? OFFSET ?",
                joinArgs(args, pageSize, (pageNo - 1) * pageSize));

        int windowDays = windowDays();
        Map<String, String[]> summaryByOutbound = goodsSummary(rows);
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("outboundNo", str(pick(row, "outbound_no")));
            r.put("billDate", pick(row, "bill_date"));
            String customerNameRow = str(pick(row, "customer"));
            r.put("customerName", customerNameRow);
            r.put("customerCode", customerCodeOf(customerNameRow, identity));
            r.put("warehouse", str(pick(row, "warehouse")));
            r.put("totalAmount", toBd(pick(row, "amount")));
            LocalDate billDate = parseDate(pick(row, "bill_date"), null);
            long ageDays = billDate == null ? Long.MAX_VALUE
                    : ChronoUnit.DAYS.between(billDate, LocalDate.now());
            r.put("sourceAgeDays", ageDays);
            boolean canReturn = ageDays <= windowDays;
            r.put("canReturn", canReturn);
            r.put("disabledReason", canReturn ? "" : "已超过 " + windowDays + " 天退货期限");
            String[] summary = summaryByOutbound == null ? null : summaryByOutbound.get(str(pick(row, "outbound_id")));
            if (summary != null) {
                r.put("goodsSummary", summary[0]);
                r.put("itemCount", Integer.parseInt(summary[1]));
            } else {
                r.put("goodsSummary", "");
                r.put("itemCount", 0);
            }
            records.add(r);
        }
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total, Map.of());
    }

    /** 页面内发货单的商品摘要与行数（一次查齐，避免 N+1）。返回 outbound_id → [摘要, 行数]。 */
    private Map<String, String[]> goodsSummary(List<Map<String, Object>> outbounds) {
        if (outbounds.isEmpty()) return Map.of();
        List<String> ids = outbounds.stream().map(r -> str(pick(r, "outbound_id"))).toList();
        String placeholders = String.join(",", ids.stream().map(i -> "?").toList());
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT outbound_id, goods_name, qty FROM sales_outbound_detail "
                        + "WHERE outbound_id IN (" + placeholders + ") AND qty > 0 ORDER BY goods_name",
                ids.toArray());
        Map<String, String[]> result = new LinkedHashMap<>();
        Map<String, List<String>> namesById = new LinkedHashMap<>();
        Map<String, Integer> countById = new LinkedHashMap<>();
        for (Map<String, Object> row : rows) {
            String id = str(pick(row, "outbound_id"));
            namesById.computeIfAbsent(id, k -> new ArrayList<>()).add(str(pick(row, "goods_name")));
            countById.merge(id, 1, Integer::sum);
        }
        for (String id : ids) {
            List<String> names = namesById.getOrDefault(id, List.of());
            StringBuilder summary = new StringBuilder();
            int distinct = names.isEmpty() ? 0 : 1;
            if (!names.isEmpty()) {
                summary.append(names.get(0));
                if (names.size() > 1 && !names.get(0).equals(names.get(1))) {
                    summary.append("、").append(names.get(1));
                }
                if (names.size() > 2) {
                    distinct = names.size();
                    summary.append(" 等").append(names.size()).append("种");
                }
            }
            result.put(id, new String[]{summary.toString(),
                    String.valueOf(countById.getOrDefault(id, 0))});
        }
        return result;
    }

    // ========================================================================
    //  2. 发货单详情（服务端重算可退量）
    // ========================================================================

    public Map<String, Object> outboundDetail(String outboundNo) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        if (outboundNo.isBlank()) throw new IllegalArgumentException("发货单号不能为空");
        List<Map<String, Object>> heads = jdbc.queryForList(
                "SELECT * FROM sales_outbound WHERE outbound_no = ? OR outbound_id = ?", outboundNo, outboundNo);
        if (heads.isEmpty() || !"APPROVED".equals(str(pick(heads.get(0), "status")))) {
            throw new IllegalArgumentException("销售发货单不存在或已不可退货");
        }
        Map<String, Object> head = heads.get(0);
        if (!identity.warehouseName().equals(str(pick(head, "warehouse")))) {
            throw new IllegalArgumentException("销售发货单不存在或已不可退货");
        }
        requireOwnedOutbound(head, identity);

        String realId = str(pick(head, "outbound_id"));
        String customerNameRow = str(pick(head, "customer"));
        List<Map<String, Object>> details = jdbc.queryForList("""
                SELECT d.detail_id, d.goods_code, d.goods_name, g.spec, d.unit_name, d.qty, d.price, d.amount,
                       d.batch_no, d.production_date,
                       COALESCE((SELECT SUM(rd.qty) FROM sales_return_apply_detail rd
                                 JOIN sales_return_apply rh ON rh.apply_id = rd.apply_id
                                 WHERE rd.source_detail_id = d.detail_id
                                   AND rh.status NOT IN ('CANCELLED', 'REJECTED')), 0) AS returned_qty
                FROM sales_outbound_detail d
                LEFT JOIN base_goods g ON g.goods_code = d.goods_code
                WHERE d.outbound_id = ?
                ORDER BY d.detail_id
                """, realId);

        List<Map<String, Object>> items = new ArrayList<>();
        for (Map<String, Object> d : details) {
            BigDecimal outboundQty = toBd(pick(d, "qty"));
            BigDecimal returnedQty = toBd(pick(d, "returned_qty"));
            BigDecimal returnableQty = outboundQty.subtract(returnedQty);
            if (returnableQty.signum() < 0) returnableQty = ZERO;
            UnitInfo unit = unitOfName(str(pick(d, "goods_code")), str(pick(d, "goods_name")),
                    str(pick(d, "unit_name")));
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("sourceDetailId", str(pick(d, "detail_id")));
            item.put("goodsCode", str(pick(d, "goods_code")));
            item.put("goodsName", str(pick(d, "goods_name")));
            item.put("spec", str(pick(d, "spec")));
            item.put("unitName", unit.name());
            item.put("unitLevel", unit.level());
            item.put("convertQty", unit.convertQty());
            item.put("originalQty", outboundQty);
            item.put("returnedQty", returnedQty);
            item.put("returnableQty", returnableQty);
            item.put("price", toBd(pick(d, "price")));
            item.put("amount", toBd(pick(d, "amount")));
            item.put("batchNo", str(pick(d, "batch_no")));
            item.put("productionDate", pick(d, "production_date"));
            items.add(item);
        }

        LocalDate billDate = parseDate(pick(head, "bill_date"), null);
        long ageDays = billDate == null ? Long.MAX_VALUE : ChronoUnit.DAYS.between(billDate, LocalDate.now());
        int windowDays = windowDays();
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("outboundNo", str(pick(head, "outbound_no")));
        result.put("billDate", pick(head, "bill_date"));
        result.put("customerCode", customerCodeOf(customerNameRow, identity));
        result.put("customerName", customerNameRow);
        result.put("warehouse", str(pick(head, "warehouse")));
        result.put("totalAmount", toBd(pick(head, "amount")));
        result.put("sourceAgeDays", ageDays);
        result.put("canReturn", ageDays <= windowDays);
        result.put("disabledReason", ageDays <= windowDays ? "" : "已超过 " + windowDays + " 天退货期限");
        result.put("items", items);
        return result;
    }

    // ========================================================================
    //  3. 按品退货商品列表（库存仅展示，不作为退货上限）
    // ========================================================================

    public PageResult<Map<String, Object>> goodsPage(PageRequest request) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();

        String customerCode = text(filters.get("customerCode")).trim();
        if (customerCode.isEmpty()) throw new IllegalArgumentException("请先选择客户");
        customers.requireOwnedCustomer(customerCode);

        QueryPart base = returnGoodsQuery(identity, customerCode, filters, false, true);

        Long total = jdbc.queryForObject("SELECT COUNT(*) " + base.sql(), Long.class, base.args().toArray());
        List<Map<String, Object>> goodsRows = jdbc.query((
                "SELECT g.goods_code, g.goods_name, g.spec, g.barcode, g.base_unit, g.standard_price, "
                        + "g.unit_config, g.tax_rate, g.brand_name AS brand, "
                        + "bc.category_code AS category_code, bc.category_name AS category_name, "
                        + "lo.last_order_time AS last_order_time "
                        + base.sql()
                        + " ORDER BY CASE WHEN lo.last_order_time IS NULL THEN 1 ELSE 0 END, "
                        + "lo.last_order_time DESC, g.goods_code LIMIT ? OFFSET ?"),
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("goodsCode", rs.getString("goods_code"));
                    row.put("goodsName", rs.getString("goods_name"));
                    row.put("spec", rs.getString("spec"));
                    row.put("barcode", rs.getString("barcode"));
                    row.put("baseUnit", rs.getString("base_unit"));
                    row.put("standardPrice", rs.getBigDecimal("standard_price"));
                    row.put("unitConfig", rs.getString("unit_config"));
                    row.put("taxRate", rs.getString("tax_rate"));
                    row.put("brand", rs.getString("brand"));
                    row.put("categoryCode", rs.getString("category_code"));
                    row.put("categoryName", rs.getString("category_name"));
                    var lastOrderTime = rs.getTimestamp("last_order_time");
                    row.put("lastOrderedAt", lastOrderTime == null ? null : lastOrderTime.toLocalDateTime().toString());
                    row.put("hasSold", lastOrderTime != null);
                    return row;
                },
                joinArgs(base.args(), pageSize, (pageNo - 1) * pageSize));

        Set<String> returned = SalesAppGoodsHistory.returnedGoodsCodes(jdbc, identity, customerCode,
                goodsRows.stream().map(g -> str(g.get("goodsCode"))).toList());
        Map<String, BigDecimal> stocks = availableStocks(identity, goodsRows);
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> goods : goodsRows) {
            Map<String, Object> r = new LinkedHashMap<>();
            String goodsCode = str(goods.get("goodsCode"));
            r.put("goodsCode", goodsCode);
            r.put("goodsName", goods.get("goodsName"));
            r.put("spec", goods.get("spec"));
            r.put("barcode", goods.get("barcode"));
            r.put("categoryCode", goods.get("categoryCode"));
            r.put("categoryName", goods.get("categoryName"));
            r.put("brand", goods.get("brand"));
            r.put("lastOrderedAt", goods.get("lastOrderedAt"));
            r.put("hasSold", goods.get("hasSold"));
            r.put("hasReturned", returned.contains(goodsCode));
            BigDecimal available = stocks.getOrDefault(goodsCode, ZERO);
            r.put("stockDisplay", plain(available) + str(goods.get("baseUnit")));
            r.put("units", saleUnits(goods, customerCode));
            records.add(r);
        }
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total, Map.of());
    }

    /** 按品退货筛选条件（分类/品牌/分类树），准入与商品列表一致：可售商品或兑换物。 */
    public Map<String, Object> goodsFilters(String customerCode) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        if (customerCode.isBlank()) throw new IllegalArgumentException("请先选择客户");
        customers.requireOwnedCustomer(customerCode);
        QueryPart base = returnGoodsQuery(identity, customerCode, Map.of(), true, false);
        List<String> categories = jdbc.queryForList(
                "SELECT DISTINCT g.category_name " + base.sql()
                        + " AND g.category_name IS NOT NULL AND g.category_name <> '' "
                        + "ORDER BY g.category_name", String.class, base.args().toArray());
        List<String> brands = jdbc.queryForList(
                "SELECT DISTINCT g.brand_name " + base.sql()
                        + " AND g.brand_name IS NOT NULL AND g.brand_name <> '' "
                        + "ORDER BY g.brand_name", String.class, base.args().toArray());
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("categories", categories);
        result.put("brands", brands);
        result.put("categoryTree", SalesAppCategoryTree.build(jdbc, base.sql(), base.args()));
        return result;
    }

    /**
     * 按品退货商品数据范围：NORMAL 且（可售 或 兑换物 goods_type='4'），
     * 不套用销售 can_sale 限制。库存筛选（inStock）发生在 COUNT/LIMIT 之前，
     * 保证分页 total 正确；库存仅展示，不限制退货数量。
     */
    private QueryPart returnGoodsQuery(SalesAppContext.SalesIdentity identity, String customerCode,
                                       Map<String, Object> filters, boolean ignoreFilters,
                                       boolean withLastOrder) {
        StringBuilder sql = new StringBuilder(" FROM base_goods g ");
        List<Object> args = new ArrayList<>();
        if (withLastOrder) {
            SalesAppGoodsHistory.LastOrderJoin lastOrder = SalesAppGoodsHistory.lastOrderJoin(identity, customerCode);
            sql.append(lastOrder.sql());
            args.addAll(lastOrder.args());
        }
        sql.append("LEFT JOIN base_category bc ON bc.category_name = g.category_name "
                + "WHERE g.status = 'NORMAL' AND (COALESCE(g.can_sale, TRUE) = TRUE OR g.goods_type = '4') ");
        var scope = dataScope.target().goodsColumn("g.goods_code").archiveMode().build();
        if (scope.isDenyAll()) {
            sql.append(" AND 1 = 0");
        } else {
            scope.appendTo(sql, args);
        }
        if (!ignoreFilters) {
            String keyword = text(filters.get("keyword")).trim();
            if (!keyword.isEmpty()) {
                String like = "%" + keyword.toUpperCase(Locale.ROOT) + "%";
                sql.append(" AND (UPPER(g.goods_code) LIKE ? OR UPPER(g.goods_name) LIKE ? "
                        + "OR UPPER(g.barcode) LIKE ? OR UPPER(g.simple_code) LIKE ? "
                        + "OR UPPER(g.unit_config) LIKE ?)");
                for (int i = 0; i < 5; i++) args.add(like);
            }
            if (filters.get("categoryNames") instanceof List<?> rawCategories) {
                // 父分类展开后代筛选：精确 IN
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
                String categoryName = text(filters.get("categoryName")).trim();
                if (!categoryName.isEmpty() && !"ALL".equalsIgnoreCase(categoryName)
                        && !"FAV".equalsIgnoreCase(categoryName)) {
                    sql.append(" AND g.category_name = ?");
                    args.add(categoryName);
                }
            }
            String categoryCode = text(filters.get("categoryCode")).trim();
            if (!categoryCode.isEmpty()) {
                sql.append(" AND EXISTS (SELECT 1 FROM base_category c WHERE c.category_name = g.category_name "
                        + "AND c.category_code = ?)");
                args.add(categoryCode);
            }
            if (filters.get("brandNames") instanceof List<?> rawBrands) {
                List<String> brands = rawBrands.stream().map(v -> text(v))
                        .filter(v -> !v.isEmpty() && !"ALL".equalsIgnoreCase(v))
                        .distinct().toList();
                if (!brands.isEmpty()) {
                    sql.append(" AND g.brand_name IN (")
                            .append(String.join(",", brands.stream().map(v -> "?").toList()))
                            .append(")");
                    args.addAll(brands);
                }
            } else {
                String brand = text(filters.get("brand")).trim();
                if (!brand.isEmpty()) {
                    sql.append(" AND g.brand_name = ?");
                    args.add(brand);
                }
            }
            // inStock：null/缺省不过滤；true 有可用库存；false 无库存（含无库存余额行）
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

    private Map<String, BigDecimal> availableStocks(SalesAppContext.SalesIdentity identity,
                                                    List<Map<String, Object>> goodsRows) {
        if (goodsRows.isEmpty()) return Map.of();
        List<String> codes = goodsRows.stream().map(g -> str(g.get("goodsCode"))).toList();
        String placeholders = String.join(",", codes.stream().map(c -> "?").toList());
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT goods_code, COALESCE(SUM(COALESCE(available_qty, 0)), 0) AS available_qty "
                        + "FROM inv_stock_balance WHERE warehouse = ? AND goods_code IN (" + placeholders
                        + ") GROUP BY goods_code",
                joinArgs(List.of(identity.warehouseName()), codes.toArray()));
        Map<String, BigDecimal> result = new LinkedHashMap<>();
        for (Map<String, Object> row : rows) {
            result.put(str(pick(row, "goods_code")), toBd(pick(row, "available_qty")));
        }
        return result;
    }

    /** 商品可退货单位：与商品选择页一致（第 1 档恒可用，后续档需 enabled + isSaleUnit）。 */
    private List<Map<String, Object>> saleUnits(Map<String, Object> goods, String customerCode) {
        String goodsCode = str(goods.get("goodsCode"));
        List<Map<String, Object>> units = parseUnits(str(goods.get("unitConfig")),
                str(goods.get("baseUnit")), goods.get("standardPrice"));
        List<Map<String, Object>> result = new ArrayList<>();
        for (int index = 0; index < Math.min(units.size(), 3); index++) {
            Map<String, Object> source = units.get(index);
            boolean enabled = index == 0 || bool(source.get("enabled"), false);
            if (!enabled || !bool(source.get("isSaleUnit"), true)) continue;
            String unitName = text(source.get("unitName"));
            if (unitName.isEmpty() && index == 0) unitName = str(goods.get("baseUnit"));
            if (unitName.isEmpty()) continue;
            BigDecimal convertQty = index == 0 ? BigDecimal.ONE : decimal(source.get("convertQty"));
            if (convertQty == null || convertQty.signum() <= 0) {
                throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的单位换算率必须大于 0");
            }
            BigDecimal price = prices.resolve(goodsCode, customerCode, index + 1).price();
            Map<String, Object> unit = new LinkedHashMap<>();
            unit.put("unitLevel", index + 1);
            unit.put("unitName", unitName);
            unit.put("convertQty", convertQty);
            unit.put("barcode", text(source.get("barcode")).isEmpty() && index == 0
                    ? goods.get("barcode") : source.get("barcode"));
            unit.put("price", price);
            result.add(unit);
        }
        return result;
    }

    // ========================================================================
    //  4. 创建退货（BY_BILL / BY_GOODS，恒 PENDING）
    // ========================================================================

    @Transactional
    public Map<String, Object> create(Map<String, Object> request) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        String returnMode = text(request.get("returnMode")).trim().toUpperCase(Locale.ROOT);
        if (!RETURN_MODES.contains(returnMode)) throw new IllegalArgumentException("退货方式不正确");
        String customerCode = text(request.get("customerCode")).trim();
        if (customerCode.isEmpty()) throw new IllegalArgumentException("客户不能为空");
        String customerName = str(customers.requireOwnedCustomer(customerCode).get("customerName"));
        String returnReason = text(request.get("returnReason")).trim();
        if (returnReason.isEmpty()) throw new IllegalArgumentException("请选择退货原因");
        if (returnReason.length() > 200) throw new IllegalArgumentException("退货原因不能超过 200 字");
        String remark = text(request.get("remark")).trim();
        if (remark.length() > 500) throw new IllegalArgumentException("备注不能超过 500 字");
        List<?> rawItems = request.get("items") instanceof List<?> l ? l : null;
        if (rawItems == null || rawItems.isEmpty()) throw new IllegalArgumentException("退货明细不能为空");
        if (rawItems.size() > 100) throw new IllegalArgumentException("单笔退货最多 100 行明细");

        LocalDate today = LocalDate.now();
        String sourceOutboundNo = "";
        List<Map<String, Object>> lines = new ArrayList<>();
        List<String> anomalyCodes = new ArrayList<>();
        List<String> anomalyReasons = new ArrayList<>();

        if ("BY_BILL".equals(returnMode)) {
            sourceOutboundNo = text(request.get("sourceOutboundNo")).trim();
            if (sourceOutboundNo.isEmpty()) throw new IllegalArgumentException("按单退货必须选择来源发货单");
            // 锁定来源发货单头 + 明细行，并发超退在锁上串行化
            Map<String, Object> outbound = lockOutbound(sourceOutboundNo);
            String status = str(pick(outbound, "status"));
            if (!"APPROVED".equals(status)) {
                throw new IllegalArgumentException("仅已审核的发货单可退货，当前状态：" + status);
            }
            if (!identity.warehouseName().equals(str(pick(outbound, "warehouse")))) {
                throw new IllegalArgumentException("来源发货单不属于当前仓库，无法退货");
            }
            if (!customerName.equals(str(pick(outbound, "customer")))) {
                throw new IllegalArgumentException("来源发货单客户与所选客户不一致");
            }
            requireOwnedOutbound(outbound, identity);
            LocalDate billDate = parseDate(pick(outbound, "bill_date"), null);
            long ageDays = billDate == null ? Long.MAX_VALUE : ChronoUnit.DAYS.between(billDate, today);
            if (ageDays > windowDays()) {
                throw new IllegalArgumentException("来源发货单已超过 " + windowDays() + " 天退货期限，无法退货");
            }
            // 单请求内同源行重复拒绝：同一发货单明细行拆两行会各自通过可退量校验，
            // 从而绕过"每行 ≤ 可退量"的总额约束，造成超退（与 PC 路径同一口径）
            Set<String> seenDetails = new HashSet<>();
            for (Object item : rawItems) {
                Map<String, Object> line = buildByBillLine(item, outbound, identity);
                String src = str(line.get("sourceDetailId"));
                if (!seenDetails.add(src)) {
                    throw new IllegalArgumentException("商品明细已在退货明细中，请勿重复添加");
                }
                lines.add(line);
            }
        } else {
            for (Object item : rawItems) {
                lines.add(buildByGoodsLine(item, customerCode, customerName, identity, today,
                        anomalyCodes, anomalyReasons));
            }
        }

        String exceptionFlag = anomalyCodes.isEmpty() ? null : anomalyCodes.get(0);
        String exceptionReason = anomalyReasons.isEmpty() ? null : String.join("；", anomalyReasons);

        BigDecimal totalQty = ZERO;
        BigDecimal totalAmount = ZERO;
        for (Map<String, Object> line : lines) {
            totalQty = totalQty.add(toBd(line.get("qty")));
            totalAmount = totalAmount.add(toBd(line.get("amount")));
        }

        String applyId = "SRA" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
        String applyNo = billNoGen.nextNo(BillNoGenerator.BillType.SALES_RETURN_REQ, "sales_return_apply", "apply_no");

        jdbc.update("""
                INSERT INTO sales_return_apply(apply_id, apply_no, source_outbound_no,
                    customer_code, customer_name, warehouse, bill_date,
                    qty, return_qty, amount, return_amount, return_reason, status,
                    return_type, logistics_status, salesman, salesman_code,
                    creator_name, creator_employee_id, source_type, exception_flag, exception_reason, remark)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', 'WAREHOUSE', '未安排',
                    ?, ?, ?, ?, ?, ?, ?, ?)
                """, applyId, applyNo, sourceOutboundNo.isBlank() ? null : sourceOutboundNo,
                customerCode, customerName, identity.warehouseName(), today,
                totalQty, totalQty, totalAmount, totalAmount, returnReason,
                identity.salesmanName(), identity.salesmanCode(),
                identity.salesmanName(), identity.employeeId(),
                returnMode, exceptionFlag, exceptionReason, remark);

        for (Map<String, Object> line : lines) {
            insertReturnDetail(applyId, line);
        }

        log("sales.return.order", "CREATE", applyNo,
                "业务员创建退货单（" + ("BY_BILL".equals(returnMode) ? "按单" : "按品") + "，待确认"
                        + (exceptionFlag == null ? "" : "，异常标记 " + exceptionFlag + " 待后台审核") + "）");
        return detail(applyNo);
    }

    /** 按单退货行：来源明细锁行、归属与单位校验、服务端重算可退量。 */
    @SuppressWarnings("unchecked")
    private Map<String, Object> buildByBillLine(Object item, Map<String, Object> outbound,
                                                SalesAppContext.SalesIdentity identity) {
        Map<String, Object> raw = item instanceof Map<?, ?> m ? (Map<String, Object>) m : Map.of();
        String goodsCode = text(raw.get("goodsCode")).trim();
        if (goodsCode.isEmpty()) throw new IllegalArgumentException("商品编码不能为空");
        int unitLevel = intValue(raw.get("unitLevel"), 1);
        if (unitLevel < 1 || unitLevel > 3) throw new IllegalArgumentException("单位级别不正确");
        BigDecimal qty = parseDecimal(raw.get("qty"), "退货数量");
        if (qty.signum() <= 0) throw new IllegalArgumentException("退货数量必须大于 0");
        requireScale4(qty, "退货数量");
        String sourceDetailId = text(raw.get("sourceDetailId")).trim();
        if (sourceDetailId.isEmpty()) throw new IllegalArgumentException("按单退货必须选择发货单明细");

        // 来源明细行加锁：并发超退在此串行化（占用数在锁后重算）
        Map<String, Object> d = lockOutboundDetail(sourceDetailId);
        if (d.isEmpty()) throw new IllegalArgumentException("发货单明细不存在：" + sourceDetailId);
        if (!str(pick(d, "outbound_id")).equals(str(pick(outbound, "outbound_id")))) {
            throw new IllegalArgumentException("商品明细不属于所选发货单，请重新选择");
        }
        if (!goodsCode.equals(str(pick(d, "goods_code")))) {
            throw new IllegalArgumentException("商品编码与发货单明细不一致");
        }

        String goodsName = strOrDefault(pick(d, "goods_name"), goodsCode);
        UnitInfo unit = unitOfName(goodsCode, goodsName, str(pick(d, "unit_name")));
        String detailUnit = str(pick(d, "unit_name"));
        if (!detailUnit.isBlank() && !detailUnit.equals(unit.name())) {
            throw new IllegalArgumentException("商品「" + goodsName + "」退货单位与发货单单位不一致");
        }
        if (unit.level() != unitLevel) {
            throw new IllegalArgumentException("商品「" + goodsName + "」退货单位与发货单单位不一致");
        }

        BigDecimal outboundQty = toBd(pick(d, "qty"));
        BigDecimal occupied = occupiedQty(sourceDetailId);
        BigDecimal returnable = outboundQty.subtract(occupied);
        if (returnable.signum() < 0) returnable = ZERO;
        if (qty.compareTo(returnable) > 0) {
            throw new IllegalArgumentException("商品「" + goodsName + "」退货数量 " + plain(qty)
                    + " 超过可退数量 " + plain(returnable));
        }

        BigDecimal convertQty = unit.convertQty();
        BigDecimal baseQty = qty.multiply(convertQty);
        requireScale4(baseQty, "商品「" + goodsName + "」换算后的基本单位数量");
        BigDecimal price = toBd(pick(d, "price"));
        String lineReason = text(raw.get("lineReason")).trim();
        if (lineReason.length() > 200) throw new IllegalArgumentException("行备注不能超过 200 字");
        // 税率服务端决定：商品档案税率为准，缺省 13%（不信任请求体）
        List<String> taxRows = jdbc.queryForList(
                "SELECT tax_rate FROM base_goods WHERE goods_code = ?", String.class, goodsCode);
        String taxRate = taxRows.isEmpty() || str(taxRows.get(0)).isBlank() ? "13%" : str(taxRows.get(0));

        Map<String, Object> line = new LinkedHashMap<>();
        line.put("goodsCode", goodsCode);
        line.put("goodsName", goodsName);
        line.put("spec", str(pick(d, "spec")));
        line.put("unitName", unit.name());
        line.put("unitLevel", unit.level());
        line.put("convertQty", convertQty);
        line.put("qty", qty);
        line.put("baseQty", baseQty);
        line.put("price", price);
        line.put("amount", qty.multiply(price).setScale(2, RoundingMode.HALF_UP));
        line.put("returnableQty", returnable);
        line.put("batchNo", str(pick(d, "batch_no")));
        line.put("productionDate", pick(d, "production_date"));
        line.put("sourceOutboundNo", str(pick(outbound, "outbound_no")));
        line.put("sourceDetailId", sourceDetailId);
        line.put("taxRate", taxRate);
        line.put("lineReason", lineReason);
        line.put("priceAdjustReason", "");
        return line;
    }

    /** 按品退货行：权威价 + 改价原因 + 行原因 + 异常评估（超期/超量/无历史仅标记待审）。 */
    @SuppressWarnings("unchecked")
    private Map<String, Object> buildByGoodsLine(Object item, String customerCode, String customerName,
                                                 SalesAppContext.SalesIdentity identity, LocalDate today,
                                                 List<String> anomalyCodes, List<String> anomalyReasons) {
        Map<String, Object> raw = item instanceof Map<?, ?> m ? (Map<String, Object>) m : Map.of();
        String goodsCode = text(raw.get("goodsCode")).trim();
        if (goodsCode.isEmpty()) throw new IllegalArgumentException("商品编码不能为空");
        int unitLevel = intValue(raw.get("unitLevel"), 1);
        if (unitLevel < 1 || unitLevel > 3) throw new IllegalArgumentException("单位级别不正确");
        BigDecimal qty = parseDecimal(raw.get("qty"), "退货数量");
        if (qty.signum() <= 0) throw new IllegalArgumentException("退货数量必须大于 0");
        requireScale4(qty, "退货数量");

        Map<String, Object> goods = requireReturnableGoods(goodsCode);
        String goodsName = str(goods.get("goodsName"));
        UnitInfo unit = saleUnitAt(goods, unitLevel);
        BigDecimal convertQty = unit.convertQty();
        BigDecimal baseQty = qty.multiply(convertQty);
        requireScale4(baseQty, "商品「" + goodsName + "」换算后的基本单位数量");

        BigDecimal authoritative = prices.resolve(goodsCode, customerCode, unitLevel).price();
        String priceAdjustReason = text(raw.get("priceAdjustReason")).trim();
        if (priceAdjustReason.length() > 200) throw new IllegalArgumentException("改价原因不能超过 200 字");
        BigDecimal price;
        Object rawPrice = raw.get("price");
        if (rawPrice == null || text(rawPrice).isBlank()) {
            price = authoritative;
        } else {
            price = parseDecimal(rawPrice, "商品「" + goodsName + "」的退货价格");
            if (price.signum() < 0) {
                throw new IllegalArgumentException("商品「" + goodsName + "」的退货价格不能为负数");
            }
            if (price.compareTo(authoritative) != 0 && priceAdjustReason.isEmpty()) {
                throw new IllegalArgumentException("商品「" + goodsName + "」修改退货价格必须填写调整原因");
            }
        }
        String lineReason = text(raw.get("lineReason")).trim();
        if (lineReason.length() > 200) throw new IllegalArgumentException("行备注不能超过 200 字");

        BigDecimal remaining = evaluateByGoodsAnomaly(goodsCode, goodsName, baseQty,
                customerCode, customerName, today, anomalyCodes, anomalyReasons);

        Map<String, Object> line = new LinkedHashMap<>();
        line.put("goodsCode", goodsCode);
        line.put("goodsName", goodsName);
        line.put("spec", goods.get("spec"));
        line.put("unitName", unit.name());
        line.put("unitLevel", unit.level());
        line.put("convertQty", convertQty);
        line.put("qty", qty);
        line.put("baseQty", baseQty);
        line.put("price", price);
        line.put("amount", qty.multiply(price).setScale(2, RoundingMode.HALF_UP));
        line.put("returnableQty", remaining);
        line.put("batchNo", "");
        line.put("productionDate", null);
        line.put("sourceOutboundNo", "");
        line.put("sourceDetailId", "");
        line.put("taxRate", strOrDefault(goods.get("taxRate"), "13%"));
        line.put("lineReason", lineReason);
        line.put("priceAdjustReason", priceAdjustReason);
        return line;
    }

    /**
     * 按品异常评估：期限内历史出库（基本单位）为上限，超量/超期/无历史只标记异常。
     *
     * @return 剩余可退基本单位（仅展示，不构成硬上限）
     */
    private BigDecimal evaluateByGoodsAnomaly(String goodsCode, String goodsName, BigDecimal baseQty,
                                              String customerCode, String customerName,
                                              LocalDate today, List<String> codes, List<String> reasons) {
        int windowDays = windowDays();
        LocalDate windowStart = today.minusDays(windowDays - 1L);
        List<Map<String, Object>> historyRows = jdbc.queryForList("""
                SELECT h.bill_date, d.small_unit_qty, d.qty, d.unit_name
                FROM sales_outbound_detail d
                JOIN sales_outbound h ON h.outbound_id = d.outbound_id
                WHERE h.status = 'APPROVED' AND h.customer = ? AND d.goods_code = ?
                  AND COALESCE(d.qty, 0) > 0
                ORDER BY h.bill_date DESC
                """, customerName, goodsCode);
        if (historyRows.isEmpty()) {
            codes.add("NO_HISTORY");
            reasons.add("商品「" + goodsName + "」无历史出库记录，需后台审核");
            return ZERO;
        }
        LocalDate lastDate = parseDate(pick(historyRows.get(0), "bill_date"), null);
        if (lastDate == null || lastDate.isBefore(windowStart)) {
            codes.add("OVER_AGE");
            reasons.add("商品「" + goodsName + "」最近出库距今超过 " + windowDays + " 天，需后台审核");
            return ZERO;
        }
        BigDecimal historyBase = ZERO;
        for (Map<String, Object> row : historyRows) {
            LocalDate d = parseDate(pick(row, "bill_date"), null);
            if (d == null || d.isBefore(windowStart)) continue;
            BigDecimal small = toBd(pick(row, "small_unit_qty"));
            if (small.signum() > 0) {
                historyBase = historyBase.add(small);
            } else {
                historyBase = historyBase.add(toBd(pick(row, "qty"))
                        .multiply(unitFactor(goodsCode, str(pick(row, "unit_name")))));
            }
        }
        BigDecimal returnedBase = toBd(jdbc.queryForObject("""
                SELECT COALESCE(SUM(rd.base_qty), 0) FROM sales_return_apply_detail rd
                JOIN sales_return_apply rh ON rh.apply_id = rd.apply_id
                WHERE rd.goods_code = ? AND rh.customer_code = ? AND rh.status NOT IN ('CANCELLED', 'REJECTED')
                """, BigDecimal.class, goodsCode, customerCode));
        BigDecimal remaining = historyBase.subtract(returnedBase);
        if (remaining.signum() < 0) remaining = ZERO;
        if (baseQty.compareTo(remaining) > 0) {
            codes.add("OVER_LIMIT");
            reasons.add("商品「" + goodsName + "」退货数量超出历史出库可退上限，需后台审核");
        }
        return remaining;
    }

    // ========================================================================
    //  5. 我的退货列表（statusCounts 放 PageResult.summary）
    // ========================================================================

    public PageResult<Map<String, Object>> page(PageRequest request) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        Map<String, Object> filters = request.filters() == null ? Map.of() : request.filters();
        int pageNo = request.safePageNo();
        int pageSize = request.safePageSize();

        String status = text(filters.get("status")).trim();
        if (!status.isEmpty() && !"ALL".equals(status) && !STATUSES.contains(status)) {
            throw new IllegalArgumentException("退货单状态不正确");
        }
        String returnMode = text(filters.get("returnMode")).trim();
        if (!returnMode.isEmpty() && !"ALL".equals(returnMode) && !RETURN_MODES.contains(returnMode)) {
            throw new IllegalArgumentException("退货方式不正确");
        }
        String customerCode = text(filters.get("customerCode")).trim();
        if (!customerCode.isEmpty()) customers.requireOwnedCustomer(customerCode);

        QueryPart base = baseWhere(identity, returnMode, customerCode);
        // 列表自己的状态条件不能污染状态计数共用的 base SQL/参数。
        StringBuilder where = new StringBuilder(base.sql());
        List<Object> args = new ArrayList<>(base.args());
        if (!status.isEmpty() && !"ALL".equals(status)) {
            where.append(" AND a.status = ?");
            args.add(status);
        }

        Long total = jdbc.queryForObject("SELECT COUNT(*)" + where, Long.class, args.toArray());
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.apply_no, a.source_type, a.status, a.customer_code, a.customer_name, "
                        + "a.qty, a.return_qty, a.amount, a.return_amount, a.inbound_qty, a.inbound_amount, "
                        + "a.create_time, a.exception_flag, a.exception_reason "
                        + where + " ORDER BY a.create_time DESC, a.apply_no DESC LIMIT ? OFFSET ?",
                joinArgs(args, pageSize, (pageNo - 1) * pageSize));
        List<Map<String, Object>> records = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("applyNo", str(pick(row, "apply_no")));
            r.put("returnMode", strOrDefault(pick(row, "source_type"), "BY_BILL"));
            r.put("status", str(pick(row, "status")));
            r.put("statusText", statusText(str(pick(row, "status"))));
            r.put("customerCode", str(pick(row, "customer_code")));
            r.put("customerName", str(pick(row, "customer_name")));
            r.put("qty", toBd(pick(row, "qty")));
            r.put("amount", toBd(pick(row, "amount")));
            r.put("returnQty", toBd(pick(row, "return_qty")));
            r.put("returnAmount", toBd(pick(row, "return_amount")));
            r.put("inboundQty", toBd(pick(row, "inbound_qty")));
            r.put("inboundAmount", toBd(pick(row, "inbound_amount")));
            r.put("createdAt", pick(row, "create_time"));
            r.put("exceptionFlag", nullSafe(pick(row, "exception_flag")));
            r.put("exceptionReason", nullSafe(pick(row, "exception_reason")));
            records.add(r);
        }

        Map<String, Long> counts = statusCounts(base);
        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("statusCounts", counts);
        summary.put("all", counts.values().stream().mapToLong(Long::longValue).sum());
        return new PageResult<>(records, pageNo, pageSize, total == null ? 0 : total, summary);
    }

    private QueryPart baseWhere(SalesAppContext.SalesIdentity identity,
                                String returnMode, String customerCode) {
        StringBuilder sql = new StringBuilder(
                " FROM sales_return_apply a WHERE a.warehouse = ? ");
        List<Object> args = new ArrayList<>();
        args.add(identity.warehouseName());
        appendOwnership(sql, args, "a.salesman", "a.salesman_code", identity);
        if (!returnMode.isEmpty() && !"ALL".equals(returnMode)) {
            sql.append(" AND a.source_type = ?");
            args.add(returnMode);
        }
        if (!customerCode.isEmpty()) {
            sql.append(" AND a.customer_code = ?");
            args.add(customerCode);
        }
        return new QueryPart(sql, args);
    }

    private Map<String, Long> statusCounts(QueryPart base) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT a.status, COUNT(*) AS cnt " + base.sql() + " GROUP BY a.status", base.args().toArray());
        Map<String, Long> counts = new LinkedHashMap<>();
        for (String s : STATUSES) counts.put(s, 0L);
        for (Map<String, Object> row : rows) {
            String status = str(pick(row, "status"));
            if (counts.containsKey(status)) counts.put(status, ((Number) pick(row, "cnt")).longValue());
        }
        return counts;
    }

    // ========================================================================
    //  6. 退货详情（时间线聚合申请→确认→推仓→入库→负向应收）
    // ========================================================================

    public Map<String, Object> detail(String applyNo) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        if (applyNo.isBlank()) throw new IllegalArgumentException("退货单号不能为空");
        Map<String, Object> head = findOwnedApply(applyNo, identity);
        if (head == null) throw new IllegalArgumentException("销售退货单不存在");
        String applyId = str(pick(head, "apply_id"));
        String status = str(pick(head, "status"));

        Map<String, Object> result = new LinkedHashMap<>();
        result.put("applyNo", str(pick(head, "apply_no")));
        result.put("returnMode", strOrDefault(pick(head, "source_type"), "BY_BILL"));
        result.put("status", status);
        result.put("statusText", statusText(status));
        result.put("customerCode", str(pick(head, "customer_code")));
        result.put("customerName", str(pick(head, "customer_name")));
        result.put("warehouse", str(pick(head, "warehouse")));
        result.put("sourceOutboundNo", nullSafe(pick(head, "source_outbound_no")));
        result.put("qty", toBd(pick(head, "qty")));
        result.put("amount", toBd(pick(head, "amount")));
        result.put("returnQty", toBd(pick(head, "return_qty")));
        result.put("returnAmount", toBd(pick(head, "return_amount")));
        result.put("inboundQty", toBd(pick(head, "inbound_qty")));
        result.put("inboundAmount", toBd(pick(head, "inbound_amount")));
        result.put("createdAt", pick(head, "create_time"));
        result.put("returnReason", nullSafe(pick(head, "return_reason")));
        result.put("remark", nullSafe(pick(head, "remark")));
        result.put("exceptionFlag", nullSafe(pick(head, "exception_flag")));
        result.put("exceptionReason", nullSafe(pick(head, "exception_reason")));

        List<Map<String, Object>> detailRows = jdbc.queryForList("""
                SELECT d.detail_id, d.goods_code, d.goods_name, g.spec, d.unit_name, d.qty, d.price, d.amount,
                       d.returnable_qty, d.batch_no, d.production_date, d.signed_qty, d.inbound_qty,
                       d.unit_level, d.convert_qty, d.base_qty, d.line_reason, d.price_adjust_reason,
                       d.source_outbound_no, d.source_detail_id
                FROM sales_return_apply_detail d
                LEFT JOIN base_goods g ON g.goods_code = d.goods_code
                WHERE d.apply_id = ?
                ORDER BY d.detail_id
                """, applyId);
        List<Map<String, Object>> items = new ArrayList<>();
        for (Map<String, Object> row : detailRows) {
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("sourceDetailId", nullSafe(pick(row, "source_detail_id")));
            item.put("sourceOutboundNo", nullSafe(pick(row, "source_outbound_no")));
            item.put("goodsCode", str(pick(row, "goods_code")));
            item.put("goodsName", str(pick(row, "goods_name")));
            item.put("spec", str(pick(row, "spec")));
            item.put("unitName", str(pick(row, "unit_name")));
            item.put("unitLevel", pick(row, "unit_level"));
            item.put("convertQty", pick(row, "convert_qty"));
            item.put("baseQty", pick(row, "base_qty"));
            item.put("qty", toBd(pick(row, "qty")));
            item.put("price", toBd(pick(row, "price")));
            item.put("amount", toBd(pick(row, "amount")));
            item.put("returnableQty", toBd(pick(row, "returnable_qty")));
            item.put("batchNo", nullSafe(pick(row, "batch_no")));
            item.put("productionDate", pick(row, "production_date"));
            item.put("lineReason", nullSafe(pick(row, "line_reason")));
            item.put("priceAdjustReason", nullSafe(pick(row, "price_adjust_reason")));
            items.add(item);
        }
        result.put("items", items);
        result.put("allowedActions", "PENDING".equals(status)
                ? List.of(Map.of("code", "CANCEL", "enabled", true, "reason", ""))
                : List.of());
        result.put("timeline", buildTimeline(head));
        return result;
    }

    /** 时间线：申请 → 审核确认 → 推仓/调度 → 实际入库 → 负向应收；缺失环节不补、时间不伪造。 */
    private List<Map<String, Object>> buildTimeline(Map<String, Object> head) {
        String applyNo = str(pick(head, "apply_no"));
        String status = str(pick(head, "status"));
        List<Map<String, Object>> stages = new ArrayList<>();
        addStage(stages, "APPLY", "申请提交", pick(head, "create_time"),
                strOrDefault(pick(head, "creator_name"), "系统管理员"), "退货申请已提交，等待审核确认");
        if (pick(head, "confirmed_time") != null) {
            addStage(stages, "CONFIRM", "审核确认", pick(head, "confirmed_time"),
                    strOrDefault(pick(head, "confirmed_user"), "系统管理员"), "退货申请已确认，可流转下一步");
        }
        if ("REJECTED".equals(status)) {
            addStage(stages, "REJECT", "已驳回", pick(head, "audit_time"),
                    strOrDefault(pick(head, "audit_user"), "系统管理员"), "退货申请已驳回，单据关闭");
        }
        if (pick(head, "cancel_time") != null) {
            addStage(stages, "CANCEL", "已撤回", pick(head, "cancel_time"),
                    strOrDefault(pick(head, "cancel_user"), ""), "退货申请已撤回，可退额度已释放");
        }
        if (pick(head, "push_time") != null) {
            addStage(stages, "PUSH", "已推送仓库", pick(head, "push_time"),
                    strOrDefault(pick(head, "push_user"), "系统管理员"), "已推送仓库，生成退货入库单等待收货");
        }
        if (pick(head, "arrange_time") != null) {
            addStage(stages, "ARRANGE", "已安排调度", pick(head, "arrange_time"),
                    strOrDefault(pick(head, "driver_name"), "系统管理员"), "已安排调度，由司机上门回收");
        }
        List<Map<String, Object>> sriRows = jdbc.queryForList(
                "SELECT inbound_no, qty, amount, audit_user, audit_time FROM sales_return_inbound "
                        + "WHERE source_apply_no = ? AND audit_time IS NOT NULL ORDER BY audit_time",
                applyNo);
        for (Map<String, Object> sri : sriRows) {
            addStage(stages, "INBOUND", "仓库已入库", pick(sri, "audit_time"),
                    strOrDefault(pick(sri, "audit_user"), "系统管理员"),
                    "退货入库单 " + str(pick(sri, "inbound_no")) + " 已审核，实际入库 "
                            + plain(toBd(pick(sri, "qty"))) + " 件，金额 " + plain(toBd(pick(sri, "amount"))));
        }
        List<Map<String, Object>> arRows = jdbc.queryForList(
                "SELECT ar_no, ar_amount FROM fin_ar WHERE source_bill = ?", applyNo);
        if (!arRows.isEmpty() && !"REJECTED".equals(status) && !"CANCELLED".equals(status)) {
            addStage(stages, "AR", "应收冲减", pick(head, "audit_time"),
                    strOrDefault(pick(head, "audit_user"), "系统管理员"),
                    "按退货金额 " + plain(toBd(pick(arRows.get(0), "ar_amount")).abs())
                            + " 冲减应收（" + str(pick(arRows.get(0), "ar_no")) + "）");
        }
        stages.sort((a, b) -> {
            Object ta = a.get("time");
            Object tb = b.get("time");
            if (ta == null && tb == null) return 0;
            if (ta == null) return 1;
            if (tb == null) return -1;
            return String.valueOf(ta).compareTo(String.valueOf(tb));
        });
        for (int i = 0; i < stages.size(); i++) {
            stages.get(i).put("state", i == stages.size() - 1 ? "current" : "done");
        }
        return stages;
    }

    private static void addStage(List<Map<String, Object>> stages, String code, String title,
                                 Object time, String operator, String detail) {
        Map<String, Object> s = new LinkedHashMap<>();
        s.put("code", code);
        s.put("title", title);
        s.put("subtitle", operator.isBlank() ? detail : operator + " · " + detail);
        s.put("time", time);
        stages.add(s);
    }

    // ========================================================================
    //  7. 撤回（仅本人 + 当前仓 + PENDING → CANCELLED，释放可退占用）
    // ========================================================================

    @Transactional
    public Map<String, Object> cancel(String applyNo) {
        SalesAppContext.SalesIdentity identity = context.requireIdentity();
        if (applyNo.isBlank()) throw new IllegalArgumentException("退货单号不能为空");
        Map<String, Object> head = findOwnedApply(applyNo, identity);
        if (head == null) throw new IllegalArgumentException("销售退货单不存在");
        String status = str(pick(head, "status"));
        if (!"PENDING".equals(status)) {
            throw new IllegalArgumentException("仅待确认的退货单可撤回，当前状态：" + statusText(status));
        }
        String applyId = str(pick(head, "apply_id"));
        jdbc.update("UPDATE sales_return_apply SET status='CANCELLED', cancel_time=CURRENT_TIMESTAMP, "
                + "cancel_user=? WHERE apply_id=?", identity.salesmanName(), applyId);
        log("sales.return.order", "CANCEL", str(pick(head, "apply_no")), "业务员撤回退货申请，可退额度已释放");
        return detail(applyNo);
    }

    // ========================================================================
    //  内部工具
    // ========================================================================

    private Map<String, Object> lockOutbound(String sourceOutboundNo) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM sales_outbound WHERE outbound_no = ? OR outbound_id = ? FOR UPDATE",
                sourceOutboundNo, sourceOutboundNo);
        if (rows.isEmpty()) throw new IllegalArgumentException("来源发货单不存在：" + sourceOutboundNo);
        return rows.get(0);
    }

    private Map<String, Object> lockOutboundDetail(String sourceDetailId) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM sales_outbound_detail WHERE detail_id = ? FOR UPDATE", sourceDetailId);
        return rows.isEmpty() ? Map.of() : rows.get(0);
    }

    /** 该来源行已占用（未撤回/未驳回的退货单）的退货数量。 */
    private BigDecimal occupiedQty(String sourceDetailId) {
        return toBd(jdbc.queryForObject("""
                SELECT COALESCE(SUM(rd.qty), 0) FROM sales_return_apply_detail rd
                JOIN sales_return_apply rh ON rh.apply_id = rd.apply_id
                WHERE rd.source_detail_id = ? AND rh.status NOT IN ('CANCELLED', 'REJECTED')
                """, BigDecimal.class, sourceDetailId));
    }

    /** 来源归属校验：历史 salesman_code 优先，唯一姓名兜底；姓名重复或缺失一律拒绝。 */
    private void requireOwnedOutbound(Map<String, Object> head, SalesAppContext.SalesIdentity identity) {
        String code = str(pick(head, "salesman_code"));
        if (!code.isBlank()) {
            if (!code.equals(identity.salesmanCode())) {
                throw new IllegalArgumentException("来源发货单不属于当前业务员，无法退货");
            }
            return;
        }
        String name = str(pick(head, "salesman"));
        if (name.isBlank() || !name.equals(identity.salesmanName())) {
            throw new IllegalArgumentException("来源发货单不属于当前业务员，无法退货");
        }
        Integer dup = jdbc.queryForObject(
                "SELECT COUNT(*) FROM base_employee WHERE employee_name = ? AND employee_id <> ?",
                Integer.class, name, identity.employeeId());
        if (dup != null && dup > 0) {
            throw new IllegalArgumentException("来源发货单业务员姓名不唯一，无法确认归属");
        }
    }

    /** 本人 + 当前仓 + 归属（唯一姓名兜底）的退货单；不满足时与「不存在」同语义返回 null。 */
    private Map<String, Object> findOwnedApply(String key, SalesAppContext.SalesIdentity identity) {
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT * FROM sales_return_apply WHERE apply_id = ? OR apply_no = ?", key, key);
        if (rows.isEmpty()) return null;
        Map<String, Object> head = rows.get(0);
        if (!identity.warehouseName().equals(str(pick(head, "warehouse")))) return null;
        String code = str(pick(head, "salesman_code"));
        String name = str(pick(head, "salesman"));
        if (!code.isBlank()) {
            return code.equals(identity.salesmanCode()) ? head : null;
        }
        if (name.isBlank() || !name.equals(identity.salesmanName())) return null;
        Integer dup = jdbc.queryForObject(
                "SELECT COUNT(*) FROM base_employee WHERE employee_name = ? AND employee_id <> ?",
                Integer.class, name, identity.employeeId());
        return (dup == null || dup == 0) ? head : null;
    }

    /** 数据范围 + 可退准入（可售商品或兑换物）的商品。 */
    private Map<String, Object> requireReturnableGoods(String goodsCode) {
        // 显式 RowMapper 转驼峰键：CASE_INSENSITIVE_IDENTIFIERS(H2)/MySQL 下 queryForList
        // 原样标签不是驼峰（H2 回大写、MySQL 回小写），下游 goods.get("goodsName") 会拿空
        List<Map<String, Object>> rows = jdbc.query("""
                SELECT g.goods_code, g.goods_name, g.spec, g.base_unit, g.barcode, g.standard_price,
                       g.unit_config, g.tax_rate
                FROM base_goods g
                WHERE g.goods_code = ? AND g.status = 'NORMAL'
                  AND (COALESCE(g.can_sale, TRUE) = TRUE OR g.goods_type = '4')
                """, (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("goodsCode", rs.getString("goods_code"));
            row.put("goodsName", rs.getString("goods_name"));
            row.put("spec", rs.getString("spec"));
            row.put("baseUnit", rs.getString("base_unit"));
            row.put("barcode", rs.getString("barcode"));
            row.put("standardPrice", rs.getBigDecimal("standard_price"));
            row.put("unitConfig", rs.getString("unit_config"));
            row.put("taxRate", rs.getString("tax_rate"));
            return row;
        }, goodsCode);
        if (rows.isEmpty()) throw new IllegalArgumentException("商品不存在或不可退货");
        Map<String, Object> goods = rows.get(0);
        var scope = dataScope.target().goodsColumn("g.goods_code").archiveMode().build();
        if (scope.isDenyAll()) throw new IllegalArgumentException("商品不存在或不可退货");
        StringBuilder cntSql = new StringBuilder("SELECT COUNT(*) FROM base_goods g WHERE g.goods_code = ?");
        List<Object> cntArgs = new ArrayList<>();
        cntArgs.add(goodsCode);
        scope.appendTo(cntSql, cntArgs);
        Integer cnt = jdbc.queryForObject(cntSql.toString(), Integer.class, cntArgs.toArray());
        if (cnt == null || cnt == 0) throw new IllegalArgumentException("商品不存在或不可退货");
        return goods;
    }

    /** 第 level 档（1..3）可退货单位；第 1 档恒可用，后续档需 enabled + isSaleUnit。 */
    private UnitInfo saleUnitAt(Map<String, Object> goods, int level) {
        List<Map<String, Object>> units = parseUnits(str(goods.get("unitConfig")),
                str(goods.get("baseUnit")), goods.get("standardPrice"));
        if (level > units.size()) {
            throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的所选单位不存在");
        }
        Map<String, Object> source = units.get(level - 1);
        boolean enabled = level == 1 || bool(source.get("enabled"), false);
        if (!enabled || !bool(source.get("isSaleUnit"), true)) {
            throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的所选单位不可退货");
        }
        String unitName = text(source.get("unitName"));
        if (unitName.isEmpty() && level == 1) unitName = str(goods.get("baseUnit"));
        if (unitName.isEmpty()) throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的单位名称缺失");
        BigDecimal convertQty = level == 1 ? BigDecimal.ONE : decimal(source.get("convertQty"));
        if (convertQty == null || convertQty.signum() <= 0) {
            throw new IllegalArgumentException("商品「" + goods.get("goodsName") + "」的单位换算率必须大于 0");
        }
        return new UnitInfo(level, unitName, convertQty);
    }

    /** 单位名反查级别与换算率（发货单明细单位 → 当前档案级别）；档案无匹配时按第 1 档换算率 1。 */
    private UnitInfo unitOfName(String goodsCode, String goodsName, String unitName) {
        List<Map<String, Object>> goodsRows = jdbc.queryForList(
                "SELECT base_unit, unit_config FROM base_goods WHERE goods_code = ?", goodsCode);
        if (goodsRows.isEmpty()) return new UnitInfo(1, unitName, BigDecimal.ONE);
        Map<String, Object> goods = goodsRows.get(0);
        String baseUnit = str(pick(goods, "base_unit"));
        String raw = str(pick(goods, "unit_config"));
        if (raw.isBlank()) {
            String name = unitName.isBlank() ? baseUnit : unitName;
            return new UnitInfo(1, name, BigDecimal.ONE);
        }
        List<Map<String, Object>> units = parseUnits(raw, baseUnit, null);
        if (unitName.isBlank()) return new UnitInfo(1, baseUnit, BigDecimal.ONE);
        for (int index = 0; index < units.size(); index++) {
            String configName = text(units.get(index).get("unitName"));
            if (configName.isEmpty() && index == 0) configName = baseUnit;
            if (unitName.equals(configName)) {
                BigDecimal convertQty = index == 0 ? BigDecimal.ONE : decimal(units.get(index).get("convertQty"));
                if (convertQty == null || convertQty.signum() <= 0) convertQty = BigDecimal.ONE;
                return new UnitInfo(index + 1, configName, convertQty);
            }
        }
        return new UnitInfo(1, unitName, BigDecimal.ONE);
    }

    /** 发货单历史行按单位换算回基本单位（small_unit_qty 缺失时的兜底因子）。 */
    private BigDecimal unitFactor(String goodsCode, String unitName) {
        return unitOfName(goodsCode, "", unitName).convertQty();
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

    private void insertReturnDetail(String applyId, Map<String, Object> line) {
        String detailId = "SRAD" + UUID.randomUUID().toString().replace("-", "").substring(0, 12).toUpperCase();
        jdbc.update("""
                INSERT INTO sales_return_apply_detail(detail_id, apply_id, goods_code, goods_name, spec, unit_name,
                    qty, price, amount, tax_rate, remark,
                    batch_no, production_date,
                    return_mode, source_outbound_no, source_detail_id,
                    returnable_qty, cost_price, available_stock,
                    unit_level, convert_qty, base_qty, line_reason, price_adjust_reason)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?, ?, ?)
                """, detailId, applyId,
                str(line.get("goodsCode")), str(line.get("goodsName")), str(line.get("spec")),
                str(line.get("unitName")),
                toBd(line.get("qty")), toBd(line.get("price")), toBd(line.get("amount")),
                strOrDefault(line.get("taxRate"), "13%"),
                emptyToNull(line.get("lineReason")),
                emptyToNull(line.get("batchNo")),
                parseDate(line.get("productionDate"), null),
                strOrDefault(line.get("returnMode"), "BY_BILL"),
                emptyToNull(line.get("sourceOutboundNo")),
                emptyToNull(line.get("sourceDetailId")),
                toBd(line.get("returnableQty")),
                intValue(line.get("unitLevel"), 1),
                toBd(line.get("convertQty")).signum() <= 0 ? BigDecimal.ONE : toBd(line.get("convertQty")),
                toBd(line.get("baseQty")),
                emptyToNull(line.get("lineReason")),
                emptyToNull(line.get("priceAdjustReason")));
    }

    /** 数据范围 + 归属（本人/当前仓）的通用过滤。 */
    private void appendOwnership(StringBuilder sql, List<Object> args, String nameColumn,
                                 String codeColumn, SalesAppContext.SalesIdentity identity) {
        sql.append(" AND (").append(codeColumn).append(" = ? OR ((")
                .append(codeColumn).append(" IS NULL OR ").append(codeColumn).append(" = '') AND ")
                .append(nameColumn).append(" = ? AND NOT EXISTS (SELECT 1 FROM base_employee legacy_dup "
                + "WHERE legacy_dup.employee_name = ? AND legacy_dup.employee_id <> ?)))");
        args.add(identity.salesmanCode());
        args.add(identity.salesmanName());
        args.add(identity.salesmanName());
        args.add(identity.employeeId());
    }

    /** 客户名 → 客户编码：唯一直接取；重名优先当前业务员名下。 */
    private String customerCodeOf(String customerName, SalesAppContext.SalesIdentity identity) {
        if (customerName.isBlank()) return null;
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT customer_code, salesman, salesman_code FROM base_customer "
                        + "WHERE customer_name = ? AND status = 'NORMAL' ORDER BY customer_code", customerName);
        if (rows.isEmpty()) return null;
        if (rows.size() == 1) return str(pick(rows.get(0), "customer_code"));
        for (Map<String, Object> row : rows) {
            String code = str(pick(row, "salesman_code"));
            if (!code.isBlank() && code.equals(identity.salesmanCode())) return str(pick(row, "customer_code"));
            String name = str(pick(row, "salesman"));
            if (!name.isBlank() && name.equals(identity.salesmanName())) return str(pick(row, "customer_code"));
        }
        return str(pick(rows.get(0), "customer_code"));
    }

    private int windowDays() {
        try {
            List<String> rows = jdbc.queryForList(
                    "SELECT COALESCE(param_value, default_value) FROM sys_param_runtime "
                            + "WHERE param_key = 'SALES_RETURN_APP_WINDOW_DAYS'", String.class);
            if (!rows.isEmpty()) {
                int v = Integer.parseInt(text(rows.get(0)).trim());
                if (v >= 1 && v <= 3650) return v;
            }
        } catch (Exception ignore) {
            // 参数不可用回退 30 天
        }
        return 30;
    }

    private void log(String moduleCode, String action, String bizNo, String detail) {
        opLog.log(moduleCode, action, com.erp.system.KeyFields.BIZ_SALES_RETURN, null, bizNo, detail);
    }

    static String statusText(String status) {
        return switch (status) {
            case "DRAFT" -> "草稿";
            case "PENDING" -> "待确认";
            case "CONFIRMED" -> "已确认";
            case "APPROVED" -> "已审核";
            case "CANCELLED" -> "已撤回";
            case "REJECTED" -> "已驳回";
            default -> status;
        };
    }

    private static void requireScale4(BigDecimal v, String label) {
        if (v.stripTrailingZeros().scale() > 4) {
            throw new IllegalArgumentException(label + "最多保留 4 位小数");
        }
    }

    private static BigDecimal parseDecimal(Object o, String label) {
        if (o == null) throw new IllegalArgumentException(label + "不能为空");
        if (o instanceof Number n) return new BigDecimal(n.toString());
        String s = String.valueOf(o).trim();
        if (s.isEmpty()) throw new IllegalArgumentException(label + "不能为空");
        try {
            return new BigDecimal(s);
        } catch (Exception e) {
            throw new IllegalArgumentException(label + "格式不正确");
        }
    }

    private static BigDecimal decimal(Object o) {
        if (o == null) return null;
        if (o instanceof Number n) return new BigDecimal(n.toString());
        String s = String.valueOf(o).trim();
        if (s.isEmpty()) return null;
        try {
            return new BigDecimal(s);
        } catch (Exception e) {
            return null;
        }
    }

    private static int intValue(Object o, int dft) {
        if (o == null) return dft;
        if (o instanceof Number n) return n.intValue();
        try {
            return Integer.parseInt(String.valueOf(o).trim());
        } catch (Exception e) {
            return dft;
        }
    }

    private static boolean bool(Object o, boolean fallback) {
        if (o == null) return fallback;
        if (o instanceof Boolean b) return b;
        return "true".equalsIgnoreCase(String.valueOf(o).trim())
                || "1".equals(String.valueOf(o).trim());
    }

    private static Object[] joinArgs(List<Object> args, Object... more) {
        List<Object> all = new ArrayList<>(args);
        all.addAll(List.of(more));
        return all.toArray();
    }

    private static Object nullSafe(Object o) {
        return o == null ? "" : o;
    }

    private static String emptyToNull(Object o) {
        String s = str(o);
        return s.isBlank() ? null : s;
    }

    private static String str(Object o) {
        return o == null ? "" : String.valueOf(o);
    }

    private static String text(Object o) {
        return o == null ? "" : String.valueOf(o).trim();
    }

    private static String strOrDefault(Object o, String dft) {
        if (o == null) return dft;
        String s = String.valueOf(o);
        return s.isBlank() ? dft : s;
    }

    private static BigDecimal toBd(Object o) {
        if (o == null) return ZERO;
        if (o instanceof Number n) return new BigDecimal(n.toString());
        try {
            return new BigDecimal(String.valueOf(o));
        } catch (Exception e) {
            return ZERO;
        }
    }

    private static String plain(BigDecimal v) {
        return v.stripTrailingZeros().toPlainString();
    }

    private static LocalDate parseDate(Object o, LocalDate dft) {
        if (o == null) return dft;
        if (o instanceof LocalDate ld) return ld;
        if (o instanceof java.sql.Date sd) return sd.toLocalDate();
        if (o instanceof java.util.Date d) return new java.sql.Date(d.getTime()).toLocalDate();
        String s = String.valueOf(o).trim();
        if (s.isEmpty()) return dft;
        try {
            return LocalDate.parse(s.length() >= 10 ? s.substring(0, 10) : s);
        } catch (Exception e) {
            return dft;
        }
    }

    private static Object pick(Map<String, Object> row, String key) {
        Object v = row.get(key);
        if (v != null) return v;
        return row.get(key.toUpperCase(Locale.ROOT));
    }

    private record UnitInfo(int level, String name, BigDecimal convertQty) {}

    private record QueryPart(StringBuilder sql, List<Object> args) {}
}
