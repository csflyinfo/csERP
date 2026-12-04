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

/** 业务员收款前的应收选择，只读查询不改变结算状态。 */
@RestController
@RequestMapping("/sales/app/ar")
public class SalesAppReceivableController {

    private final SalesAppReceivableService receivables;

    public SalesAppReceivableController(SalesAppReceivableService receivables) {
        this.receivables = receivables;
    }

    @RequirePerm(value = "sales_app.receipt.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(receivables.page(request));
    }
}
