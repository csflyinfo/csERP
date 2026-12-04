package com.erp.sales.app;

import org.springframework.stereotype.Component;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * APP 订单明细标准化：只取商品编码/销售单位/数量三个业务选择，价格、单位、
 * 税率、换算关系全部由服务端按客户价格体系重新取价，请求体不得携带或覆盖任何金额字段。
 *
 * <p>创建与改单共用同一套口径，保证「改单不会比新单便宜」——改单同样走
 * {@link SalesAppGoodsService#requirePricedSaleUnit} 重取当前客户价。
 */
@Component
public class SalesAppOrderDetailNormalizer {

    private final SalesAppGoodsService goods;

    public SalesAppOrderDetailNormalizer(SalesAppGoodsService goods) {
        this.goods = goods;
    }

    public List<Map<String, Object>> normalize(String customerCode, Object rawDetails) {
        if (!(rawDetails instanceof List<?> source) || source.isEmpty()) {
            throw new IllegalArgumentException("订单明细不能为空");
        }
        if (source.size() > 100) throw new IllegalArgumentException("单笔订单最多 100 行明细");
        List<Map<String, Object>> result = new ArrayList<>();
        for (Object raw : source) {
            if (!(raw instanceof Map<?, ?> rawLine)) throw new IllegalArgumentException("订单明细格式不正确");
            String goodsCode = text(rawLine.get("goodsCode"));
            if (goodsCode.isEmpty()) throw new IllegalArgumentException("商品编码不能为空");
            int unitLevel = positiveInt(rawLine.get("unitLevel"), "单位级别");
            BigDecimal qty = decimal(rawLine.get("qty"), "销售数量");
            if (qty.signum() <= 0) throw new IllegalArgumentException("销售数量必须大于 0");
            if (qty.stripTrailingZeros().scale() > 4) {
                throw new IllegalArgumentException("销售数量最多保留 4 位小数");
            }
            Map<String, Object> priced = goods.requirePricedSaleUnit(customerCode, goodsCode, unitLevel);
            @SuppressWarnings("unchecked")
            Map<String, Object> unit = (Map<String, Object>) priced.get("unit");
            BigDecimal convertQty = (BigDecimal) unit.get("convertQty");
            BigDecimal baseQty = qty.multiply(convertQty);
            if (baseQty.stripTrailingZeros().scale() > 4) {
                throw new IllegalArgumentException("商品「" + priced.get("goodsName") + "」换算后的基本单位数量精度超过 4 位");
            }
            BigDecimal price = (BigDecimal) unit.get("price");
            BigDecimal amount = qty.multiply(price).setScale(2, RoundingMode.HALF_UP);
            Map<String, Object> line = new LinkedHashMap<>();
            line.put("goodsCode", goodsCode);
            line.put("goodsName", priced.get("goodsName"));
            line.put("unitId", unit.get("unitName"));
            line.put("unitLevel", unitLevel);
            line.put("convertQty", convertQty);
            line.put("qty", qty);
            line.put("baseQty", baseQty);
            line.put("price", price);
            line.put("amount", amount);
            line.put("taxRate", priced.get("taxRate"));
            line.put("salesAttribute", "正常");
            line.put("priceGroupCode", unit.get("priceGroupCode"));
            line.put("remark", "");
            result.add(line);
        }
        return result;
    }

    private static int positiveInt(Object raw, String name) {
        try {
            int value = raw instanceof Number number ? number.intValue() : Integer.parseInt(text(raw));
            if (value <= 0) throw new IllegalArgumentException(name + "必须大于 0");
            return value;
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException(name + "格式不正确");
        }
    }

    private static BigDecimal decimal(Object raw, String name) {
        try {
            return new BigDecimal(text(raw));
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException(name + "格式不正确");
        }
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }
}
