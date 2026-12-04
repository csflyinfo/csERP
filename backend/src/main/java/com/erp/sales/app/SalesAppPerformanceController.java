package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/**
 * 业务员端业绩看板（原型屏28）：四期间汇总 + 环比 + 近 6 个月趋势 + 客户/商品 Top5。
 */
@RestController
@RequestMapping("/sales/app/performance")
public class SalesAppPerformanceController {

    private final SalesAppPerformanceService performanceService;

    public SalesAppPerformanceController(SalesAppPerformanceService performanceService) {
        this.performanceService = performanceService;
    }

    @RequirePerm(value = "sales_app.performance.view", name = "查看")
    @PostMapping("/summary")
    public ApiResponse<Map<String, Object>> summary(@RequestBody(required = false) Map<String, Object> body) {
        String period = body == null ? null : (String) body.get("period");
        return ApiResponse.ok(performanceService.summary(period));
    }
}
