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

/** SALES_APP 订单写入口：HTTP 层不开启事务，由统一幂等执行器包裹业务动作。 */
@RestController
@RequestMapping("/sales/app/order")
public class SalesAppOrderController {

    private final SalesAppOrderService orders;
    private final SalesAppOrderUpdateService orderUpdates;
    private final IdempotencyService idempotency;

    public SalesAppOrderController(SalesAppOrderService orders, SalesAppOrderUpdateService orderUpdates,
                                   IdempotencyService idempotency) {
        this.orders = orders;
        this.orderUpdates = orderUpdates;
        this.idempotency = idempotency;
    }

    @RequirePerm(value = "sales_app.order.add", name = "新增")
    @PostMapping("/create")
    public ApiResponse<Map<String, Object>> create(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(idempotency.execute("SALES_ORDER_CREATE",
                clientRequestId(request), fingerprint(request), () -> orders.create(request)));
    }

    /** 改单：仅 PENDING 允许，服务端重新取价，库存按「可用 + 本单已占用」校验。 */
    @RequirePerm(value = "sales_app.order.edit", name = "修改")
    @PostMapping("/update")
    public ApiResponse<Map<String, Object>> update(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(idempotency.execute("SALES_ORDER_UPDATE",
                clientRequestId(request), fingerprint(request), () -> orderUpdates.update(request)));
    }

    /** 撤单：PENDING/APPROVED 允许，释放未出库部分的库存锁定；已有出库/发货的订单拒绝。 */
    @RequirePerm(value = "sales_app.order.close", name = "关闭")
    @PostMapping("/close")
    public ApiResponse<Map<String, Object>> close(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(idempotency.execute("SALES_ORDER_CLOSE",
                clientRequestId(request), fingerprint(request), () -> orderUpdates.close(request)));
    }

    private static String clientRequestId(Map<String, Object> request) {
        return request.get("clientRequestId") == null
                ? "" : String.valueOf(request.get("clientRequestId"));
    }

    private static Map<String, Object> fingerprint(Map<String, Object> request) {
        Map<String, Object> fingerprint = new LinkedHashMap<>(request);
        // 授权密码只用于当次重放，不能进入请求摘要；授权账号同样不参与重放身份识别。
        fingerprint.remove("approverPassword");
        fingerprint.remove("approverAccount");
        return fingerprint;
    }
}
