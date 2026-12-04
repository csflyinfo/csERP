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

/**
 * PC 拜访计划管理：分页/详情（含有效执行统计与逾期标志）/后台代建/催办。
 * 催办：真实给业务员发 VISIT 站内消息（SalesVisitAdminService#planRemind），
 * 返回真实 messageId；校验失败（计划不存在/越权/业务员无档案）报真实错误。
 */
@RestController
@RequestMapping("/sales/admin/visit-plan")
public class SalesVisitPlanAdminController {

    private final SalesVisitAdminService admin;

    public SalesVisitPlanAdminController(SalesVisitAdminService admin) {
        this.admin = admin;
    }

    @RequirePerm(value = "sales.visit_plan.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(admin.planPage(request));
    }

    @RequirePerm(value = "sales.visit_plan.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        Object planId = request.get("planId");
        return ApiResponse.ok(admin.planDetail(planId == null ? "" : String.valueOf(planId)));
    }

    @RequirePerm(value = "sales.visit_plan.edit", name = "后台代建拜访计划")
    @PostMapping("/create")
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(admin.planCreate(request));
    }

    /** 催办：给计划归属业务员发站内消息，返回真实发送结果。 */
    @RequirePerm(value = "sales.visit_plan.edit", name = "催办拜访计划")
    @PostMapping("/remind")
    public ApiResponse<Map<String, Object>> remind(@RequestBody Map<String, Object> request) {
        Object planId = request.get("planId");
        return ApiResponse.ok(admin.planRemind(planId == null ? "" : String.valueOf(planId)));
    }
}
