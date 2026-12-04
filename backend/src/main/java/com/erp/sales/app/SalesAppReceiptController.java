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
import java.util.List;
import java.util.Map;

/** 业务员收款账户、登记、撤销、结果和记录；HTTP 入口不开启事务，由统一幂等执行器包裹写操作。 */
@RestController
@RequestMapping("/sales/app/receipt")
public class SalesAppReceiptController {

    private final SalesAppReceiptService receipts;
    private final SalesAppReceiptCancellationService cancellations;
    private final IdempotencyService idempotency;

    public SalesAppReceiptController(SalesAppReceiptService receipts,
                                     SalesAppReceiptCancellationService cancellations,
                                     IdempotencyService idempotency) {
        this.receipts = receipts;
        this.cancellations = cancellations;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.receipt.view", name = "查看")
    @PostMapping("/accounts")
    public ApiResponse<List<Map<String, Object>>> accounts() {
        return ApiResponse.ok(receipts.accounts());
    }

    @RequirePerm(value = "sales_app.receipt.add", name = "新增")
    @PostMapping("/create")
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> request) {
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        return ApiResponse.ok(idempotency.execute("SALES_RECEIPT_CREATE", clientRequestId,
                new LinkedHashMap<>(request), () -> receipts.create(request)));
    }

    @RequirePerm(value = "sales_app.receipt.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(receipts.page(request));
    }

    @RequirePerm(value = "sales_app.receipt.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        String receiptNo = request.get("receiptNo") == null ? "" : String.valueOf(request.get("receiptNo")).trim();
        return ApiResponse.ok(receipts.detail(receiptNo));
    }

    /**
     * 撤销收款：仅本人当前仓、SALES_APP、未审核未入账未核销的待处理收款可撤销。
     * 现金已交账（PENDING_HANDOVER_CONFIRM）必须先由财务驳回；与解锁同事务、可幂等重试。
     */
    @RequirePerm(value = "sales_app.receipt.add", name = "撤销")
    @PostMapping("/cancel")
    public ApiResponse<Map<String, Object>> cancel(@RequestBody Map<String, Object> request) {
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        return ApiResponse.ok(idempotency.execute("SALES_RECEIPT_CANCEL", clientRequestId,
                new LinkedHashMap<>(request), () -> cancellations.cancelBySalesman(
                        text(request.get("receiptNo")), text(request.get("reason")))));
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }
}
