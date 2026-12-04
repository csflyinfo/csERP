package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import com.erp.system.OperationLogService;
import com.erp.system.PasswordService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 业务员端「我的」：个人资料（屏30）、修改密码、只读收款账户（屏31）。
 *
 * <p>改密复用 ERP 后台同一套 {@link PasswordService} 规则（旧密码校验、强度、
 * 近 3 次历史、历史裁剪）与审计通道，不复制算法；不记录任何密码明文。
 * 收款账户只读当前业务员正常绑定且账户启用的配置，不返回余额、不建自助绑定。
 */
@Service
public class SalesAppProfileService {

    private final JdbcTemplate jdbc;
    private final SalesAppContext context;
    private final PasswordService passwordService;
    private final OperationLogService opLog;

    public SalesAppProfileService(JdbcTemplate jdbc, SalesAppContext context,
                                  PasswordService passwordService, OperationLogService opLog) {
        this.jdbc = jdbc;
        this.context = context;
        this.passwordService = passwordService;
        this.opLog = opLog;
    }

    /**
     * 当前员工档案 + 当前仓与角色。直属主管只在档案可靠存在时给出（唯一正常档案姓名），
     * 缺失/重名一律 null；人员档案没有片区字段，不返回伪片区。
     */
    public Map<String, Object> detail() {
        SalesIdentity identity = context.requireIdentity();
        Map<String, Object> out = new LinkedHashMap<>();
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT employee_id, employee_code, employee_name, mobile, department, position, "
                        + "parent_salesman FROM base_employee WHERE employee_id = ?",
                identity.employeeId());
        if (!rows.isEmpty()) {
            Map<String, Object> employee = rows.get(0);
            out.put("employeeId", employee.get("employee_id"));
            out.put("employeeCode", employee.get("employee_code"));
            out.put("employeeName", employee.get("employee_name"));
            out.put("mobile", employee.get("mobile"));
            out.put("department", employee.get("department"));
            out.put("position", employee.get("position"));
            out.put("supervisor", supervisor(employee.get("parent_salesman")));
        }
        out.put("warehouseId", identity.warehouseId());
        out.put("warehouseName", identity.warehouseName());
        CurrentUser.Principal principal = CurrentUser.get();
        if (principal != null) {
            out.put("roleCodes", new ArrayList<>(principal.roleCodes()));
            out.put("primaryRoleCode", principal.primaryRoleCode());
        }
        return out;
    }

    /** 直属主管：parent_salesman 存姓名，仅全量档案中唯一且正常的同名人员才给编码，否则 null。 */
    private Map<String, Object> supervisor(Object parentName) {
        if (parentName == null || String.valueOf(parentName).isBlank()) return null;
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT employee_code, employee_name FROM base_employee "
                        + "WHERE employee_name = ? AND status = 'NORMAL'",
                String.valueOf(parentName));
        if (rows.size() != 1) return null;
        Map<String, Object> supervisor = new LinkedHashMap<>();
        supervisor.put("name", rows.get(0).get("employee_name"));
        supervisor.put("code", rows.get(0).get("employee_code"));
        return supervisor;
    }

    /**
     * 修改本人密码：与 {@code AuthController.changePassword} 同一套规则与审计，
     * 改密后按现有安全机制生效（哈希更新 + must_change_pwd 清首登标志），
     * 响应真实结果；全程不记录密码。
     */
    @Transactional
    public void changePassword(String oldPassword, String newPassword) {
        SalesIdentity identity = context.requireIdentity();
        CurrentUser.Principal me = CurrentUser.get();
        if (me == null || me.userId() == null) {
            throw new IllegalArgumentException("登录状态已失效，请重新登录");
        }
        List<Map<String, Object>> rows = jdbc.queryForList(
                "SELECT username, display_name, password FROM sys_user_runtime WHERE user_id = ?",
                me.userId());
        if (rows.isEmpty()) throw new IllegalArgumentException("账号不存在，请联系管理员");
        Map<String, Object> db = rows.get(0);
        String username = str(db.get("username"));
        if (!passwordService.matches(oldPassword, str(db.get("password")))) {
            opLog.logFail("system.user", "CHANGE_PASSWORD", username, "原密码错误");
            throw new IllegalArgumentException("原密码不正确");
        }
        if (newPassword == null || newPassword.isBlank()) {
            throw new IllegalArgumentException("新密码不能为空");
        }
        if (newPassword.equals(oldPassword)) {
            throw new IllegalArgumentException("新密码不能与原密码相同");
        }
        passwordService.validateStrength(newPassword);
        passwordService.assertNotReused(me.userId(), newPassword);

        String encoded = passwordService.encode(newPassword);
        jdbc.update("UPDATE sys_user_runtime SET password = ?, must_change_pwd = FALSE, "
                        + "pwd_update_time = CURRENT_TIMESTAMP, updated_at = CURRENT_TIMESTAMP "
                        + "WHERE user_id = ?",
                encoded, me.userId());
        passwordService.recordHistory(me.userId(), encoded);
        opLog.logSensitive("system.user", "CHANGE_PASSWORD", "用户", me.userId(), me.username(),
                "业务员端用户「" + str(db.get("display_name")) + "」自助修改密码");
    }

    /**
     * 当前业务员只读收款账户：本人正常绑定、账户正常且 sales_app_enabled=true。
     * 复用 V139 sales_app_employee_fund_account；不返回余额、不建员工自助绑定。
     * accountNo 返回完整账号（收款登记需快照），展示掩码由 Flutter 端处理。
     */
    public List<Map<String, Object>> accounts() {
        SalesIdentity identity = context.requireIdentity();
        return jdbc.query("SELECT f.fund_account_id, f.fund_account_code, f.fund_account_name, "
                        + "f.account_type, f.sales_app_payment_method, f.sales_app_qr_url, "
                        + "f.sales_app_account_name, f.sales_app_account_no, f.sales_app_instruction, "
                        + "f.sales_app_proof_required, f.sales_app_sort_order, f.bank_name, f.per_single_limit "
                        + "FROM sales_app_employee_fund_account b "
                        + "JOIN base_fund_account f ON f.fund_account_id = b.fund_account_id "
                        + "WHERE b.employee_id = ? AND b.status = 'NORMAL' "
                        + "AND f.status = 'NORMAL' AND f.sales_app_enabled = TRUE "
                        + "ORDER BY f.sales_app_sort_order ASC, f.fund_account_code ASC",
                (rs, rowNum) -> {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("fundAccountId", rs.getString("fund_account_id"));
                    row.put("fundAccountCode", rs.getString("fund_account_code"));
                    row.put("fundAccountName", rs.getString("fund_account_name"));
                    String method = rs.getString("sales_app_payment_method");
                    row.put("paymentMethod", method);
                    row.put("paymentMethodText", SalesAppReceiptService.paymentMethodText(method));
                    row.put("qrUrl", rs.getString("sales_app_qr_url"));
                    row.put("accountName", rs.getString("sales_app_account_name"));
                    row.put("accountNo", rs.getString("sales_app_account_no"));
                    row.put("instruction", rs.getString("sales_app_instruction"));
                    row.put("proofRequired", rs.getBoolean("sales_app_proof_required"));
                    row.put("bankName", rs.getString("bank_name"));
                    row.put("perSingleLimit", rs.getBigDecimal("per_single_limit"));
                    return row;
                }, identity.employeeId());
    }

    private static String str(Object value) {
        return value == null ? "" : String.valueOf(value);
    }
}
