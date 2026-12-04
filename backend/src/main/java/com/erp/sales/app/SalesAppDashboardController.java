package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/** 业务员端工作台轻量聚合。 */
@RestController
@RequestMapping("/sales/app/dashboard")
public class SalesAppDashboardController {

    private final SalesAppDashboardService dashboardService;

    public SalesAppDashboardController(SalesAppDashboardService dashboardService) {
        this.dashboardService = dashboardService;
    }

    @RequirePerm(value = "sales_app.home.view", name = "查看")
    @GetMapping("/today")
    public ApiResponse<Map<String, Object>> today() {
        return ApiResponse.ok(dashboardService.today());
    }
}
