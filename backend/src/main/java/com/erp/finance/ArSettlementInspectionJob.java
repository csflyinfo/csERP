package com.erp.finance;

import com.erp.system.schedule.DynamicTaskRegistrar;
import com.erp.system.schedule.SysScheduledTaskService;
import jakarta.annotation.PostConstruct;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;

/**
 * 应收结算锁每日巡检定时任务（docs 管理通APP-业务员端一期产品方案-V2.1.md §5.6）。
 *
 * <p>复用既有通知链：写入 {@code sys_notification}（ERP 消息中心，前端 NotificationPage 已消费），
 * 发现异常按条推送财务，无异常静默；通知写入失败只记日志，不影响巡检结果。
 * 调度由 {@code sys_scheduled_task} 的 cron 控制（默认每日 01:20），可在定时任务页立即执行。
 */
@Component
public class ArSettlementInspectionJob {

    private static final Logger log = LoggerFactory.getLogger(ArSettlementInspectionJob.class);

    public static final String TASK_CODE = "SALES_AR_LOCK_INSPECT";
    public static final String JOB_BEAN = "salesArLockInspectionJob";
    public static final String TRIGGER_AUTO = "AUTO";

    private final JdbcTemplate jdbc;
    private final ArSettlementInspectionService inspection;
    private final DynamicTaskRegistrar registrar;
    private final SysScheduledTaskService scheduleTaskService;

    public ArSettlementInspectionJob(JdbcTemplate jdbc, ArSettlementInspectionService inspection,
                                     DynamicTaskRegistrar registrar,
                                     SysScheduledTaskService scheduleTaskService) {
        this.jdbc = jdbc;
        this.inspection = inspection;
        this.registrar = registrar;
        this.scheduleTaskService = scheduleTaskService;
    }

    @PostConstruct
    public void register() {
        registrar.registerHandler(JOB_BEAN, () -> scheduleTaskService.runTriggered(
                TASK_CODE, TRIGGER_AUTO, null, this::run));
    }

    /** 巡检主体：无异常返回「未发现异常」；有异常逐条推送消息中心。 */
    public String run() {
        Map<String, Object> result = inspection.inspect(Map.of());
        @SuppressWarnings("unchecked")
        List<Map<String, Object>> anomalies = (List<Map<String, Object>>) result.get("records");
        if (anomalies == null || anomalies.isEmpty()) {
            return "应收结算锁巡检完成，未发现异常（扫描结算中应收 "
                    + result.get("scannedSettlingArs") + " 笔、待处理业务员收款 "
                    + result.get("scannedPendingReceipts") + " 笔）";
        }
        int sent = 0;
        for (Map<String, Object> anomaly : anomalies) {
            if (pushNotification(anomaly)) sent++;
        }
        Map<String, Object> summary = (Map<String, Object>) result.get("summary");
        Map<String, Long> byType = (Map<String, Long>) summary.get("byType");
        return "应收结算锁巡检发现异常 " + anomalies.size() + " 条（" + typeCountText(byType)
                + "），已推送财务消息中心 " + sent + " 条";
    }

    private boolean pushNotification(Map<String, Object> anomaly) {
        try {
            String arNo = text(anomaly.get("arNo"));
            String receiptNo = text(anomaly.get("receiptNo"));
            String title = "应收结算锁巡检异常：" + text(anomaly.get("typeText"));
            String content = truncate("类型：" + text(anomaly.get("typeText"))
                    + "；应收单：" + arNo
                    + "；锁主收款单：" + (receiptNo.isEmpty() ? "无" : receiptNo)
                    + "；客户：" + text(anomaly.get("customerName"))
                    + "；业务员：" + text(anomaly.get("salesmanName")) + "（" + text(anomaly.get("salesmanCode")) + "）"
                    + "；仓库：" + text(anomaly.get("warehouseName"))
                    + "；说明：" + text(anomaly.get("description"))
                    + "；建议：" + text(anomaly.get("suggestion")), 1000);
            jdbc.update("INSERT INTO sys_notification(notify_id,title,content,notify_type,module_code,"
                            + "biz_no,is_read,created_at) VALUES(?,?,?,?,?,?,FALSE,CURRENT_TIMESTAMP)",
                    id("NT"), title, content, "SALES_LOCK_INSPECT", ArSettlementInspectionService.MODULE,
                    arNo);
            return true;
        } catch (Exception e) {
            // 通知是巡检的旁路，失败不回滚巡检结果，只记日志
            log.warn("推送结算锁巡检通知失败 anomaly={} err={}", anomaly.get("arNo"), e.getMessage());
            return false;
        }
    }

    private static String typeCountText(Map<String, Long> byType) {
        if (byType == null || byType.isEmpty()) return "明细见消息正文";
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, Long> entry : byType.entrySet()) {
            if (sb.length() > 0) sb.append("；");
            sb.append(ArSettlementInspectionService.typeText(entry.getKey()))
                    .append(" ").append(entry.getValue()).append(" 条");
        }
        return sb.toString();
    }

    private static String text(Object value) {
        return value == null ? "" : String.valueOf(value).trim();
    }

    private static String truncate(String value, int max) {
        return value == null ? "" : value.length() <= max ? value : value.substring(0, max);
    }

    private static String id(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "")
                .substring(0, 32 - prefix.length()).toUpperCase(Locale.ROOT);
    }
}
