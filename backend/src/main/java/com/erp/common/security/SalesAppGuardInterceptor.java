package com.erp.common.security;

import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.stereotype.Component;
import org.springframework.web.servlet.HandlerInterceptor;

import java.util.Map;

/**
 * 业务员端类型隔离拦截器。
 *
 * <p>/sales/app/**（登录端点除外）只接受 appType=SALES_APP 的令牌，防止 ERP、
 * PDA 或司机令牌串端调用业务员接口。功能点授权仍由 RequirePermInterceptor 负责。
 */
@Component
public class SalesAppGuardInterceptor implements HandlerInterceptor {

    public static final String LOGIN_PATH = "/sales/app/login";

    private final ObjectMapper objectMapper;

    public SalesAppGuardInterceptor(ObjectMapper objectMapper) {
        this.objectMapper = objectMapper;
    }

    @Override
    public boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler)
            throws Exception {
        CurrentUser.Principal user = CurrentUser.get();
        if (user != null && user.isSalesApp()) return true;
        response.setStatus(HttpServletResponse.SC_UNAUTHORIZED);
        response.setContentType("application/json;charset=UTF-8");
        objectMapper.writeValue(response.getWriter(), Map.of(
                "code", "401",
                "message", "请使用业务员端重新登录（选择作业仓库）"
        ));
        return false;
    }
}
