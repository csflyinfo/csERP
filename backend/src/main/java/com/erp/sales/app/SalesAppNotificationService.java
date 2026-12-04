package com.erp.sales.app;

import com.erp.common.security.CurrentUser;
import com.erp.tms.service.GetuiPushClient;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/**
 * 业务员端（SALES_APP）消息服务。
 *
 * <p>消息底座（V146）：站内消息表 {@code sales_app_notification} + 设备令牌表
 * {@code sales_app_push_token} 与 TMS 完全独立，同员工在两端的消息与令牌互不串读。
 *
 * <p><b>生产端公共 API</b>：{@link #notify}（立即发送，事务内调用会加入调用方事务——
 * 回滚则消息一并消失、但推送可能已提前发出）与 {@link #notifyAfterCommit}（业务事件
 * 推荐入口：事务内注册 afterCommit 回调，提交后才落库+推送；无事务时立即发送）。
 * 发送绝不抛异常（契约校验除外），推送失败绝不回滚站内消息或主业务。
 *
 * <p><b>消费端</b>：分页/未读/已读/详情/令牌注册禁用全部从 {@link CurrentUser}
 * SALES_APP JWT 取 employeeId，请求体里任何 receiverId 都不被接受；A 永远读不到、
 * 标不掉 B 的消息。
 *
 * <p><b>深链安全</b>：linkType 只接受固定枚举（{@link #LINK_TYPES}），linkId 只存
 * 业务主键/单号；服务端不存 URL、不执行 URL。目标详情权限仍由各业务详情接口复核。
 *
 * <p>设备令牌（device_token）属设备标识：不回传列表、不写日志（仅打码后记日志）。
 */
@Service
public class SalesAppNotificationService {

    private static final Logger log = LoggerFactory.getLogger(SalesAppNotificationService.class);

    private static final ObjectMapper MAPPER = new ObjectMapper();

    /** 消息类型白名单（业务事件 + 系统）。 */
    public static final Set<String> MESSAGE_TYPES = Set.of(
            "ORDER", "HANDOVER", "RECEIPT", "RETURN", "CUSTOMER_APPLICATION", "VISIT", "SYSTEM");

    private static final List<String> PREFERENCE_TYPES = List.of(
            "ORDER", "HANDOVER", "RECEIPT", "RETURN", "CUSTOMER_APPLICATION", "VISIT", "SYSTEM");

    private static final Map<String, String> PREFERENCE_COLUMNS = Map.of(
            "ORDER", "order_enabled",
            "HANDOVER", "handover_enabled",
            "RECEIPT", "receipt_enabled",
            "RETURN", "return_enabled",
            "CUSTOMER_APPLICATION", "customer_application_enabled",
            "VISIT", "visit_enabled",
            "SYSTEM", "system_enabled");

    /** 深链白名单：APP 端只按这组类型路由详情页，未知类型回退展示消息全文。 */
    public static final Set<String> LINK_TYPES = Set.of(
            "ORDER", "HANDOVER", "RECEIPT", "RETURN", "CUSTOMER_APPLICATION", "CUSTOMER_CHANGE", "VISIT");

    /** 推送渠道：与参数 SALES_APP_PUSH_CHANNEL、APP 上报平台三方一致。 */
    public static final String CHANNEL_GETUI = "GETUI";
    public static final String CHANNEL_INAPP = "INAPP";

    /** 设备平台白名单（大小写不敏感，入参转大写校验）。 */
    public static final Set<String> PLATFORMS = Set.of("ANDROID", "IOS");

    /** 个推 CID 形如纯字母数字；APNs token 为 base64 字符。 */
    private static final String TOKEN_CHARSET = "[A-Za-z0-9_\\-+=/.:]+";
    private static final String DEVICE_ID_CHARSET = "[A-Za-z0-9_\\-.:]+";
    private static final int TOKEN_MAX = 500;
    private static final int DEVICE_ID_MAX = 64;

    private static final String LIST_COLUMNS = """
            message_id, employee_id, notify_type, title, content,
            link_type, link_id, is_read, read_at,
            push_status, push_channel, pushed_at, push_error, create_time, remark
            """;

