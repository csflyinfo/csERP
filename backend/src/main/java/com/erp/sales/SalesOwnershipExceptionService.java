package com.erp.sales;

import com.erp.common.security.CurrentUser;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** V135 历史归属异常的白名单查询与人工核对。 */
@Service
public class SalesOwnershipExceptionService {

    private final JdbcTemplate jdbc;

    public SalesOwnershipExceptionService(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public Map<String, Object> page(Map<String, Object> req) {
        String status = text(req.get("status")).toUpperCase();
        String tableName = text(req.get("tableName"));
        String keyword = text(req.get("keyword"));
        int pageNo = Math.max(1, integer(req.get("pageNo"), 1));
        int pageSize = Math.min(200, Math.max(1, integer(req.get("pageSize"), 20)));
        if (!status.isEmpty() && !List.of("OPEN", "RESOLVED").contains(status)) {
            throw new IllegalArgumentException("核对状态只支持 OPEN 或 RESOLVED");
        }
        if (!tableName.isEmpty()) Target.of(tableName);

        List<Object> args = new ArrayList<>();
        StringBuilder where = new StringBuilder(" WHERE 1=1 ");
        if (!status.isEmpty()) {
            where.append(" AND status=? ");
            args.add(status);
        }
        if (!tableName.isEmpty()) {
            where.append(" AND table_name=? ");
            args.add(tableName);
        }
        if (!keyword.isEmpty()) {
            where.append(" AND (record_key LIKE ? OR record_no LIKE ? OR salesman_name LIKE ?) ");
            String like = "%" + keyword + "%";
            args.add(like);
            args.add(like);
            args.add(like);
        }
        Long total = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_ownership_backfill_exception" + where, Long.class, args.toArray());
        List<Object> pageArgs = new ArrayList<>(args);
        pageArgs.add(pageSize);
        pageArgs.add((pageNo - 1) * pageSize);
        List<Map<String, Object>> records = jdbc.query(
                "SELECT exception_id,table_name,record_key,record_no,salesman_name,reason,status,"
                        + "resolved_by,resolved_at,remark,created_at FROM sales_ownership_backfill_exception"
                        + where + " ORDER BY CASE WHEN status='OPEN' THEN 0 ELSE 1 END,created_at DESC,"
                        + "exception_id LIMIT ? OFFSET ?",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("exceptionId", rs.getString("exception_id"));
                    row.put("tableName", rs.getString("table_name"));
                    row.put("recordKey", rs.getString("record_key"));
                    row.put("recordNo", rs.getString("record_no"));
                    row.put("salesmanName", rs.getString("salesman_name"));
                    row.put("reason", rs.getString("reason"));
                    row.put("status", rs.getString("status"));
                    row.put("resolvedBy", rs.getString("resolved_by"));
                    row.put("resolvedAt", rs.getTimestamp("resolved_at"));
                    row.put("remark", rs.getString("remark"));
                    row.put("createdAt", rs.getTimestamp("created_at"));
                    return row;
                }, pageArgs.toArray());
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("records", records);
        result.put("total", total == null ? 0 : total);
        result.put("pageNo", pageNo);
        result.put("pageSize", pageSize);
        return result;
    }

