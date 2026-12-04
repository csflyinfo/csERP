package com.erp.sales.app;

import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.jdbc.core.JdbcTemplate;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/**
 * 选品 / 按品退货共用的商品历史标识。
 *
 * <p>最近已审核订单聚合（排序 + lastOrderedAt + hasSold）与有效退货申请事实（hasReturned）
 * 全部按「当前客户 + 当前登录仓 + 本人归属」隔离：其他业务员、其他仓、其他客户的历史不参与。</p>
 */
final class SalesAppGoodsHistory {

    private SalesAppGoodsHistory() {}

    /**
     * 最近已审核订单聚合派生表，与 base_goods（表别名必须为 g）1:1 关联：
     * {@code LEFT JOIN (SELECT ... GROUP BY sod.goods_code) lo ON lo.goods_code = g.goods_code}。
     * 未购商品该行 last_order_time 为 NULL（排序时置后）。
     */
    static LastOrderJoin lastOrderJoin(SalesIdentity identity, String customerCode) {
        StringBuilder sql = new StringBuilder(
                "LEFT JOIN (SELECT sod.goods_code AS goods_code, MAX(so.create_time) AS last_order_time "
                        + "FROM sales_order so JOIN sales_order_detail sod ON sod.order_id = so.order_id "
                        + "WHERE so.customer_code = ? AND so.warehouse = ? AND so.status = 'APPROVED' ");
        List<Object> args = new ArrayList<>();
        args.add(customerCode);
        args.add(identity.warehouseName());
        SalesAppDashboardService.appendOwnership(sql, args, "so.salesman", "so.salesman_code", identity);
        sql.append(" GROUP BY sod.goods_code) lo ON lo.goods_code = g.goods_code ");
        return new LastOrderJoin(sql, args);
    }

    /**
     * 当前页商品中已有「有效退货申请事实」的商品编码集合。
     * 有效 = 未撤回（CANCELLED）/未驳回（REJECTED）；同样按客户 + 当前仓 + 本人归属隔离。
     */
    static Set<String> returnedGoodsCodes(JdbcTemplate jdbc, SalesIdentity identity,
                                          String customerCode, List<String> goodsCodes) {
        if (goodsCodes.isEmpty()) return Set.of();
        String placeholders = String.join(",", Collections.nCopies(goodsCodes.size(), "?"));
        StringBuilder sql = new StringBuilder(
                "SELECT DISTINCT rd.goods_code FROM sales_return_apply_detail rd "
                        + "JOIN sales_return_apply ra ON ra.apply_id = rd.apply_id "
                        + "WHERE rd.goods_code IN (" + placeholders + ") AND ra.customer_code = ? "
                        + "AND ra.warehouse = ? AND ra.status NOT IN ('CANCELLED', 'REJECTED') ");
        List<Object> args = new ArrayList<>(goodsCodes);
        args.add(customerCode);
        args.add(identity.warehouseName());
        SalesAppDashboardService.appendOwnership(sql, args, "ra.salesman", "ra.salesman_code", identity);
        return new LinkedHashSet<>(jdbc.queryForList(sql.toString(), String.class, args.toArray()));
    }

    record LastOrderJoin(StringBuilder sql, List<Object> args) {}
}
