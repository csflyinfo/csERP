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

/** 屏 19～21 业务员现金交账；HTTP 入口不开启事务。 */
@RestController
@RequestMapping("/sales/app/handover")
public class SalesHandoverController {

    private final SalesHandoverService handovers;
    private final IdempotencyService idempotency;

    public SalesHandoverController(SalesHandoverService handovers, IdempotencyService idempotency) {
        this.handovers = handovers;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.handover.view", name = "查看")
    @PostMapping("/candidates")
    public ApiResponse<Map<String, Object>> candidates() {
        return ApiResponse.ok(handovers.candidates());
    }

    @RequirePerm(value = "sales_app.handover.add", name = "提交")
    @PostMapping("/create")
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> request) {
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        return ApiResponse.ok(idempotency.execute("SALES_HANDOVER_CREATE", clientRequestId,
                new LinkedHashMap<>(request), () -> handovers.create(request)));
    }

    @RequirePerm(value = "sales_app.handover.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(handovers.page(request));
    }

    @RequirePerm(value = "sales_app.handover.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        String handoverNo = request.get("handoverNo") == null
                ? "" : String.valueOf(request.get("handoverNo")).trim();
        return ApiResponse.ok(handovers.detail(handoverNo));
    }
}
