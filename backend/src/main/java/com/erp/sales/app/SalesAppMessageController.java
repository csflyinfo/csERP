package com.erp.sales.app;

import com.erp.common.api.ApiResponse;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * 业务员端站内消息与设备推送令牌（V146）——消费端接口。
 *
 * <p>生产端在 {@link SalesAppNotificationService#notify}，本类只负责读、置已读与令牌管理。
 *
 * <p>APP 接口（全部 POST，与业务员端 ApiService 一致）：
 * <pre>
 *   POST /sales/app/message/page                     分页（filters: unreadOnly?/type?）
 *   POST /sales/app/message/unread-count             未读数（真实 COUNT，未读 0 返回 0）
 *   POST /sales/app/message/read                     单条/批量置已读 {messageId} 或 {messageIds[]}
 *   POST /sales/app/message/read-all                 全部置已读（只限本人）
 *   POST /sales/app/message/detail                   详情（先置已读再返回真实消息）
 *   POST /sales/app/message/push-settings            本人推送偏好（V150）
 *   POST /sales/app/message/push-settings/update     部分保存本人推送偏好
 *   POST /sales/app/message/push-token/register      注册/改绑设备令牌 {deviceId,platform,token}
 *   POST /sales/app/message/push-token/disable       登出禁用 {deviceId}
 * </pre>
 *
 * <p>收件人一律取自 SALES_APP JWT（{@code SalesAppGuardInterceptor} 已保证端隔离），
 * 请求体里任何 receiverId/employeeId 都不被读取；A 不可读/已读 B，read-all 只作用本人。
 *
 * <p>不加 {@code @RequirePerm}：消息中心暂无后台菜单/功能点可授（与
 * {@code SalesAppUploadController} 同例），端隔离由 Guard 拦截器承担，避免新权限码
 * 未被角色授予导致全员 403。
 */
@RestController
@RequestMapping("/sales/app/message")
public class SalesAppMessageController {

    private final SalesAppNotificationService service;

    public SalesAppMessageController(SalesAppNotificationService service) {
        this.service = service;
    }

    /** 消息分页。入参：pageNo/pageSize/filters{unreadOnly?,type?}。 */
    @PostMapping("/page")
    public ApiResponse<Map<String, Object>> page(@RequestBody(required = false) Map<String, Object> body) {
        Map<String, Object> b = body == null ? Map.of() : body;
        int pageNo = intOf(b.get("pageNo"), 1);
        int pageSize = intOf(b.get("pageSize"), 20);
        @SuppressWarnings("unchecked")
        Map<String, Object> filters = b.get("filters") instanceof Map<?, ?> m
                ? (Map<String, Object>) m : Map.of();
        return ApiResponse.ok(service.page(pageNo, pageSize, filters));
    }

    /** 本人未读数。 */
    @PostMapping("/unread-count")
    public ApiResponse<Map<String, Object>> unreadCount() {
        return ApiResponse.ok(Map.of("unreadCount", service.unreadCount()));
    }

    /** 置已读。入参：messageId 或 messageIds[]。只影响本人消息。 */
    @PostMapping("/read")
    public ApiResponse<Map<String, Object>> read(@RequestBody(required = false) Map<String, Object> body) {
        List<String> ids = extractIds(body);
        if (ids.isEmpty()) {
            throw new IllegalArgumentException("缺少消息 ID");
        }
        int updated = service.markRead(ids);
        return ApiResponse.ok(Map.of("updated", updated, "unreadCount", service.unreadCount()));
    }

    /** 全部置已读（只限本人）。 */
    @PostMapping("/read-all")
    public ApiResponse<Map<String, Object>> readAll() {
        int updated = service.markReadAll();
        return ApiResponse.ok(Map.of("updated", updated, "unreadCount", service.unreadCount()));
    }

    /** 详情：点击即读，先置已读再返回真实消息；他人消息返回「不存在」。 */
    @PostMapping("/detail")
    public ApiResponse<Map<String, Object>> detail(@RequestBody Map<String, Object> body) {
        String messageId = body == null ? null : String.valueOf(body.get("messageId"));
        return ApiResponse.ok(service.detail(messageId));
    }

    /** 本人推送偏好；无记录默认全部开启，providerReady 不包含任何公司凭据。 */
    @PostMapping("/push-settings")
    public ApiResponse<Map<String, Object>> pushSettings() {
        return ApiResponse.ok(service.pushSettings());
    }

    /** 部分保存本人总开关/分类开关；身份只取 JWT，不读取请求体员工 ID。 */
    @PostMapping("/push-settings/update")
    public ApiResponse<Map<String, Object>> updatePushSettings(
            @RequestBody(required = false) Map<String, Object> body) {
        return ApiResponse.ok(service.updatePushSettings(body));
    }

    /** 注册/更新设备推送令牌（同设备换员工同事务改绑）。 */
    @PostMapping("/push-token/register")
    public ApiResponse<Map<String, Object>> registerToken(@RequestBody Map<String, Object> body) {
        Map<String, Object> b = body == null ? Map.of() : body;
        return ApiResponse.ok(service.registerToken(
                str(b.get("deviceId")), str(b.get("platform")), str(b.get("token"))));
    }

    /** 登出时禁用本人设备令牌。 */
    @PostMapping("/push-token/disable")
    public ApiResponse<Map<String, Object>> disableToken(@RequestBody Map<String, Object> body) {
        Map<String, Object> b = body == null ? Map.of() : body;
        service.disableToken(str(b.get("deviceId")));
        return ApiResponse.ok(Map.of("disabled", true));
    }

    /** 兼容单条 messageId 与批量 messageIds 两种入参形态。 */
    @SuppressWarnings("unchecked")
    private List<String> extractIds(Map<String, Object> body) {
        List<String> ids = new ArrayList<>();
        if (body == null) return ids;
        String single = str(body.get("messageId"));
        if (!single.isEmpty()) ids.add(single);
        Object arr = body.get("messageIds");
        if (arr instanceof List<?> list) {
            for (Object o : (List<Object>) list) {
                String s = str(o);
                if (!s.isEmpty() && !ids.contains(s)) ids.add(s);
            }
        }
        return ids;
    }

    private static int intOf(Object value, int fallback) {
        if (value == null) return fallback;
        try {
            return Integer.parseInt(String.valueOf(value).trim());
        } catch (NumberFormatException e) {
            return fallback;
        }
    }

    private static String str(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }
}
