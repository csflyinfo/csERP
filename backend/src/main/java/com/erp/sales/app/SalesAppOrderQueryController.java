package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/** 业务员本人当前仓订单查询与履约进度；和写订单控制器分离，避免查询影响创建事务。 */
@RestController
@RequestMapping("/sales/app/order")
public class SalesAppOrderQueryController {

    private final SalesAppOrderQueryService orders;

    public SalesAppOrderQueryController(SalesAppOrderQueryService orders) {
        this.orders = orders;
    }

    @RequirePerm(value = "sales_app.order.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(orders.page(request));
    }

    @RequirePerm(value = "sales_app.order.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object orderId = request.get("orderId");
        if (orderId == null) orderId = request.get("orderNo");
        return ApiResponse.ok(orders.detail(orderId == null ? "" : String.valueOf(orderId)));
    }
}
