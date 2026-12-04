package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import com.erp.common.api.PageRequest;
import com.erp.common.api.PageResult;
import com.erp.common.security.RequirePerm;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;
import java.util.Map;

/** 业务员移动选品，不开放无客户归属校验的通用商品价格与库存接口。 */
@RestController
@RequestMapping("/sales/app/goods")
public class SalesAppGoodsController {

    private final SalesAppGoodsService goodsService;

    public SalesAppGoodsController(SalesAppGoodsService goodsService) {
        this.goodsService = goodsService;
    }

    @RequirePerm(value = "sales_app.order.view", name = "查看")
    @PostMapping("/page")
    public ApiResponse<PageResult<Map<String, Object>>> page(@RequestBody PageRequest request) {
        return ApiResponse.ok(goodsService.page(request));
    }

    @RequirePerm(value = "sales_app.order.view", name = "查看")
    @PostMapping("/filters")
    public ApiResponse<Map<String, Object>> filters(@RequestBody Map<String, Object> request) {
        return ApiResponse.ok(goodsService.filters(text(request.get("customerCode"))));
    }

    @RequirePerm(value = "sales_app.order.view", name = "查看")
    @PostMapping("/recent-prices")
    public ApiResponse<List<Map<String, Object>>> recentPrices(@RequestBody Map<String, Object> request) {
        Integer unitLevel = request.get("unitLevel") instanceof Number number
                ? number.intValue() : parseLevel(request.get("unitLevel"));
        return ApiResponse.ok(goodsService.recentPrices(
                text(request.get("customerCode")), text(request.get("goodsCode")), unitLevel));
    }

    private static Integer parseLevel(Object value) {
        if (value == null || String.valueOf(value).isBlank()) return 1;
        try {
            return Integer.valueOf(String.valueOf(value));
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException("单位级别不正确");
        }
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }
}
