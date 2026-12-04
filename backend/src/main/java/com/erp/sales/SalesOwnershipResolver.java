package com.erp.sales;

import org.springframework.jdbc.core.JdbcTemplate;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** 从来源单据快照解析单一业务员；编号优先，历史空编号仅按唯一人员档案补齐。 */
public final class SalesOwnershipResolver {

    private static final Ownership EMPTY = new Ownership("", "");

    private SalesOwnershipResolver() {}

    /**
     * 一张收款单只能有一个确定归属。不同来源人员必须分单；存在无归属来源时整单保持空，
     * 不能把其他来源的收款一并算到已识别人员名下。
     */
    public static Ownership fromSources(JdbcTemplate jdbc, List<Map<String, Object>> sources,
                                        String sourceLabel) {
        Map<String, Ownership> owners = new LinkedHashMap<>();
        boolean hasUnattributedSource = false;
        List<Map<String, Object>> nameOnlyRows = new ArrayList<>();

        for (Map<String, Object> source : sources) {
            String name = value(source, "salesman", "SALESMAN");
            String code = value(source, "salesmanCode", "salesman_code", "SALESMAN_CODE");
            if (code.isEmpty() && name.isEmpty()) {
                hasUnattributedSource = true;
            } else if (!code.isEmpty()) {
                owners.put("CODE:" + code, new Ownership(name, code));
            } else {
                nameOnlyRows.add(source);
            }
        }

        for (Map<String, Object> source : nameOnlyRows) {
            String name = value(source, "salesman", "SALESMAN");
            String code = owners.values().stream()
                    .filter(owner -> name.equals(owner.name()))
                    .map(Ownership::code).distinct().findFirst().orElse("");
            if (code.isEmpty()) {
                List<Map<String, Object>> employees = jdbc.queryForList(
                        "SELECT employee_code FROM base_employee WHERE employee_name = ?", name);
                if (employees.size() == 1) {
                    code = value(employees.get(0), "employee_code", "EMPLOYEE_CODE");
                }
            }
            owners.put(code.isEmpty() ? "NAME:" + name : "CODE:" + code,
                    new Ownership(name, code));
        }

        if (owners.size() > 1) {
            String label = sourceLabel == null || sourceLabel.isBlank() ? "来源单据" : sourceLabel;
            throw new IllegalArgumentException("本次结算包含不同业务员的" + label + "，请按业务员分别结算");
        }
        if (hasUnattributedSource || owners.isEmpty()) return EMPTY;

        Ownership owner = owners.values().iterator().next();
        if (owner.name().isEmpty() && !owner.code().isEmpty()) {
            List<String> names = jdbc.queryForList(
                    "SELECT employee_name FROM base_employee WHERE employee_code = ?",
                    String.class, owner.code());
            if (names.size() == 1) return new Ownership(names.get(0), owner.code());
        }
        return owner;
    }

    private static String value(Map<String, Object> row, String... keys) {
        for (String key : keys) {
            Object value = row.get(key);
            if (value != null && !String.valueOf(value).isBlank()) return String.valueOf(value).trim();
        }
        return "";
    }

    public record Ownership(String name, String code) {}
}
