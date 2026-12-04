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

/** 业务员端客户列表。 */
@RestController
@RequestMapping("/sales/app/customer")
public class SalesAppCustomerController {

    private final SalesAppCustomerService customerService;

    public SalesAppCustomerController(SalesAppCustomerService customerService) {
        this.customerService = customerService;
    }

    @RequirePerm(value = "sales_app.customer.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(customerService.page(request));
    }

    @RequirePerm(value = "sales_app.customer.view", name = "查看")
    @PostMapping("/filters")
    public ApiResponse<Map<String, Object>> filters() {
        return ApiResponse.ok(customerService.filterOptions());
    }

    @RequirePerm(value = "sales_app.customer.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object code = request.get("customerCode");
        return ApiResponse.ok(customerService.detail(code == null ? "" : String.valueOf(code)));
    }
}
