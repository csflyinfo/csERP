package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/**
 * 业务员端登录入口：用户名/工号 + 密码，两步选仓。
 *
 * <p>签发的 JWT 固定 appType=SALES_APP 并带当前 employeeId、warehouseId；
 * 切换仓库必须重新登录，不能在原令牌中直接改写仓库。
 */
@RestController
@RequestMapping("/sales/app")
public class SalesAppAuthController {

    private final SalesAppAuthService salesAppAuthService;

    public SalesAppAuthController(SalesAppAuthService salesAppAuthService) {
        this.salesAppAuthService = salesAppAuthService;
    }

    @PostMapping("/login")
    public ApiResponse<Map<String, Object>> login(@Valid @RequestBody SalesLoginRequest request,
                                                  HttpServletRequest httpReq) {
        return ApiResponse.ok(salesAppAuthService.login(
                request.username(), request.password(), request.warehouseId(), httpReq));
    }

    public record SalesLoginRequest(
            @NotBlank(message = "请输入用户名或工号") String username,
            @NotBlank(message = "请输入密码") String password,
            String warehouseId
    ) {}
}
