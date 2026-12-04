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

/** PC 财务处理业务员交账、非现金到账与收款撤销；不复用或放开后台手工收款审核入口。 */
@RestController
@RequestMapping("/finance/sales-handover")
public class SalesHandoverFinanceController {

    private final SalesHandoverService handovers;
    private final SalesAppReceiptConfirmationService confirmations;
    private final SalesAppReceiptCancellationService cancellations;

    public SalesHandoverFinanceController(SalesHandoverService handovers,
                                          SalesAppReceiptConfirmationService confirmations,
                                          SalesAppReceiptCancellationService cancellations) {
        this.handovers = handovers;
        this.confirmations = confirmations;
        this.cancellations = cancellations;
    }

    @RequirePerm(value = "fin.sales_handover.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(handovers.financePage(request));
    }

    @RequirePerm(value = "fin.sales_handover.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(handovers.financeDetail(text(request.get("handoverNo"))));
    }

    @RequirePerm(value = "fin.sales_handover.audit", name = "确认交账")
    @PostMapping("/confirm")
    public ApiResponse<Map<String, Object>> confirm(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(handovers.confirm(text(request.get("handoverNo"))));
    }

    @RequirePerm(value = "fin.sales_handover.reject", name = "驳回交账")
    @PostMapping("/reject")
    public ApiResponse<Map<String, Object>> reject(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(handovers.reject(text(request.get("handoverNo")), text(request.get("reason"))));
    }

    @RequirePerm(value = "fin.sales_receipt.confirm", name = "确认到账")
    @PostMapping("/receipt/confirm")
    public ApiResponse<Map<String, Object>> confirmReceipt(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(confirmations.confirmNonCash(text(request.get("receiptNo"))));
    }

    /**
     * PC 撤销/作废业务员端收款：走与 APP 相同的受控服务与状态机，不放开 FinanceController 手工旁路。
     * 仅未审核、未入账、无资金/核销且处于待处理状态的收款可撤销；重复撤销幂等返回真实详情。
     */
    @RequirePerm(value = "fin.sales_receipt.cancel", name = "撤销收款")
    @PostMapping("/receipt/cancel")
    public ApiResponse<Map<String, Object>> cancelReceipt(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(cancellations.cancelByFinance(
                text(request.get("receiptNo")), text(request.get("reason"))));
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }
}
