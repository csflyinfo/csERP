package com.erp.sales.app;

import com.erp.auth.AuthSupport;
import com.erp.common.security.CurrentUser;
import com.erp.common.util.JwtUtil;
import com.erp.system.SysParamService;
import com.erp.system.perm.MenuMetaService;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 业务员端认证与选仓。复用 ERP 的账号门禁，不复用 PDA/司机令牌。
 *
 * <p>登录成功前必须同时确认本端角色、在职人员档案和有效仓库。人员编号直接取
 * base_employee.employee_code，后续写接口只允许使用这里签发的 employeeId/warehouseId。
 */
@Service
public class SalesAppAuthService {

    public static final String APP_TYPE = "SALES_APP";

    private static final List<String> PARAM_KEYS = List.of(
            "SALES_APP_VISIT_SIGN_REQUIRED",
            "SALES_APP_VISIT_PHOTO_REQUIRED",
            "SALES_APP_VISIT_FENCE_DISTANCE",
            "SALES_APP_HANDOVER_DIFF_TOLERANCE",
            "SALES_APP_RETURN_DAYS",
            "SALES_APP_PRICE_EDIT",
            "SALES_APP_AR_QUERY"
    );

    private final JdbcTemplate jdbc;
    private final JwtUtil jwtUtil;
    private final AuthSupport authSupport;
    private final MenuMetaService menuMetaService;
    private final SysParamService sysParamService;

    public SalesAppAuthService(JdbcTemplate jdbc, JwtUtil jwtUtil, AuthSupport authSupport,
                               MenuMetaService menuMetaService, SysParamService sysParamService) {
        this.jdbc = jdbc;
        this.jwtUtil = jwtUtil;
        this.authSupport = authSupport;
        this.menuMetaService = menuMetaService;
        this.sysParamService = sysParamService;
    }

    public Map<String, Object> login(String username, String password, String warehouseId,
                                     HttpServletRequest httpReq) {
        String account = username == null ? "" : username.trim();
        if (account.isEmpty()) throw new IllegalArgumentException("请输入用户名或工号");
        if (password == null || password.isEmpty()) throw new IllegalArgumentException("请输入密码");
        Map<String, Object> user = authSupport.findLoginUser(account);
        if (user == null) {
            authSupport.writeLoginLog(null, account, "FAIL", "账号不存在", httpReq, APP_TYPE);
            throw new IllegalArgumentException("账号或密码错误");
        }
        authSupport.verifyLoginOrThrow(user, account, password, httpReq, APP_TYPE);

        String userId = str(user, "userId");
        List<Map<String, Object>> allRoles = authSupport.loadRoles(userId);
        List<Map<String, Object>> salesRoles = new ArrayList<>();
        boolean superAdmin = false;
        for (Map<String, Object> role : allRoles) {
            String code = str(role, "roleCode");
            String appType = str(role, "appType");
            if ("SYS_ADMIN".equals(code)) superAdmin = true;
            if ("SYS_ADMIN".equals(code) || APP_TYPE.equals(appType) || "ALL".equals(appType)) {
                salesRoles.add(role);
            }
        }
        if (!superAdmin && salesRoles.isEmpty()) {
            authSupport.writeLoginLog(userId, account, "FAIL", "账号无业务员端角色", httpReq, APP_TYPE);
            throw new IllegalArgumentException("账号未分配业务员端角色，请联系管理员");
        }

        Map<String, Object> employee = requireActiveEmployee(user);
        List<Map<String, Object>> warehouses = authSupport.warehouses(userId);
        if (warehouses.isEmpty()) {
            authSupport.writeLoginLog(userId, account, "FAIL", "账号未绑定有效仓库", httpReq, APP_TYPE);
            throw new IllegalArgumentException("账号未绑定有效仓库，请联系管理员");
        }

        String requestedWarehouse = blankToNull(warehouseId);
        if (requestedWarehouse == null && warehouses.size() > 1) {
            return Map.of("needWarehouse", true, "warehouses", warehouseOptions(warehouses));
        }
        String selectedWarehouse = requestedWarehouse != null
                ? requestedWarehouse : str(warehouses.get(0), "warehouseId");
        Map<String, Object> warehouse = warehouses.stream()
                .filter(w -> selectedWarehouse.equals(str(w, "warehouseId")))
                .findFirst()
                .orElseThrow(() -> new IllegalArgumentException("所选仓库不可用，请重新选择"));
        Map<String, Object> result = issueLogin(user, employee, salesRoles, warehouse, account, httpReq);
        // 签发后也下发完整可选仓列表，供「我的→切换仓库」重新选仓签发；不能只给当前仓。
        result.put("warehouses", warehouseOptions(warehouses));
        return result;
    }

