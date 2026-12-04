package com.erp.sales.app;

import com.erp.sales.SalesOrderCreateService;
import com.erp.sales.app.SalesAppContext.SalesIdentity;
import org.springframework.stereotype.Service;

import java.time.LocalDate;
import java.time.format.DateTimeParseException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** 业务员真实开单：请求体只提供业务选择，不信任人员、仓库、商品快照、价格或金额。 */
@Service
public class SalesAppOrderService {

    private final SalesAppContext context;
    private final SalesAppCustomerService customers;
    private final SalesAppOrderDetailNormalizer normalizer;
    private final SalesOrderCreateService orderCreator;

    public SalesAppOrderService(SalesAppContext context, SalesAppCustomerService customers,
                                SalesAppOrderDetailNormalizer normalizer,
                                SalesOrderCreateService orderCreator) {
        this.context = context;
        this.customers = customers;
        this.normalizer = normalizer;
        this.orderCreator = orderCreator;
    }

    public Map<String, Object> create(Map<String, Object> request) {
        SalesIdentity identity = context.requireIdentity();
        String customerCode = text(request.get("customerCode"));
        if (customerCode.isEmpty()) throw new IllegalArgumentException("客户不能为空");
        Map<String, Object> customer = customers.requireOwnedCustomer(customerCode);
        List<Map<String, Object>> normalizedDetails = normalizer.normalize(customerCode, request.get("details"));

        Map<String, Object> command = new LinkedHashMap<>();
        command.put("customerCode", customerCode);
        command.put("customerName", customer.get("customerName"));
        command.put("salesman", identity.salesmanName());
        command.put("warehouseId", identity.warehouseName());
        command.put("billDate", LocalDate.now().toString());
        command.put("expectedDeliveryDate", expectedDeliveryDate(request.get("expectedDeliveryDate")));
        command.put("deliveryType", text(request.get("deliveryType"), "DELIVERY"));
        command.put("priceGroupCode", normalizedDetails.stream()
                .map(d -> text(d.get("priceGroupCode"))).filter(s -> !s.isEmpty()).findFirst().orElse(""));
        String remark = text(request.get("remark"));
        if (remark.length() > 500) throw new IllegalArgumentException("备注长度不能超过 500 字");
        command.put("remark", remark);
        command.put("details", normalizedDetails);
        // 授权凭据仅传入当次授权校验；不会进入标准化明细、订单字段或幂等响应。
        if (request.get("approverAccount") != null) command.put("approverAccount", request.get("approverAccount"));
        if (request.get("approverPassword") != null) command.put("approverPassword", request.get("approverPassword"));

        SalesOrderCreateService.CreateResult result = orderCreator.createForApp(command, identity.salesmanCode());
        if (!result.success()) throw new IllegalArgumentException(result.error());
        Map<String, Object> response = new LinkedHashMap<>(result.toMap());
        response.put("status", "PENDING");
        response.put("statusText", "待审核");
        response.put("customerCode", customerCode);
        response.put("customerName", customer.get("customerName"));
        response.put("warehouse", identity.warehouseName());
        response.put("deliveryType", command.get("deliveryType"));
        return response;
    }

    private static String expectedDeliveryDate(Object raw) {
        String value = text(raw);
        if (value.isEmpty()) return null;
        try {
            return LocalDate.parse(value).toString();
        } catch (DateTimeParseException ex) {
            throw new IllegalArgumentException("期望交货日期格式不正确");
        }
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static String text(Object value, String fallback) {
        String text = text(value);
        return text.isEmpty() ? fallback : text;
    }
}
