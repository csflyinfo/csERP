package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.util.List;
import java.util.Map;

/**
 * 业务员写接口的可信身份上下文。
 *
 * <p>employeeId/warehouseId 只从 SALES_APP JWT 对应的 CurrentUser 读取；人员编号和
 * 人员姓名按 employeeId 回查，绝不接受请求体传入的 salesmanCode、salesmanName 或仓库覆盖。
 */
@Component
public class SalesAppContext {

    private final JdbcTemplate jdbc;

    public SalesAppContext(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public SalesIdentity requireIdentity() {
        CurrentUser.Principal principal = CurrentUser.get();
        if (principal == null || !principal.isSalesApp()) {
            throw new IllegalArgumentException("请使用业务员端重新登录");
        }
        String employeeId = blankToNull(principal.employeeId());
        String warehouseId = blankToNull(principal.warehouseId());
        if (employeeId == null || warehouseId == null) {
            throw new IllegalArgumentException("登录身份缺少人员或仓库，请重新选仓登录");
        }
        List<SalesIdentity> rows = jdbc.query("""
                SELECT e.employee_id, e.employee_code, e.employee_name, w.warehouse_name
                FROM base_employee e
                JOIN base_warehouse w ON w.warehouse_id = ? AND w.status = 'NORMAL'
                WHERE e.employee_id = ? AND e.status = 'NORMAL'
                """, (rs, rowNum) -> new SalesIdentity(
                principal.userId(), employeeId, rs.getString("employee_code"),
                rs.getString("employee_name"), warehouseId, rs.getString("warehouse_name")),
                warehouseId, employeeId);
        if (rows.isEmpty()) {
            throw new IllegalArgumentException("人员或仓库档案已停用或不存在，请重新登录");
        }
        return rows.get(0);
    }

    public void requireWarehouse(String warehouseId) {
        if (warehouseId == null || !warehouseId.equals(requireIdentity().warehouseId())) {
            throw new IllegalArgumentException("无权操作其他仓库的数据");
        }
    }

    private static String blankToNull(String value) {
        if (value == null || value.isBlank() || "null".equalsIgnoreCase(value)) return null;
        return value;
    }

    public record SalesIdentity(
            String userId,
            String employeeId,
            String salesmanCode,
            String salesmanName,
            String warehouseId,
            String warehouseName
    ) {}
}