    private Map<String, Object> requireActiveEmployee(Map<String, Object> user) {
        String employeeId = blankToNull(str(user, "employeeId"));
        if (employeeId == null) {
            throw new IllegalArgumentException("账号未绑定人员档案，请联系管理员");
        }
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT employee_id, employee_code, employee_name, mobile, department, position, status
                FROM base_employee WHERE employee_id = ?
                """, employeeId);
        if (rows.isEmpty()) {
            throw new IllegalArgumentException("账号绑定的人员档案不存在，请联系管理员");
        }
        Map<String, Object> employee = rows.get(0);
        if (!"NORMAL".equals(str(employee, "status"))) {
            throw new IllegalArgumentException("人员档案已停用或离职，禁止登录业务员端");
        }
        return employee;
    }

    private Map<String, Object> issueLogin(Map<String, Object> user, Map<String, Object> employee,
                                           List<Map<String, Object>> roles, Map<String, Object> warehouse,
                                           String account, HttpServletRequest httpReq) {
        String userId = str(user, "userId");
        String employeeId = str(employee, "employee_id");
        String warehouseId = str(warehouse, "warehouseId");
        authSupport.afterLoginSuccess(user, httpReq);

        List<String> roleCodes = roles.stream().map(r -> str(r, "roleCode")).toList();
        String primaryRoleCode = authSupport.resolvePrimaryRoleCode(user, roles);
        String token = jwtUtil.generateToken(
                userId, str(user, "username"), str(user, "displayName"), roleCodes,
                APP_TYPE, warehouseId, employeeId);
        authSupport.writeLoginLog(userId, account, "SUCCESS", null, httpReq, APP_TYPE);

        CurrentUser.Principal principal = CurrentUser.of(userId, str(user, "username"),
                str(user, "displayName"), employeeId, new LinkedHashSet<>(roleCodes),
                primaryRoleCode, APP_TYPE, warehouseId);
        List<Map<String, Object>> menus;
        Map<String, Object> mine;
        try {
            CurrentUser.set(principal);
            menus = menuMetaService.userTree(APP_TYPE);
            mine = menuMetaService.mine();
        } finally {
            CurrentUser.clear();
        }

        Map<String, Object> userInfo = new LinkedHashMap<>();
        userInfo.put("userId", userId);
        userInfo.put("username", str(user, "username"));
        userInfo.put("displayName", str(user, "displayName"));
        userInfo.put("employeeId", employeeId);
        userInfo.put("employeeCode", str(employee, "employee_code"));
        userInfo.put("employeeName", str(employee, "employee_name"));
        userInfo.put("mobile", str(employee, "mobile"));
        userInfo.put("department", str(employee, "department"));
        userInfo.put("position", str(employee, "position"));
        userInfo.put("roles", roles);
        userInfo.put("roleCodes", roleCodes);
        userInfo.put("primaryRoleCode", primaryRoleCode);
        userInfo.put("roleCode", primaryRoleCode);
        userInfo.put("warehouseId", warehouseId);
        userInfo.put("warehouseCode", str(warehouse, "warehouseCode"));
        userInfo.put("warehouseName", str(warehouse, "warehouseName"));
        userInfo.put("mustChangePwd", authSupport.effectiveMustChange(user));

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("token", token);
        out.put("user", userInfo);
        out.put("menus", menus);
        out.put("funcs", mine.getOrDefault("funcs", List.of()));
        out.put("fields", mine.getOrDefault("fields", List.of()));
        out.put("superAdmin", Boolean.TRUE.equals(mine.get("superAdmin")));
        out.put("params", salesParams());
        return out;
    }

    private List<Map<String, Object>> warehouseOptions(List<Map<String, Object>> rows) {
        List<Map<String, Object>> out = new ArrayList<>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> warehouse = new LinkedHashMap<>();
            warehouse.put("warehouseId", row.get("warehouseId"));
            warehouse.put("warehouseCode", row.get("warehouseCode"));
            warehouse.put("warehouseName", row.get("warehouseName"));
            warehouse.put("isPrimary", row.get("isPrimary"));
            out.add(warehouse);
        }
        return out;
    }

    private Map<String, String> salesParams() {
        return sysParamService.getAll(PARAM_KEYS);
    }

    private static String str(Map<String, Object> map, String key) {
        Object value = map.get(key);
        return value == null ? "" : String.valueOf(value);
    }

    private static String blankToNull(String value) {
        if (value == null) return null;
        String trimmed = value.trim();
        return (trimmed.isEmpty() || "null".equalsIgnoreCase(trimmed)) ? null : trimmed;
    }
}
