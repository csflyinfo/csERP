package com.erp.sales;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.RequirePerm;
import com.erp.system.OperationAction;
import com.erp.system.OperationLogService;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;
import java.util.Map;

/** 报表运维中的历史归属异常核对入口，仅复用现有报表运维权限。 */
@RestController
@RequestMapping("/report/center/admin/ownership-exceptions")
public class SalesOwnershipExceptionController {

    private final SalesOwnershipExceptionService service;
    private final OperationLogService opLog;

    public SalesOwnershipExceptionController(SalesOwnershipExceptionService service, OperationLogService opLog) {
        this.service = service;
        this.opLog = opLog;
    }

    @PostMapping("/page")
    @RequirePerm("report.admin.view")
    public ApiResponse<Map<String, Object>> page(@RequestBody(required = false) Map<String, Object> req) {
        return ApiResponse.ok(service.page(req == null ? Map.of() : req));
    }

    @PostMapping("/employees")
    @RequirePerm("report.admin.view")
    public ApiResponse<List<Map<String, Object>>> employees(@RequestBody(required = false) Map<String, Object> req) {
        Object value = req == null ? null : req.get("keyword");
        String keyword = value == null ? "" : String.valueOf(value);
        return ApiResponse.ok(service.employees(keyword));
    }

    @PostMapping("/resolve")
    @RequirePerm("report.admin.view")
    public ApiResponse<Map<String, Object>> resolve(@RequestBody Map<String, Object> req) {
        Map<String, Object> result = service.resolve(req == null ? Map.of() : req);
        opLog.log("report.admin", OperationAction.UPDATE, "sales_ownership_exception",
                String.valueOf(result.get("exceptionId")), String.valueOf(result.get("recordNo")),
                "历史归属人工核对：" + result.get("tableName") + "/" + result.get("recordKey")
                        + "，" + result.get("oldSalesman") + " → " + result.get("salesman")
                        + "(" + result.get("salesmanCode") + ")，依据：" + result.get("remark"));
        return ApiResponse.ok(result);
    }
}
