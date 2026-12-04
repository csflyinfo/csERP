package com.erp.sales.app;

import com.erp.sales.SalesOrderUpdateService;
import com.erp.sales.SalesOrderUpdateService.AppOperator;
import com.erp.sales.SalesOrderUpdateService.CloseResult;
import com.erp.sales.SalesOrderUpdateService.UpdateCommand;
import com.erp.sales.SalesOrderUpdateService.UpdateResult;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.stereotype.Service;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 业务员改单 / 撤单：与开单同口径——身份、仓库、归属只信 JWT 派生身份，
 * 价格/单位/税率由 {@link SalesAppOrderDetailNormalizer} 重新取价，
 * 状态机、库存口径、低价授权、日结守卫全部落在共享的
 * {@link SalesOrderUpdateService}（PC 与 APP 同一套规则）。
 */
@Service
public class SalesAppOrderUpdateService {

    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final SalesAppOrderDetailNormalizer normalizer;
    private final SalesOrderUpdateService orderUpdater;

    public SalesAppOrderUpdateService(SalesAppContext context, SalesAppCustomerService customers,
                                      SalesAppOrderDetailNormalizer normalizer,
                                      SalesOrderUpdateService orderUpdater) {
        this.context = context;
        this.customers = customers;
        this.normalizer = normalizer;
        this.orderUpdater = orderUpdater;
    }

    public Map<String, Object> update(Map<String, Object> request) {
        SalesIdentity identity = context.requireIdentity();
        String orderKey = text(request.get("orderId"));
        if (orderKey.isEmpty()) throw new IllegalArgumentException("缺少 orderId");
        String customerCode = text(request.get("customerCode"));
        if (customerCode.isEmpty()) throw new IllegalArgumentException("客户不能为空");
        Map<String, Object> customer = customers.requireOwnedCustomer(customerCode);
        // 明细重新取价：价格、单位、税率、换算全部服务端裁决，不信任历史详情或请求体金额
        List<Map<String, Object>> details = normalizer.normalize(customerCode, request.get("details"));
        String remark = text(request.get("remark"));
        if (remark.length() > 500) throw new IllegalArgumentException("备注长度不能超过 500 字");

        UpdateCommand command = new UpdateCommand(
                orderKey,
                customerCode,
                text(customer.get("customerName")),
                identity.salesmanName(),
                identity.salesmanCode(),
                identity.warehouseId(),
                text(request.get("deliveryType")),
                null, true,
                null, true,
                details.stream().map(d -> text(d.get("priceGroupCode")))
                        .filter(s -> !s.isEmpty()).findFirst().orElse(""),
                remark,
                details,
                request);
        AppOperator operator = new AppOperator(identity.employeeId(), identity.salesmanCode(),
                identity.salesmanName(), identity.warehouseName());
        UpdateResult result = orderUpdater.update(command, operator);
        if (!result.success()) throw new IllegalArgumentException(result.error());
        Map<String, Object> response = new LinkedHashMap<>(result.toMap());
        response.put("status", "PENDING");
        response.put("statusText", "待审核");
        response.put("customerCode", customerCode);
        response.put("customerName", customer.get("customerName"));
        response.put("warehouse", identity.warehouseName());
        response.put("deliveryType", text(request.get("deliveryType")));
        return response;
    }

    public Map<String, Object> close(Map<String, Object> request) {
        SalesIdentity identity = context.requireIdentity();
        String orderKey = text(request.get("orderId"));
        if (orderKey.isEmpty()) throw new IllegalArgumentException("缺少 orderId");
        AppOperator operator = new AppOperator(identity.employeeId(), identity.salesmanCode(),
                identity.salesmanName(), identity.warehouseName());
        CloseResult result = orderUpdater.close(orderKey, operator);
        if (!result.success()) throw new IllegalArgumentException(result.error());
        Map<String, Object> response = new LinkedHashMap<>(result.toMap());
        response.put("statusText", "已关闭");
        return response;
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }
}
