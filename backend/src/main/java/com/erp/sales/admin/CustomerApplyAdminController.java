package com.erp.sales.admin;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/** PC 拓店申请审核：分页/详情/通过（原子抢占+同事务建档）/驳回（原因必填）。 */
@RestController
@RequestMapping("/sales/admin/customer-apply")
public class CustomerApplyAdminController {

    private final SalesVisitAdminService admin;

    public CustomerApplyAdminController(SalesVisitAdminService admin) {
        this.admin = admin;
    }

    @RequirePerm(value = "sales.customer_apply.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(admin.applyPage(request));
    }

    @RequirePerm(value = "sales.customer_apply.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(admin.applyDetail(applyId == null ? "" : String.valueOf(applyId)));
    }

    @RequirePerm(value = "sales.customer_apply.audit", name = "审核通过")
    @PostMapping("/audit")
    public ApiResponse<Map<String, Object>> audit(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(admin.applyAudit(applyId == null ? "" : String.valueOf(applyId), request));
    }

    @RequirePerm(value = "sales.customer_apply.reject", name = "审核驳回")
    @PostMapping("/reject")
    public ApiResponse<Map<String, Object>> reject(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(admin.applyReject(applyId == null ? "" : String.valueOf(applyId), request));
    }
}
