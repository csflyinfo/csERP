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
 * 业务员端拜访签到/离店/记录（屏33/34/35/36）。
 * 签到与离店均经统一幂等（弱网重试不产生重复记录），重复请求返回首次结果。
 */
@RestController
@RequestMapping("/sales/app/visit")
public class SalesVisitRecordController {

    private final SalesVisitRecordService visits;
    private final IdempotencyService idempotency;

    public SalesVisitRecordController(SalesVisitRecordService visits, IdempotencyService idempotency) {
        this.visits = visits;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.visit.edit", name = "拜访签到")
    @PostMapping("/checkin")
    public ApiResponse<Map<String, Object>> checkin(@RequestBody Map<String, Object> request) {
        Object customerCode = request.get("customerCode");
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        Map<String, Object> fingerprint = new LinkedHashMap<>(request);
        fingerprint.remove("clientRequestId");
        Object locationRaw = request.get("location");
        @SuppressWarnings("unchecked")
        Map<String, Object> location = locationRaw instanceof Map<?, ?> m
                ? (Map<String, Object>) m : null;
        return ApiResponse.ok(idempotency.execute(
                SalesVisitRecordService.IDEM_BIZ_TYPE_CHECKIN, clientRequestId, fingerprint,
                () -> visits.checkin(customerCode == null ? "" : String.valueOf(customerCode),
                        location)));
    }

    @RequirePerm(value = "sales_app.visit.edit", name = "离店完成拜访")
    @PostMapping("/checkout")
    public ApiResponse<Map<String, Object>> checkout(@RequestBody Map<String, Object> request) {
        Object recordId = request.get("recordId");
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        Map<String, Object> fingerprint = new LinkedHashMap<>(request);
        fingerprint.remove("clientRequestId");
        return ApiResponse.ok(idempotency.execute(
                SalesVisitRecordService.IDEM_BIZ_TYPE_CHECKOUT, clientRequestId, fingerprint,
                () -> visits.checkout(recordId == null ? "" : String.valueOf(recordId), request)));
    }

    @RequirePerm(value = "sales_app.visit.view", name = "查看拜访记录")
    @PostMapping("/records")
    public ApiResponse<Map<String, Object>> records(@RequestBody Map<String, Object> request) {
        Object period = request.get("period");
        return ApiResponse.ok(visits.records(period == null ? "THIS_WEEK" : String.valueOf(period)));
    }

    @RequirePerm(value = "sales_app.visit.view", name = "查看拜访记录详情")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object recordId = request.get("recordId");
        return ApiResponse.ok(visits.detail(recordId == null ? "" : String.valueOf(recordId)));
    }
}
