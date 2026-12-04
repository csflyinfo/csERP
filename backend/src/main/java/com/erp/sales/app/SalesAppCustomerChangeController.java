package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 业务员端客户档案变更申请（屏7/8）：
 * 提交（幂等，白名单五类字段）+ 本人申请分页/详情（真实 before/after diff）+ 本人撤回。
 */
@RestController
@RequestMapping("/sales/app/customer-change")
public class SalesAppCustomerChangeController {

    private final SalesAppCustomerChangeService changes;
    private final IdempotencyService idempotency;

    public SalesAppCustomerChangeController(SalesAppCustomerChangeService changes,
                                            IdempotencyService idempotency) {
        this.changes = changes;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.customer_application.add", name = "提交客户档案变更申请")
    @PostMapping("/submit")
    public ApiResponse<Map<String, Object>> submit(@RequestBody Map<String, Object> request) {
        Object customerCode = request.get("customerCode");
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        Map<String, Object> fingerprint = new LinkedHashMap<>(request);
        fingerprint.remove("clientRequestId");
        return ApiResponse.ok(idempotency.execute(
                SalesAppCustomerChangeService.IDEM_BIZ_TYPE, clientRequestId, fingerprint,
                () -> changes.submit(customerCode == null ? "" : String.valueOf(customerCode), request)));
    }

    @RequirePerm(value = "sales_app.customer_application.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(changes.myPage(request));
    }

    @RequirePerm(value = "sales_app.customer_application.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(changes.myDetail(applyId == null ? "" : String.valueOf(applyId)));
    }

    @RequirePerm(value = "sales_app.customer_application.add", name = "撤回客户档案变更申请")
    @PostMapping("/cancel")
    public ApiResponse<Map<String, Object>> cancel(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(changes.cancel(applyId == null ? "" : String.valueOf(applyId)));
    }
}