    private final JdbcTemplate jdbc;
    private final GetuiPushClient getuiPushClient;

    public SalesAppNotificationService(JdbcTemplate jdbc, GetuiPushClient getuiPushClient) {
        this.jdbc = jdbc;
        this.getuiPushClient = getuiPushClient;
    }

    // ========================================================================
    // 生产端公共 API（供主线程后续接真实业务事件）
    // ========================================================================

    /**
     * 给业务员发站内消息并尽力推送（立即执行）。
     *
     * <p>业务事件接入示例：订单审核通过 → notify(employeeId, "ORDER", "订单审核通过",
     * "订单 SO-001 已审核通过", "ORDER", orderId)；交账驳回 → type "HANDOVER"。
     *
     * <p><b>事务语义</b>：本方法在被 @Transactional 的调用方内执行时，消息 INSERT 会
     * 加入调用方事务（回滚则消息一并消失），但推送在事务内就已发出——可能出现「推送
     * 已发、消息随回滚消失」。需要「提交才通知、回滚不通知」的业务事件请改用
     * {@link #notifyAfterCommit}；本方法适用于无事务/事务外调用（如定时任务、催办）。
     *
     * @param employeeId 收件人 base_employee.employee_id，为空则静默跳过（正常业务情形）
     * @param type       消息类型，见 {@link #MESSAGE_TYPES}；非法值抛 {@link IllegalArgumentException}
     * @param title      标题（必填）
     * @param content    正文，可为 null
     * @param linkType   深链类型，见 {@link #LINK_TYPES}；null/空 = 无深链；
     *                   非白名单值抛 {@link IllegalArgumentException}
     * @param linkId     业务主键/单号，可为 null（linkType 非空时建议给）
     * @return 站内消息 ID；落库/推送全程失败时返回 null（调用方无需处理）
     */
    public String notify(String employeeId, String type, String title, String content,
                         String linkType, String linkId) {
        // 校验是编程/业务契约问题，直接抛给调用方；落库与推送失败才吞掉
        String t = validateType(type);
        String lt = validateLinkType(linkType);
        String receiver = trimToNull(employeeId);
        if (receiver == null) return null;
        if (trimToNull(title) == null) {
            throw new IllegalArgumentException("消息标题不能为空");
        }

        try {
            String messageId = "SN" + UUID.randomUUID().toString().replace("-", "")
                    .substring(0, 12).toUpperCase(Locale.ROOT);
            jdbc.update("""
                    INSERT INTO sales_app_notification
                      (message_id, employee_id, notify_type, title, content,
                       link_type, link_id, is_read, push_status, push_channel, create_time)
                    VALUES (?,?,?,?,?, ?,?, FALSE, 'PENDING', 'INAPP', CURRENT_TIMESTAMP)
                    """,
                    messageId, receiver, t, title, content, lt, linkId);
            // 站内消息已落库，APP 轮询即可拿到；真推送是额外增强，失败绝不回滚消息
            tryPush(messageId, receiver, t, title, content, lt, linkId);
            return messageId;
        } catch (Exception e) {
            log.warn("发送业务员消息失败 employeeId={} type={} err={}",
                    receiver, t, e.getMessage());
            return null;
        }
    }

    /** 无深链的简化重载（SYSTEM 类通知）。 */
    public String notify(String employeeId, String type, String title, String content) {
        return notify(employeeId, type, title, content, null, null);
    }

