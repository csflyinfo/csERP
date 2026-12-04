package com.erp.sales.app;

import com.erp.auth.AuthSupport;
import com.erp.common.security.CurrentUser;
import com.erp.common.util.JwtUtil;
import com.erp.system.SysParamService;
import com.erp.system.perm.MenuMetaService;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.InjectMocks;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockHttpServletRequest;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

@ExtendWith(MockitoExtension.class)
class SalesAppAuthServiceTest {

    @Mock JdbcTemplate jdbc;
    @Mock JwtUtil jwtUtil;
    @Mock AuthSupport authSupport;
    @Mock MenuMetaService menuMetaService;
    @Mock SysParamService sysParamService;
    @InjectMocks SalesAppAuthService service;

    private final MockHttpServletRequest request = new MockHttpServletRequest();

    @AfterEach
    void clearCurrentUser() {
        CurrentUser.clear();
    }

    @Test
    void multiWarehouseReturnsOptionsWithoutIssuingToken() {
        stubValidAccount(List.of(warehouse("W1"), warehouse("W2")));

        Map<String, Object> result = service.login("sales01", "secret", null, request);

        assertThat(result).containsEntry("needWarehouse", true);
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> options = (List<Map<String, Object>>) result.get("warehouses");
        assertThat(options).extracting(w -> w.get("warehouseId")).containsExactly("W1", "W2");
        assertThat(result).doesNotContainKey("token");
        verifyNoInteractions(jwtUtil, menuMetaService);
        verify(authSupport, never()).afterLoginSuccess(any(), any());
    }

    @Test
    void singleWarehouseIssuesSalesTokenWithServerSideIdentity() {
        stubValidAccount(List.of(warehouse("W1")));
        when(authSupport.resolvePrimaryRoleCode(any(), any())).thenReturn("SALES_APP_CLERK");
        when(jwtUtil.generateToken(anyString(), anyString(), anyString(), any(), anyString(), anyString(), anyString()))
                .thenReturn("signed-token");
        when(menuMetaService.userTree("SALES_APP")).thenReturn(List.of());
        when(menuMetaService.mine()).thenReturn(Map.of(
                "superAdmin", false, "funcs", List.of("sales.order.create"), "fields", List.of()));
        when(sysParamService.getAll(any())).thenReturn(Map.of("SALES_APP_VISIT_SIGN_REQUIRED", "Y"));

        Map<String, Object> result = service.login("sales01", "secret", null, request);

        assertThat(result).containsEntry("token", "signed-token");
        @SuppressWarnings("unchecked")
        Map<String, Object> user = (Map<String, Object>) result.get("user");
        assertThat(user).containsEntry("employeeId", "E1")
                .containsEntry("employeeCode", "S001")
                .containsEntry("warehouseId", "W1")
                .containsEntry("warehouseCode", "WH01");
        assertThat(result).containsEntry("superAdmin", false);
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> warehouses = (List<Map<String, Object>>) result.get("warehouses");
        assertThat(warehouses).hasSize(1);
        assertThat(warehouses.get(0)).containsEntry("warehouseId", "W1");
        assertThat(CurrentUser.get()).isNull();
        verify(jwtUtil).generateToken("U1", "sales01", "业务员一",
                List.of("SALES_APP_CLERK"), "SALES_APP", "W1", "E1");
    }

    @Test
    void warehouseOutsideUserBindingsIsRejected() {
        stubValidAccount(List.of(warehouse("W1"), warehouse("W2")));

        assertThatThrownBy(() -> service.login("sales01", "secret", "W3", request))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("所选仓库不可用，请重新选择");
        verifyNoInteractions(jwtUtil);
    }

    @Test
    void erpOnlyRoleCannotLoginToSalesApp() {
        Map<String, Object> user = user();
        when(authSupport.findLoginUser("sales01")).thenReturn(user);
        when(authSupport.loadRoles("U1")).thenReturn(List.of(Map.of(
                "roleCode", "SALES_CLERK", "appType", "ERP", "roleName", "销售员")));

        assertThatThrownBy(() -> service.login("sales01", "secret", null, request))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("账号未分配业务员端角色，请联系管理员");
        verifyNoInteractions(jdbc, jwtUtil);
    }

    @Test
    void missingEmployeeBindingIsRejected() {
        Map<String, Object> user = user();
        user.put("employeeId", null);
        when(authSupport.findLoginUser("sales01")).thenReturn(user);
        when(authSupport.loadRoles("U1")).thenReturn(salesRoles());

        assertThatThrownBy(() -> service.login("sales01", "secret", null, request))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("账号未绑定人员档案，请联系管理员");
        verifyNoInteractions(jdbc, jwtUtil);
    }

    private void stubValidAccount(List<Map<String, Object>> warehouses) {
        Map<String, Object> user = user();
        when(authSupport.findLoginUser("sales01")).thenReturn(user);
        when(authSupport.loadRoles("U1")).thenReturn(salesRoles());
        List<Map<String, Object>> employees = new ArrayList<>();
        Map<String, Object> employee = new LinkedHashMap<>();
        employee.put("employee_id", "E1");
        employee.put("employee_code", "S001");
        employee.put("employee_name", "业务员一");
        employee.put("mobile", "13800000000");
        employee.put("department", "销售部");
        employee.put("position", "业务员");
        employee.put("status", "NORMAL");
        employees.add(employee);
        doReturn(employees).when(jdbc).queryForList(anyString(), eq("E1"));
        when(authSupport.warehouses("U1")).thenReturn(warehouses);
    }

    private static Map<String, Object> user() {
        Map<String, Object> user = new LinkedHashMap<>();
        user.put("userId", "U1");
        user.put("username", "sales01");
        user.put("displayName", "业务员一");
        user.put("employeeId", "E1");
        return user;
    }

    private static List<Map<String, Object>> salesRoles() {
        return List.of(Map.of(
                "roleCode", "SALES_APP_CLERK", "appType", "SALES_APP", "roleName", "业务员"));
    }

    private static Map<String, Object> warehouse(String id) {
        Map<String, Object> warehouse = new LinkedHashMap<>();
        warehouse.put("warehouseId", id);
        warehouse.put("warehouseCode", "WH01");
        warehouse.put("warehouseName", "主仓");
        warehouse.put("isPrimary", true);
        return warehouse;
    }
}
