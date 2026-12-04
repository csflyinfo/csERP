package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.idempotency.IdempotencyService;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 业务员端轻量拜访计划（屏25/26）：未来 7 天计划查询、整次保存（幂等）、当天快速加入。
 */
@RestController
@RequestMapping("/sales/app/visit-plan")
public class SalesVisitPlanController {

    private final SalesVisitPlanService plans;
    private final IdempotencyService idempotency;

    public SalesVisitPlanController(SalesVisitPlanService plans, IdempotencyService idempotency) {
        this.plans = plans;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.visit.view", name = "查看拜访计划")
    @PostMapping("/list")
    public ApiResponse<Map<String, Object>> list(@RequestBody(required = false) Map<String, Object> request) {
        return ApiResponse.ok(plans.getPlans());
    }

    @RequirePerm(value = "sales_app.visit.edit", name = "保存拜访计划")
    @PostMapping("/save")
    public ApiResponse<Map<String, Object>> save(@RequestBody Map<String, Object> request) {
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        Map<String, Object> fingerprint = new LinkedHashMap<>(request);
        fingerprint.remove("clientRequestId");
        return ApiResponse.ok(idempotency.execute(
                SalesVisitPlanService.IDEM_BIZ_TYPE_SAVE, clientRequestId, fingerprint,
                () -> plans.savePlan(request)));
    }

    @RequirePerm(value = "sales_app.visit.edit", name = "当天快速加入拜访计划")
    @PostMapping("/quick-add")
    public ApiResponse<Map<String, Object>> quickAdd(@RequestBody Map<String, Object> request) {
        Object customerCode = request.get("customerCode");
        return ApiResponse.ok(plans.quickAdd(customerCode == null ? "" : String.valueOf(customerCode)));
    }
}