    /**
     * 业务事件推荐入口：<b>提交后才通知</b>。
     *
     * <p>在事务内调用时注册 {@link TransactionSynchronization#afterCommit()}，主事务
     * 提交成功后才落站内消息并推送——主业务回滚不会留下消息，也绝不会出现「推送已发、
     * 消息却随事务消失」的提前推送。通知/推送自身失败只影响本消息，绝不影响主业务
     * （afterCommit 回调在提交后执行，且内部吞掉一切异常）。
     *
     * <p>事务外调用（无同步上下文）与 {@link #notify} 完全一致，立即落库并尽力推送。
     *
     * @return 事务外调用返回站内消息 ID；事务内调用返回 {@code null}（ID 提交后才产生，
     *         调用方无需等待）
     */
    public String notifyAfterCommit(String employeeId, String type, String title, String content,
                                    String linkType, String linkId) {
        // 契约校验即时生效：编程错误（非法类型/空标题）在业务事务内暴露，而不是提交后才炸
        String t = validateType(type);
        validateLinkType(linkType);
        String receiver = trimToNull(employeeId);
        if (receiver == null) return null;
        if (trimToNull(title) == null) {
            throw new IllegalArgumentException("消息标题不能为空");
        }
        if (TransactionSynchronizationManager.isSynchronizationActive()) {
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override
                public void afterCommit() {
                    try {
                        // Object.notify() 是 final，匿名内部类里裸调 6 参 notify 会被解析成
                        // Object.notify() 而编译失败，必须用外层实例限定名
                        SalesAppNotificationService.this.notify(employeeId, type, title, content, linkType, linkId);
                    } catch (Exception e) {
                        // 主事务已提交，异常只会惊扰提交线程；记录后按失败处理
                        log.warn("提交后发送业务员消息失败 employeeId={} type={} err={}",
                                receiver, t, e.getMessage());
                    }
                }
            });
            return null;
        }
        return notify(employeeId, type, title, content, linkType, linkId);
    }

    // ========================================================================
    // 消费端：身份一律取 SALES_APP JWT，绝不接受请求体 receiverId
    // ========================================================================

    /** 当前 SALES_APP 登录员工 ID；非业务员端令牌抛业务异常。 */
    public String currentEmployeeId() {
        CurrentUser.Principal p = CurrentUser.get();
        if (p == null || !p.isSalesApp()) {
            throw new IllegalArgumentException("请使用业务员端重新登录");
        }
        String employeeId = trimToNull(p.employeeId());
        if (employeeId == null) {
            throw new IllegalArgumentException("登录身份缺少人员档案，请重新登录");
        }
        return employeeId;
    }

    /**
     * 本人消息分页。filters 支持 unreadOnly（只看未读）、type（消息类型精确过滤）。
     *
     * <p>total 为筛选后的真实条数；unreadCount 为本人<b>全部</b>未读数（角标口径，
     * 不随分页筛选变化）。
     */
    public Map<String, Object> page(int pageNo, int pageSize, Map<String, Object> filters) {
        String employeeId = currentEmployeeId();
        Map<String, Object> f = filters == null ? Map.of() : filters;
        boolean unreadOnly = Boolean.parseBoolean(String.valueOf(f.get("unreadOnly")));
        String type = trimToNull(String.valueOf(f.getOrDefault("type", "")));
        if (type != null) type = validateType(type); // 返回规范大写值，保证筛选命中

        StringBuilder where = new StringBuilder(" WHERE employee_id = ?");
        List<Object> args = new ArrayList<>();
        args.add(employeeId);
        if (unreadOnly) {
            where.append(" AND is_read = FALSE");
        }
        if (type != null) {
            where.append(" AND notify_type = ?");
            args.add(type);
        }

        Integer total = jdbc.queryForObject(
                "SELECT COUNT(*) FROM sales_app_notification" + where, Integer.class, args.toArray());
        long totalValue = total == null ? 0 : total;

        int no = Math.max(pageNo, 1);
        int size = pageSize < 1 ? 20 : Math.min(pageSize, 200);
        // 未读优先置顶，其次按时间倒序
        List<Map<String, Object>> rows = queryCamel(jdbc,
                "SELECT " + LIST_COLUMNS + " FROM sales_app_notification" + where
                        + " ORDER BY is_read ASC, create_time DESC LIMIT ? OFFSET ?",
                appendArgs(args, size, (no - 1) * size));

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("records", rows);
        out.put("total", totalValue);
        out.put("unreadCount", unreadCount(employeeId));
        out.put("pageNo", no);
        out.put("pageSize", size);
        return out;
    }

    /** 本人未读数（真实 COUNT，未读 0 就返回 0）。 */
    public long unreadCount() {
        return unreadCount(currentEmployeeId());
    }

    /**
     * 置已读。ids 为 null/空 = 全部未读。WHERE 带 employee_id：只传 messageId 就能改的话，
     * 构造一次请求即可把别人的消息标掉。已读的不重复覆盖 read_at，保留首次阅读时间。
     *
     * @return 实际更新的行数（重复已读 = 0，幂等）
     */
    public int markRead(List<String> ids) {
        String employeeId = currentEmployeeId();
        StringBuilder sql = new StringBuilder("""
                UPDATE sales_app_notification
                   SET is_read = TRUE, read_at = CURRENT_TIMESTAMP
                 WHERE employee_id = ? AND is_read = FALSE
                """);
        List<Object> args = new ArrayList<>();
        args.add(employeeId);
        if (ids != null && !ids.isEmpty()) {
            sql.append(" AND message_id IN (")
               .append(String.join(",", ids.stream().map(x -> "?").toList()))
               .append(")");
            args.addAll(ids);
        }
        return jdbc.update(sql.toString(), args.toArray());
    }

    /** 本人全部置已读。 */
    public int markReadAll() {
        return markRead(null);
    }

    /**
     * 详情：先置已读（点击即读），再返回真实消息。只查本人行——
     * 别人的消息返回「不存在」，不伪造目标存在（链接目标详情权限由业务详情接口复核）。
     */
    public Map<String, Object> detail(String messageId) {
        String employeeId = currentEmployeeId();
        if (trimToNull(messageId) == null) {
            throw new IllegalArgumentException("缺少消息 ID");
        }
        jdbc.update("""
                UPDATE sales_app_notification SET is_read = TRUE, read_at = CURRENT_TIMESTAMP
                 WHERE message_id = ? AND employee_id = ? AND is_read = FALSE
                """, messageId, employeeId);
        List<Map<String, Object>> rows = queryCamel(jdbc,
                "SELECT " + LIST_COLUMNS + " FROM sales_app_notification WHERE message_id = ? AND employee_id = ?",
                messageId, employeeId);
        if (rows.isEmpty()) {
            throw new IllegalArgumentException("消息不存在");
        }
        return rows.get(0);
    }

    // ========================================================================
    // 本人推送偏好（V150）：只过滤设备推送，站内消息始终写入
    // ========================================================================

    /** 查询本人偏好；从未保存时默认全部开启，不为只读操作创建记录。 */
    public Map<String, Object> pushSettings() {
        return pushSettings(currentEmployeeId());
    }

    /**
     * 部分更新本人偏好。身份只取 SALES_APP JWT；请求体 employeeId 等未知字段不参与更新。
     * pushEnabled 与 typeSettings 的值必须是 JSON 布尔值，拒绝用字符串/数字猜测意图。
     */
    public Map<String, Object> updatePushSettings(Map<String, Object> body) {
        String employeeId = currentEmployeeId();
        Map<String, Object> input = body == null ? Map.of() : body;
        Map<String, Boolean> updates = new LinkedHashMap<>();
        if (input.containsKey("pushEnabled")) {
            updates.put("push_enabled", strictBoolean(input.get("pushEnabled"), "接收消息推送"));
        }
        if (input.containsKey("typeSettings")) {
            if (!(input.get("typeSettings") instanceof Map<?, ?> rawTypes)) {
                throw new IllegalArgumentException("消息分类设置格式不正确");
            }
            for (Map.Entry<?, ?> entry : rawTypes.entrySet()) {
                String type = String.valueOf(entry.getKey()).trim().toUpperCase(Locale.ROOT);
                String column = PREFERENCE_COLUMNS.get(type);
                if (column == null) {
                    throw new IllegalArgumentException("不支持的消息类型：" + entry.getKey());
                }
                updates.put(column, strictBoolean(entry.getValue(), "消息分类开关"));
            }
        }
        if (updates.isEmpty()) {
            throw new IllegalArgumentException("没有可保存的推送设置");
        }

        StringBuilder columns = new StringBuilder("employee_id, update_time");
        StringBuilder values = new StringBuilder("?, CURRENT_TIMESTAMP");
        StringBuilder assignments = new StringBuilder("update_time = CURRENT_TIMESTAMP");
        List<Object> args = new ArrayList<>();
        args.add(employeeId);
        for (Map.Entry<String, Boolean> update : updates.entrySet()) {
            columns.append(", ").append(update.getKey());
            values.append(", ?");
            assignments.append(", ").append(update.getKey()).append(" = VALUES(")
                    .append(update.getKey()).append(")");
            args.add(update.getValue());
        }
        String sql = "INSERT INTO sales_app_push_preference (" + columns + ") VALUES (" + values + ") "
                + "ON DUPLICATE KEY UPDATE " + assignments;
        jdbc.update(sql, args.toArray());
        return pushSettings(employeeId);
    }

    private Map<String, Object> pushSettings(String employeeId) {
        List<Map<String, Object>> rows = queryCamel(jdbc, """
                SELECT push_enabled, order_enabled, handover_enabled, receipt_enabled,
                       return_enabled, customer_application_enabled, visit_enabled, system_enabled
                  FROM sales_app_push_preference WHERE employee_id = ?
                """, employeeId);
        Map<String, Object> row = rows.isEmpty() ? Map.of() : rows.get(0);
        Map<String, Object> types = new LinkedHashMap<>();
        for (String type : PREFERENCE_TYPES) {
            types.put(type, booleanValue(row.get(preferenceKey(type)), true));
        }
        PushConfig cfg = loadPushConfig();
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("pushEnabled", booleanValue(row.get("pushEnabled"), true));
        out.put("typeSettings", types);
        // 只暴露“已配置可用”布尔值，绝不下发公司推送凭据；也不等同于本机已有令牌。
        out.put("providerReady", cfg.enabled() && cfg.credential().complete());
        return out;
    }

    private static String preferenceKey(String type) {
        String column = PREFERENCE_COLUMNS.get(type);
        StringBuilder key = new StringBuilder();
        boolean upper = false;
        for (char c : column.toCharArray()) {
            if (c == '_') {
                upper = true;
            } else {
                key.append(upper ? Character.toUpperCase(c) : c);
                upper = false;
            }
        }
        return key.toString();
    }

    private static Boolean strictBoolean(Object value, String label) {
        if (!(value instanceof Boolean enabled)) {
            throw new IllegalArgumentException(label + "必须是布尔值");
        }
        return enabled;
    }

    private static boolean booleanValue(Object value, boolean fallback) {
        if (value == null) return fallback;
        if (value instanceof Boolean b) return b;
        if (value instanceof Number n) return n.intValue() != 0;
        return "true".equalsIgnoreCase(String.valueOf(value)) || "1".equals(String.valueOf(value));
    }

    /** 旧 V146 专项库没有偏好表时保持原行为；真实 V150 库按本人设置过滤。 */
    private boolean personalPushAllowed(String employeeId, String type) {
        try {
            List<Map<String, Object>> rows = queryCamel(jdbc, """
                    SELECT push_enabled, order_enabled, handover_enabled, receipt_enabled,
                           return_enabled, customer_application_enabled, visit_enabled, system_enabled
                      FROM sales_app_push_preference WHERE employee_id = ?
                    """, employeeId);
            if (rows.isEmpty()) return true;
            Map<String, Object> row = rows.get(0);
            return booleanValue(row.get("pushEnabled"), true)
                    && booleanValue(row.get(preferenceKey(type)), true);
        } catch (Exception e) {
            log.warn("读取本人推送偏好失败，按默认开启处理 employeeId={} type={} err={}",
                    employeeId, type, e.getMessage());
            return true;
        }
    }

    // ========================================================================
    // 设备推送令牌
    // ========================================================================

    /**
     * 注册/更新设备推送令牌。同一 device_id 重复注册走更新（换账号同事务改绑
     * employee_id），一个设备永远只有一行，绝不串司机/串业务员。
     * 平台与长度均按白名单校验。
     *
     * @return {tokenId, pushEnabled}
     */
    @Transactional
    public Map<String, Object> registerToken(String deviceId, String platform, String token) {
        String employeeId = currentEmployeeId();
        String devId = trimToNull(deviceId);
        if (devId == null || devId.length() > DEVICE_ID_MAX || !devId.matches(DEVICE_ID_CHARSET)) {
            throw new IllegalArgumentException("设备标识不合法");
        }
        String p = trimToNull(platform);
        if (p != null && !PLATFORMS.contains(p.toUpperCase(Locale.ROOT))) {
            throw new IllegalArgumentException("不支持的设备平台：" + p);
        }
        String tok = trimToNull(token);
        if (tok == null || tok.length() < 8 || tok.length() > TOKEN_MAX || !tok.matches(TOKEN_CHARSET)) {
            throw new IllegalArgumentException("设备令牌不合法");
        }
        String platformValue = p == null ? "ANDROID" : p.toUpperCase(Locale.ROOT);

        List<String> existing = jdbc.queryForList(
                "SELECT token_id FROM sales_app_push_token WHERE device_id = ?", String.class, devId);

        String tokenId;
        if (existing.isEmpty()) {
            tokenId = newTokenId();
            jdbc.update("""
                    INSERT INTO sales_app_push_token
                      (token_id, employee_id, device_id, platform, device_token,
                       enabled, last_active, create_time)
                    VALUES (?,?,?,?,?, TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
                    """, tokenId, employeeId, devId, platformValue, tok);
        } else {
            tokenId = existing.get(0);
            // 同设备换员工改绑：新员工的令牌覆盖旧员工，旧员工的消息不再推这台设备
            jdbc.update("""
                    UPDATE sales_app_push_token
                       SET employee_id = ?, platform = ?, device_token = ?,
                           enabled = TRUE, last_active = CURRENT_TIMESTAMP
                     WHERE token_id = ?
                    """, employeeId, platformValue, tok, tokenId);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("tokenId", tokenId);
        out.put("pushEnabled", pushEnabled());
        return out;
    }

    /**
     * 登出时禁用本员工设备令牌（置 enabled=FALSE，不删记录）。
     * 仅允许操作属于当前员工自己的设备；设备属于别人时拒绝。
     */
    public void disableToken(String deviceId) {
        String employeeId = currentEmployeeId();
        String devId = trimToNull(deviceId);
        if (devId == null || devId.length() > DEVICE_ID_MAX || !devId.matches(DEVICE_ID_CHARSET)) {
            throw new IllegalArgumentException("设备标识不合法");
        }
        int n = jdbc.update("""
                UPDATE sales_app_push_token
                   SET enabled = FALSE, last_active = CURRENT_TIMESTAMP
                 WHERE device_id = ? AND employee_id = ?
                """, devId, employeeId);
        if (n > 0) return;
        List<Map<String, Object>> rows = queryCamel(jdbc,
                "SELECT employee_id, enabled FROM sales_app_push_token WHERE device_id = ?", devId);
        if (rows.isEmpty()) {
            throw new IllegalArgumentException("设备未注册");
        }
        String owner = String.valueOf(rows.get(0).get("employeeId"));
        if (!employeeId.equals(owner)) {
            throw new IllegalArgumentException("设备已绑定其他账号，拒绝操作");
        }
        // 本人设备已是禁用态：幂等返回
    }

    // ========================================================================
    // 内部实现
    // ========================================================================

    private long unreadCount(String employeeId) {
        Integer n = jdbc.queryForObject("""
                SELECT COUNT(*) FROM sales_app_notification
                 WHERE employee_id = ? AND is_read = FALSE
                """, Integer.class, employeeId);
        return n == null ? 0 : n;
    }

    private static String validateType(String type) {
        String t = trimToNull(type);
        if (t == null) throw new IllegalArgumentException("消息类型不能为空");
        String upper = t.toUpperCase(Locale.ROOT);
        if (!MESSAGE_TYPES.contains(upper)) {
            throw new IllegalArgumentException("不支持的消息类型：" + t);
        }
        return upper;
    }

    private static String validateLinkType(String linkType) {
        String lt = trimToNull(linkType);
        if (lt == null) return null;
        String upper = lt.toUpperCase(Locale.ROOT);
        if (!LINK_TYPES.contains(upper)) {
            throw new IllegalArgumentException("不支持的消息跳转类型：" + lt);
        }
        return upper;
    }

    /**
     * 尽力推送。整个流程对调用方无副作用：参数未启用/凭据缺失/无令牌 → SKIPPED，
     * 推送失败 → FAILED，绝不抛异常、绝不回滚站内消息。
     */
    private void tryPush(String messageId, String employeeId, String type, String title,
                         String content, String linkType, String linkId) {
        try {
            PushConfig cfg = loadPushConfig();
            if (!cfg.enabled()) {
                markPush(messageId, "SKIPPED", CHANNEL_INAPP, "推送未启用");
                return;
            }
            if (!personalPushAllowed(employeeId, type)) {
                markPush(messageId, "SKIPPED", CHANNEL_INAPP, "本人已关闭全部或此类推送");
                return;
            }
            if (!cfg.credential().complete()) {
                markPush(messageId, "SKIPPED", CHANNEL_INAPP, "推送凭据未配置");
                return;
            }
            List<String> tokens = jdbc.queryForList("""
                    SELECT device_token FROM sales_app_push_token
                     WHERE employee_id = ? AND enabled = TRUE
                    """, String.class, employeeId);
            if (tokens.isEmpty()) {
                markPush(messageId, "SKIPPED", CHANNEL_INAPP, "无可用设备令牌");
                return;
            }
            String payload = buildPushPayload(messageId, type, title, content, linkType, linkId);
            if (payload.isEmpty()) {
                markPush(messageId, "FAILED", cfg.channel(), "构造推送载荷失败");
                return;
            }
            int ok = getuiPushClient.pushTransmissionBatch(cfg.credential(), tokens, payload);
            if (ok <= 0) {
                markPush(messageId, "FAILED", cfg.channel(), "全部设备推送失败");
            } else if (ok < tokens.size()) {
                // 一台成功即算送达：另一台可能是已卸载的旧设备
                markPush(messageId, "SENT", cfg.channel(),
                        "部分设备失败 " + ok + "/" + tokens.size());
            } else {
                markPush(messageId, "SENT", cfg.channel(), null);
            }
        } catch (Exception e) {
            // 关键：吞掉异常，推送失败绝不影响站内消息与主业务
            markPush(messageId, "FAILED", null, String.valueOf(e.getMessage()));
            log.warn("业务员消息推送失败 messageId={} err={}", messageId, e.getMessage());
        }
    }

    /**
     * 构造透传 JSON。字段名是业务员端 APP（Flutter）后续接入推送 SDK 时的契约，
     * 接入前保持 SALES_APP_PUSH_ENABLED=false，不向客户端发无法解析的透传。
     */
    private String buildPushPayload(String messageId, String type, String title,
                                    String content, String linkType, String linkId) {
        String shortContent = trimToNull(content);
        if (shortContent != null && shortContent.length() > 300) {
            shortContent = shortContent.substring(0, 300) + "...";
        }
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("messageId", trimToNull(messageId));
        m.put("notifyType", type);
        m.put("title", trimToNull(title));
        m.put("content", shortContent);
        m.put("linkType", trimToNull(linkType));
        m.put("linkId", trimToNull(linkId));
        try {
            return MAPPER.writeValueAsString(m);
        } catch (Exception e) {
            log.warn("构造推送载荷失败 messageId={} err={}", messageId, e.getMessage());
            return "";
        }
    }

    /** 更新推送状态。此处失败仅记日志——消息本体已落库，状态字段不准不影响收信。 */
    private void markPush(String messageId, String status, String channel, String error) {
        try {
            jdbc.update("""
                    UPDATE sales_app_notification
                       SET push_status = ?, push_channel = ?, push_error = ?, pushed_at = CURRENT_TIMESTAMP
                     WHERE message_id = ?
                    """, status, channel, error, messageId);
        } catch (Exception e) {
            log.warn("更新推送状态失败 messageId={} err={}", messageId, e.getMessage());
        }
    }

    private boolean pushEnabled() {
        try {
            List<Map<String, Object>> rows = queryCamel(jdbc, """
                    SELECT COALESCE(param_value, default_value) AS param_value
                      FROM sys_param_runtime WHERE param_key = 'SALES_APP_PUSH_ENABLED'
                    """);
            return !rows.isEmpty() && "true".equalsIgnoreCase(String.valueOf(rows.get(0).get("paramValue")));
        } catch (Exception e) {
            return false;
        }
    }

    private record PushConfig(boolean enabled, String channel, GetuiPushClient.Credential credential) {}

    private PushConfig loadPushConfig() {
        Map<String, String> kv = new LinkedHashMap<>();
        try {
            queryCamel(jdbc, """
                    SELECT param_key, COALESCE(param_value, default_value) AS param_value
                      FROM sys_param_runtime
                     WHERE param_key IN ('SALES_APP_PUSH_ENABLED','SALES_APP_PUSH_CHANNEL',
                                         'SALES_APP_PUSH_GETUI_APP_ID','SALES_APP_PUSH_GETUI_APP_KEY',
                                         'SALES_APP_PUSH_GETUI_MASTER_SECRET')
                    """).forEach(r -> kv.put(String.valueOf(r.get("paramKey")),
                    String.valueOf(r.get("paramValue"))));
        } catch (Exception ignore) {
            // 参数表缺失时用内置默认值，不阻断发消息
        }
        boolean enabled = "true".equalsIgnoreCase(kv.getOrDefault("SALES_APP_PUSH_ENABLED", "false"));
        String channel = trimToNull(kv.get("SALES_APP_PUSH_CHANNEL"));
        GetuiPushClient.Credential cred = new GetuiPushClient.Credential(
                kv.getOrDefault("SALES_APP_PUSH_GETUI_APP_ID", ""),
                kv.getOrDefault("SALES_APP_PUSH_GETUI_APP_KEY", ""),
                kv.getOrDefault("SALES_APP_PUSH_GETUI_MASTER_SECRET", ""));
        return new PushConfig(enabled,
                channel == null ? CHANNEL_GETUI : channel, cred);
    }

    private String newTokenId() {
        return "PT" + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 12).toUpperCase(Locale.ROOT);
    }

    private static String trimToNull(String value) {
        if (value == null) return null;
        String trimmed = value.trim();
        return trimmed.isEmpty() ? null : trimmed;
    }

    /** 下划线列名转驼峰（H2 返回大写 key、MySQL 原样，统一转驼峰再出 JSON）。 */
    static List<Map<String, Object>> queryCamel(JdbcTemplate jdbc, String sql, Object... args) {
        List<Map<String, Object>> rows = jdbc.queryForList(sql, args);
        List<Map<String, Object>> out = new ArrayList<>(rows.size());
        for (Map<String, Object> row : rows) out.add(camelize(row));
        return out;
    }

    private static Map<String, Object> camelize(Map<String, Object> row) {
        Map<String, Object> out = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            out.put(camelizeKey(e.getKey()), e.getValue());
        }
        return out;
    }

    private static String camelizeKey(String key) {
        String lower = key.toLowerCase(Locale.ROOT);
        StringBuilder sb = new StringBuilder();
        boolean upper = false;
        for (char c : lower.toCharArray()) {
            if (c == '_') {
                upper = true;
            } else {
                sb.append(upper ? Character.toUpperCase(c) : c);
                upper = false;
            }
        }
        return sb.toString();
    }

    private static Object[] appendArgs(List<Object> args, Object... more) {
        List<Object> all = new ArrayList<>(args);
        all.addAll(List.of(more));
        return all.toArray();
    }
}
