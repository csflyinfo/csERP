package com.erp.sales.app;

import org.springframework.jdbc.core.JdbcTemplate;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 从真实分类档案(base_category)与当前商品数据范围构建两级分类树。
 *
 * <p>商品与分类按 base_goods.category_name 关联；父分类按 base_category.parent_id
 * （无 parent_id 时回退 parent_code）关联。只返回当前数据范围内有商品的分类及必要父节点；
 * 档案平铺时如实返回无 children 的根节点，不伪造层级。原型只展示两级，更深层级或
 * 父档案残缺的实际商品分类以根节点兜底，平铺 categories 列表始终完整返回。</p>
 */
final class SalesAppCategoryTree {

    private SalesAppCategoryTree() {}

    /**
     * @param goodsSql  商品数据范围 SQL，形如 "FROM base_goods g WHERE ..."，商品表别名必须为 g
     * @param goodsArgs goodsSql 对应的参数
     */
    static List<Map<String, Object>> build(JdbcTemplate jdbc, StringBuilder goodsSql, List<Object> goodsArgs) {
        List<String> names = jdbc.queryForList(
                "SELECT DISTINCT g.category_name " + goodsSql
                        + " AND g.category_name IS NOT NULL AND g.category_name <> '' ",
                String.class, goodsArgs.toArray());
        if (names.isEmpty()) return List.of();
        // 必须读取完整有效分类档案：父分类可能没有直接商品，但仍需作为子分类的结构节点返回。
        List<Map<String, Object>> rows = jdbc.query(
                "SELECT category_id, category_code, category_name, parent_id, parent_code "
                        + "FROM base_category WHERE status = 'NORMAL'",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("categoryId", rs.getString("category_id"));
                    row.put("categoryCode", rs.getString("category_code"));
                    row.put("categoryName", rs.getString("category_name"));
                    row.put("parentId", rs.getString("parent_id"));
                    row.put("parentCode", rs.getString("parent_code"));
                    return row;
                });
        Set<String> goodsCategories = new HashSet<>(names);
        Map<String, Map<String, Object>> byId = new LinkedHashMap<>();
        Map<String, Map<String, Object>> byCode = new LinkedHashMap<>();
        for (Map<String, Object> row : rows) {
            byId.put(str(row.get("categoryId")), row);
            byCode.put(str(row.get("categoryCode")), row);
        }
        List<Map<String, Object>> roots = new ArrayList<>();
        Map<String, List<Map<String, Object>>> childrenByParentId = new LinkedHashMap<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> parent = parentOf(row, byId, byCode);
            if (parent == null) {
                roots.add(row);
            } else {
                childrenByParentId.computeIfAbsent(str(parent.get("categoryId")), k -> new ArrayList<>()).add(row);
            }
        }
        roots.sort(Comparator.comparing(r -> str(r.get("categoryName"))));
        List<Map<String, Object>> tree = new ArrayList<>();
        Set<String> projected = new HashSet<>();
        for (Map<String, Object> root : roots) {
            String rootName = str(root.get("categoryName"));
            List<Map<String, Object>> children = new ArrayList<>(childrenByParentId.getOrDefault(
                    str(root.get("categoryId")), List.of()));
            children.removeIf(child -> !goodsCategories.contains(str(child.get("categoryName"))));
            children.sort(Comparator.comparing(c -> str(c.get("categoryName"))));
            // 无直接商品且无有效子分类的空目录不下发；有子分类商品的结构父节点必须保留。
            if (!goodsCategories.contains(rootName) && children.isEmpty()) continue;
            List<Map<String, Object>> childNodes = new ArrayList<>();
            for (Map<String, Object> child : children) {
                childNodes.add(node(str(child.get("categoryName"))));
                projected.add(str(child.get("categoryName")));
            }
            Map<String, Object> rootNode = node(rootName);
            rootNode.put("children", childNodes);
            tree.add(rootNode);
            projected.add(rootName);
        }
        // 原型只展示两级；更深层级或父档案残缺的实际商品分类以根节点兜底，不能静默消失。
        List<Map<String, Object>> unprojected = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            String name = str(row.get("categoryName"));
            if (goodsCategories.contains(name) && projected.add(name)) unprojected.add(node(name));
        }
        unprojected.sort(Comparator.comparing(n -> str(n.get("categoryName"))));
        tree.addAll(unprojected);
        return tree;
    }

    /** 父分类判定：parent_id 优先（仅在范围内的分类才算父），无 parent_id 时回退 parent_code。 */
    private static Map<String, Object> parentOf(Map<String, Object> row,
                                                Map<String, Map<String, Object>> byId,
                                                Map<String, Map<String, Object>> byCode) {
        String parentId = str(row.get("parentId"));
        if (!parentId.isEmpty()) return byId.get(parentId);
        String parentCode = str(row.get("parentCode"));
        if (!parentCode.isEmpty()) return byCode.get(parentCode);
        return null;
    }

    private static Map<String, Object> node(String categoryName) {
        Map<String, Object> node = new LinkedHashMap<>();
        node.put("categoryName", categoryName);
        node.put("children", List.of());
        return node;
    }

    private static String str(Object o) {
        return o == null ? "" : String.valueOf(o);
    }
}
