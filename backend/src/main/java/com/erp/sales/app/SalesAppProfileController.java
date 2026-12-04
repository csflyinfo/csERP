package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.RequirePerm;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;
import java.util.Map;

/**
 * 业务员端「我的」：个人资料（屏30）与只读收款账户（屏31）。
 * 修改密码为本人操作，与 ERP 后台 {@code AuthController} 一致不设功能点门槛，
 * 仅 SALES_APP 端令牌可访问（SalesAppGuardInterceptor）。
 */
@RestController
@RequestMapping("/sales/app/profile")
public class SalesAppProfileController {

    private final SalesAppProfileService profileService;

    public SalesAppProfileController(SalesAppProfileService profileService) {
        this.profileService = profileService;
    }

    @RequirePerm(value = "sales_app.profile.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail() {
        return ApiResponse.ok(profileService.detail());
    }

    @PostMapping("/change-password")
    public ApiResponse<Map<String, Object>> changePassword(
            @Valid @RequestBody ChangePasswordRequest request) {
        profileService.changePassword(request.oldPassword(), request.newPassword());
        return ApiResponse.ok(Map.of("success", true));
    }

    @RequirePerm(value = "sales_app.profile.view", name = "查看")
    @PostMapping("/accounts")
    public ApiResponse<List<Map<String, Object>>> accounts() {
        return ApiResponse.ok(profileService.accounts());
    }

    public record ChangePasswordRequest(
            @NotBlank(message = "请输入原密码") String oldPassword,
            @NotBlank(message = "请输入新密码") String newPassword
    ) {}
}
