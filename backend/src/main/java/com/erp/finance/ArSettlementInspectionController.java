package com.erp.finance;

import com.erp.common.api.ApiResponse;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;
import java.util.Map;

/**
 * 应收结算锁巡检（PC 财务端，docs 管理通APP-业务员端一期产品方案-V2.1.md §5.6 一致性兜底）。
 *
 * <p>巡检与强制解锁分离：查看 {@code fin.sales_lock.view} 只读；解锁 {@code fin.sales_lock.unlock}
 * 独立授权，原因必填、逐笔复核、审计留痕。锁主仍是有效待处理的 SALES_APP 收款时由服务端拒绝，
 * 前端仅对可解锁异常显示解锁入口。
 */
@RestController
@RequestMapping("/finance/sales-lock")
public class ArSettlementInspectionController {

    private final ArSettlementInspectionService inspection;

    public ArSettlementInspectionController(ArSettlementInspectionService inspection) {
        this.inspection = inspection;
    }

    /** 双向巡检：返回异常明细 + 按类型汇总；body 可选 {type, keyword} 过滤。 */
    @RequirePerm(value = "fin.sales_lock.view", name = "查看")
    @PostMapping("/inspect")
    public ApiResponse<Map<String, Object>> inspect(@RequestBody(required = false) Map<String, Object> body) {
        return ApiResponse.ok(inspection.inspect(body == null ? Map.of() : body));
    }

    /** 强制解锁：body {arNos:[...], reason}；原因必填，逐笔 FOR UPDATE 复核并写审计与操作日志。 */
    @RequirePerm(value = "fin.sales_lock.unlock", name = "强制解锁")
    @PostMapping("/unlock")
    public ApiResponse<Map<String, Object>> unlock(@RequestBody Map<String, Object> body) {
        List<?> raw = body.get("arNos") instanceof List<?> list ? list : List.of();
        List<String> arNos = raw.stream().map(String::valueOf).toList();
        String reason = body.get("reason") == null ? "" : String.valueOf(body.get("reason"));
        return ApiResponse.ok(inspection.forceUnlock(arNos, reason));
    }
}