    /** 离职人员也允许用于历史归属核对，不能按在职状态过滤掉真实历史员工。 */
    public List<Map<String, Object>> employees(String keyword) {
        String like = "%" + text(keyword) + "%";
        return jdbc.query(
                "SELECT employee_code,employee_name,department,status FROM base_employee "
                        + "WHERE (?='' OR employee_code LIKE ? OR employee_name LIKE ? OR department LIKE ?) "
                        + "ORDER BY employee_name,employee_code LIMIT 50",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("employeeCode", rs.getString("employee_code"));
                    row.put("employeeName", rs.getString("employee_name"));
                    row.put("department", rs.getString("department"));
                    row.put("status", rs.getString("status"));
                    return row;
                }, text(keyword), like, like, like);
    }

    /**
     * 只修正异常对应的一条记录。历史单据保留原姓名快照，客户当前档案同步姓名与编号。
     * 已有编号的记录不覆盖，防止核对入口变成任意改单通道。
     */
    @Transactional
    public Map<String, Object> resolve(Map<String, Object> req) {
        String exceptionId = text(req.get("exceptionId"));
        String employeeCode = text(req.get("employeeCode"));
        String remark = text(req.get("remark"));
        if (exceptionId.isEmpty()) throw new IllegalArgumentException("请选择待核对记录");
        if (employeeCode.isEmpty()) throw new IllegalArgumentException("请选择确认后的业务员");
        if (remark.isEmpty()) throw new IllegalArgumentException("请填写核对依据");

        Map<String, Object> exception = jdbc.queryForMap(
                "SELECT exception_id,table_name,record_key,record_no,salesman_name,status "
                        + "FROM sales_ownership_backfill_exception WHERE exception_id=? FOR UPDATE", exceptionId);
        if (!"OPEN".equals(value(exception, "status"))) {
            throw new IllegalArgumentException("该记录已核对，请刷新列表");
        }
        // H2 CASE_INSENSITIVE_IDENTIFIERS 与 MySQL 驱动返回键大小写不同，统一兼容读取。
        String tableName = value(exception, "table_name");
        String recordKey = value(exception, "record_key");
        String recordNo = value(exception, "record_no");
        String oldName = value(exception, "salesman_name");
        Target target = Target.of(tableName);

        Map<String, Object> employee = jdbc.queryForMap(
                "SELECT employee_code,employee_name FROM base_employee WHERE employee_code=?", employeeCode);
        String employeeName = value(employee, "employee_name");
        String actor = actor();
        int updated;
        if (target.currentSnapshot) {
            updated = jdbc.update("UPDATE " + target.tableName + " SET salesman=?,salesman_code=? WHERE "
                            + target.keyColumn + "=? AND COALESCE(salesman_code,'')=''",
                    employeeName, employeeCode, recordKey);
        } else {
            updated = jdbc.update("UPDATE " + target.tableName + " SET salesman_code=? WHERE "
                            + target.keyColumn + "=? AND COALESCE(salesman_code,'')=''",
                    employeeCode, recordKey);
        }
        if (updated != 1) {
            throw new IllegalArgumentException("该业务记录已存在人员编号或已被删除，请刷新后核对");
        }
        if (target.currentSnapshot) {
            jdbc.update("UPDATE fin_customer_account SET salesman=?,salesman_code=? WHERE customer_code=?",
                    employeeName, employeeCode, recordKey);
        }
        int closed = jdbc.update("UPDATE sales_ownership_backfill_exception SET status='RESOLVED',"
                + "resolved_by=?,resolved_at=CURRENT_TIMESTAMP,remark=? "
                + "WHERE exception_id=? AND status='OPEN'", actor, remark, exceptionId);
        if (closed != 1) throw new IllegalArgumentException("该记录已被其他人核对，请刷新列表");

        Map<String, Object> result = new LinkedHashMap<>();
        result.put("exceptionId", exceptionId);
        result.put("tableName", tableName);
        result.put("recordKey", recordKey);
        result.put("recordNo", recordNo);
        result.put("oldSalesman", oldName);
        result.put("salesman", employeeName);
        result.put("salesmanCode", employeeCode);
        result.put("remark", remark);
        result.put("status", "RESOLVED");
        return result;
    }

    private static String actor() {
        CurrentUser.Principal principal = CurrentUser.get();
        if (principal == null) return "SYSTEM";
        if (principal.displayName() != null && !principal.displayName().isBlank()) return principal.displayName();
        if (principal.username() != null && !principal.username().isBlank()) return principal.username();
        return principal.userId() == null ? "SYSTEM" : principal.userId();
    }

    private static String value(Map<String, Object> row, String key) {
        Object value = row.get(key);
        if (value == null) value = row.get(key.toUpperCase());
        return value == null ? "" : String.valueOf(value);
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static int integer(Object value, int defaultValue) {
        if (value == null || String.valueOf(value).isBlank()) return defaultValue;
        try {
            return Integer.parseInt(String.valueOf(value));
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException("分页参数格式不正确");
        }
    }

    private enum Target {
        CUSTOMER("base_customer", "customer_code", true),
        ORDER("sales_order", "order_id", false),
        OUTBOUND("sales_outbound", "outbound_id", false),
        AR("fin_ar", "ar_id", false);

        private final String tableName;
        private final String keyColumn;
        private final boolean currentSnapshot;

        Target(String tableName, String keyColumn, boolean currentSnapshot) {
            this.tableName = tableName;
            this.keyColumn = keyColumn;
            this.currentSnapshot = currentSnapshot;
        }

        private static Target of(String tableName) {
            for (Target target : values()) {
                if (target.tableName.equals(tableName)) return target;
            }
            throw new IllegalArgumentException("不支持核对该数据表");
        }
    }
}
