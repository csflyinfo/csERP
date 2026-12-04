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

/** PC 客户档案变更审核：分页/详情（真实 before/after diff）/通过（hash 防陈旧覆盖）/驳回。 */
@RestController
@RequestMapping("/sales/admin/customer-change")
public class CustomerChangeAdminController {

    private final SalesVisitAdminService admin;

    public CustomerChangeAdminController(SalesVisitAdminService admin) {
        this.admin = admin;
    }

    @RequirePerm(value = "sales.customer_apply.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(admin.changePage(request));
    }

    @RequirePerm(value = "sales.customer_apply.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(admin.changeDetail(applyId == null ? "" : String.valueOf(applyId)));
    }

    @RequirePerm(value = "sales.customer_apply.audit", name = "审核通过")
    @PostMapping("/approve")
    public ApiResponse<Map<String, Object>> approve(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(admin.changeApprove(applyId == null ? "" : String.valueOf(applyId)));
    }

    @RequirePerm(value = "sales.customer_apply.reject", name = "审核驳回")
    @PostMapping("/reject")
    public ApiResponse<Map<String, Object>> reject(@RequestBody Map<String, Object> request) {
        Object applyId = request.get("applyId");
        return ApiResponse.ok(admin.changeReject(applyId == null ? "" : String.valueOf(applyId), request));
    }
}
