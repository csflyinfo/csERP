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

/** 业务员端拓店申请：提交（幂等）+ 本人申请分页/详情（审核结果与驳回原因持久可查）。 */
@RestController
@RequestMapping("/sales/app/customer-apply")
public class SalesAppCustomerApplyController {

    private final SalesAppCustomerApplyService applies;
    private final IdempotencyService idempotency;

    public SalesAppCustomerApplyController(SalesAppCustomerApplyService applies,
                                           IdempotencyService idempotency) {
        this.applies = applies;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.customer_application.add", name = "提交拓店申请")
    @PostMapping("/submit")
    public ApiResponse<Map<String, Object>> submit(@RequestBody Map<String, Object> request) {
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        Map<String, Object> fingerprint = new LinkedHashMap<>(request);
        fingerprint.remove("clientRequestId");
        return ApiResponse.ok(idempotency.execute(
                SalesAppCustomerApplyService.IDEM_BIZ_TYPE, clientRequestId, fingerprint,
                () -> applies.submit(request)));
    }

    @RequirePerm(value = "sales_app.customer_application.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(applies.myPage(request));
    }

    @RequirePerm(value = "sales_app.customer_application.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(applies.myDetail(applyId == null ? "" : String.valueOf(applyId)));
    }
}
