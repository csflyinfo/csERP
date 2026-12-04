package com.erp.sales;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;

/**
 * 销售权威取价：客户专属价 → 启用价格组 → 商品单位标准价。
 * PC 与 SALES_APP 共用，移动端不能把最近成交价或请求体价格当作权威价。
 */
@Service
public class SalesPriceService {

    private final JdbcTemplate jdbc;
    private final ObjectMapper objectMapper = new ObjectMapper();

    public SalesPriceService(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public PriceQuote resolve(String goodsCode, String customerCode, Integer unitLevel) {
        int level = unitLevel == null || unitLevel < 1 || unitLevel > 3 ? 1 : unitLevel;
        BigDecimal customerPrice = queryCustomerUnitPrice(goodsCode, customerCode, level);
        String priceGroupCode = lookupCustomerPriceGroup(customerCode);
        BigDecimal groupPrice = queryPriceGroupUnitPrice(goodsCode, priceGroupCode, level);
        BigDecimal standardPrice = queryGoodsUnitStandardPrice(goodsCode, level);

        BigDecimal finalPrice;
        String source;
        String sourceText;
        if (isPositive(customerPrice)) {
            finalPrice = customerPrice;
            source = "CUSTOMER";
            sourceText = "客户专属价";
        } else if (isPositive(groupPrice)) {
            finalPrice = groupPrice;
            source = "PRICE_GROUP";
            sourceText = "价格组" + (priceGroupCode == null ? "" : " " + priceGroupCode);
        } else if (isPositive(standardPrice)) {
            finalPrice = standardPrice;
            source = "GOODS_STANDARD";
            sourceText = "商品标价";
        } else {
            finalPrice = BigDecimal.ZERO;
            source = "NONE";
            sourceText = "未设价";
        }
        return new PriceQuote(goodsCode, customerCode, level, customerPrice, priceGroupCode,
                groupPrice, standardPrice, finalPrice, source, sourceText);
    }

    private BigDecimal queryCustomerUnitPrice(String goodsCode, String customerCode, int level) {
        if (customerCode == null || customerCode.isBlank()) return null;
        List<BigDecimal> rows = jdbc.queryForList(
                "SELECT i.price FROM base_customer_price_item i "
                        + "WHERE i.customer_code = ? AND i.goods_code = ? AND i.unit_level = ? "
                        + "AND i.is_active = TRUE AND EXISTS (SELECT 1 FROM base_customer_price_adjust h "
                        + "WHERE h.adjust_no = i.adjust_no AND h.status = 'APPROVED') LIMIT 1",
                BigDecimal.class, customerCode, goodsCode, level);
        return rows.isEmpty() ? null : rows.get(0);
    }

    private String lookupCustomerPriceGroup(String customerCode) {
        if (customerCode == null || customerCode.isBlank()) return null;
        List<String> rows = jdbc.queryForList(
                "SELECT c.price_group_code FROM base_customer c "
                        + "JOIN base_price_group g ON g.price_group_code = c.price_group_code "
                        + "WHERE (c.customer_code = ? OR c.customer_id = ?) "
                        + "AND g.enabled = TRUE AND g.status = 'NORMAL' LIMIT 1",
                String.class, customerCode, customerCode);
        if (rows.isEmpty() || rows.get(0) == null || rows.get(0).isBlank()) return null;
        return rows.get(0);
    }

    private BigDecimal queryPriceGroupUnitPrice(String goodsCode, String priceGroupCode, int level) {
        if (priceGroupCode == null || priceGroupCode.isBlank()) return null;
        List<BigDecimal> rows = jdbc.queryForList(
                "SELECT price FROM base_price_group_item WHERE price_group_code = ? "
                        + "AND goods_code = ? AND unit_level = ? AND is_active = TRUE LIMIT 1",
                BigDecimal.class, priceGroupCode, goodsCode, level);
        return rows.isEmpty() ? null : rows.get(0);
    }

    private BigDecimal queryGoodsUnitStandardPrice(String goodsCode, int level) {
        List<GoodsPriceRow> rows = jdbc.query(
                "SELECT standard_price, unit_config FROM base_goods "
                        + "WHERE goods_code = ? OR goods_id = ? LIMIT 1",
                (rs, rowNum) -> new GoodsPriceRow(rs.getBigDecimal("standard_price"),
                        rs.getString("unit_config")), goodsCode, goodsCode);
        if (rows.isEmpty()) return null;
        GoodsPriceRow goods = rows.get(0);
        BigDecimal fromConfig = null;
        String raw = goods.unitConfig();
        if (raw != null && raw.trim().startsWith("[")) {
            try {
                List<Map<String, Object>> units = objectMapper.readValue(raw, List.class);
                int index = level - 1;
                if (index >= 0 && index < units.size()) {
                    Map<String, Object> unit = units.get(index);
                    Object enabled = unit.get("enabled");
                    boolean isEnabled = index == 0 || enabled == null
                            || Boolean.TRUE.equals(enabled) || "true".equals(String.valueOf(enabled));
                    if (isEnabled) fromConfig = decimal(unit.get("standardPrice"));
                }
            } catch (Exception ex) {
                throw new IllegalArgumentException("商品多单位档案格式不正确，请先维护商品档案", ex);
            }
        }
        if (isPositive(fromConfig)) return fromConfig;
        return level == 1 ? goods.standardPrice() : fromConfig;
    }

    private static BigDecimal decimal(Object value) {
        if (value == null || String.valueOf(value).isBlank()) return null;
        try {
            return new BigDecimal(String.valueOf(value));
        } catch (NumberFormatException ex) {
            return null;
        }
    }

    private static boolean isPositive(BigDecimal value) {
        return value != null && value.signum() > 0;
    }

    private record GoodsPriceRow(BigDecimal standardPrice, String unitConfig) {}

    public record PriceQuote(
            String goodsCode,
            String customerCode,
            int unitLevel,
            BigDecimal customerPrice,
            String priceGroupCode,
            BigDecimal priceGroupPrice,
            BigDecimal standardPrice,
            BigDecimal price,
            String priceSource,
            String priceSourceText) {}
}
