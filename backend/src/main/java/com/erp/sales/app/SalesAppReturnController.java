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

/**
 * 业务员端销售退货（批二）：按单退货 / 按品退货。
 *
 * <p>受信任写接口：身份/客户/仓库/来源归属/单位/价格全部服务端决定，
 * 创建恒为 PENDING（待确认），复用 PC 的「推送仓库 → WMS 实收 → 实际入库 → 负向应收」全链，
 * HTTP 入口不开启事务，创建由统一幂等执行器包裹（bizType = SALES_RETURN_CREATE）。</p>
 */
@RestController
@RequestMapping("/sales/app/return")
public class SalesAppReturnController {

    private final SalesAppReturnService returns;
    private final IdempotencyService idempotency;

    public SalesAppReturnController(SalesAppReturnService returns, IdempotencyService idempotency) {
        this.returns = returns;
        this.idempotency = idempotency;
    }

    /** 可退发货单列表（本人 + 当前仓 + 归属客户，>30 天不可退）。 */
    @RequirePerm(value = "sales_app.return.view", name = "查看")
    @PostMapping("/outbound/page")
    public ApiResponse<PageResult<Map<String, Object>>> outboundPage(@RequestBody PageRequest request) {
        return ApiResponse.ok(returns.outboundPage(request));
    }

    /** 发货单详情（服务端重算每行可退量）。 */
    @RequirePerm(value = "sales_app.return.view", name = "查看")
    @PostMapping("/outbound/detail")
    public ApiResponse<Map<String, Object>> outboundDetail(@RequestBody Map<String, Object> request) {
        String outboundNo = request.get("outboundNo") == null
                ? "" : String.valueOf(request.get("outboundNo")).trim();
        return ApiResponse.ok(returns.outboundDetail(outboundNo));
    }

    /** 按品退货商品列表（库存仅展示，不作为退货上限）。 */
    @RequirePerm(value = "sales_app.return.view", name = "查看")
    @PostMapping("/goods/page")
    public ApiResponse<PageResult<Map<String, Object>>> goodsPage(@RequestBody PageRequest request) {
        return ApiResponse.ok(returns.goodsPage(request));
    }

    /** 按品退货筛选条件（分类/品牌/分类树），准入=可售商品或兑换物。 */
    @RequirePerm(value = "sales_app.return.view", name = "查看")
    @PostMapping("/goods/filters")
    public ApiResponse<Map<String, Object>> goodsFilters(@RequestBody Map<String, Object> request) {
        String customerCode = request.get("customerCode") == null
                ? "" : String.valueOf(request.get("customerCode")).trim();
        return ApiResponse.ok(returns.goodsFilters(customerCode));
    }

    /** 创建退货申请（恒 PENDING；按品异常只标记待后台审核，不拒绝）。 */
    @RequirePerm(value = "sales_app.return.add", name = "新增")
    @PostMapping("/create")
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> request) {
        String clientRequestId = request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
        return ApiResponse.ok(idempotency.execute("SALES_RETURN_CREATE", clientRequestId,
                new LinkedHashMap<>(request), () -> returns.create(request)));
    }

    /** 我的退货列表（statusCounts 在 summary.statusCounts）。 */
    @RequirePerm(value = "sales_app.return.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(returns.page(request));
    }

    /** 退货详情（时间线聚合申请→确认→推仓→实际入库→负向应收）。 */
    @RequirePerm(value = "sales_app.return.view", name = "查看")
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> request) {
        String applyNo = request.get("applyNo") == null
                ? "" : String.valueOf(request.get("applyNo")).trim();
        return ApiResponse.ok(returns.detail(applyNo));
    }

    /** 撤回退货申请（仅本人 + 当前仓 + PENDING → CANCELLED，释放可退额度）。 */
    @RequirePerm(value = "sales_app.return.add", name = "新增")
    @PostMapping("/cancel")
    public ApiResponse<Map<String, Object>> cancel(@RequestBody Map<String, Object> request) {
        String applyNo = request.get("applyNo") == null
                ? "" : String.valueOf(request.get("applyNo")).trim();
        return ApiResponse.ok(returns.cancel(applyNo));
    }
}
