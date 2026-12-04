-- ============================================
-- V146: 业务员端（SALES_APP）站内消息与设备推送令牌底座
--
-- 背景：
--   · 业务员端此前没有任何消息能力；ERP 的 sys_notification 是只读空壳且无收件人维度，
--     TMS 的 tms_notification/tms_push_token 只有 driver_id 语义，不能承载业务员消息
--   · 因此不改造既有表，另建 SALES_APP 专用的 sales_app_notification（一行一收件人，
--     读写状态天然隔离）与 sales_app_push_token（设备令牌），与 TMS 表完全独立，
--     同员工在两端各有各的消息与令牌，绝不串端
--
-- 内容：
--   1. sales_app_notification 消息表
--   2. sales_app_push_token    设备推送令牌表（唯一约束 device_id，同设备换员工改绑）
--   3. sys_param_runtime       新增 5 个 SALES 推送参数（默认关闭，未配置前不发起真推送）
--
-- 设计说明：
--   · link_type 只存白名单枚举（ORDER/HANDOVER/RECEIPT/RETURN/CUSTOMER_APPLICATION/VISIT），
--     link_id 只存业务主键/单号，服务端不存 URL、不执行 URL；APP 路由由 Flutter 端按白名单决定，
--     未知类型回退展示消息全文
--   · push_status 独立于 is_read：前者是「有没有推到设备」，后者是「人有没有看」
--   · 不建外键：员工可能被停用但历史消息要留存；与既有 TMS 表一致不用 FK
--   · 参数默认 SALES_APP_PUSH_ENABLED=false：业务员端 APP 尚未接入推送 SDK 前，
--     即使误配凭据也不发起真推送，避免给 Flutter 端塞进无法解析的透传
-- ============================================

-- ------------------------------------------------------------
-- 1. 站内消息表
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS sales_app_notification (
  message_id     VARCHAR(32) PRIMARY KEY,
  employee_id    VARCHAR(32) NOT NULL,           -- 收件人 base_employee.employee_id
  notify_type    VARCHAR(30) NOT NULL,           -- ORDER/HANDOVER/RECEIPT/RETURN/CUSTOMER_APPLICATION/VISIT/SYSTEM
  title          VARCHAR(200) NOT NULL,
  content        VARCHAR(1000),
  link_type      VARCHAR(30),                    -- 白名单枚举；仅存类型，不存 URL
  link_id        VARCHAR(64),                    -- 对应业务主键或单号，APP 据此跳详情
  is_read        BOOLEAN NOT NULL DEFAULT FALSE,
  read_at        TIMESTAMP,
  push_status    VARCHAR(20) NOT NULL DEFAULT 'PENDING', -- PENDING(待推)/SENT(已推)/FAILED(推送失败)/SKIPPED(未启用或无令牌)
  push_channel   VARCHAR(20),                    -- INAPP(站内)/GETUI(个推)
  pushed_at      TIMESTAMP,
  push_error     VARCHAR(500),                   -- 失败原因，便于排查真推送接入问题
  create_time    TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  remark         VARCHAR(500)
);
-- 高频查询：本人未读数、消息列表按时间倒序、类型筛选；推送任务扫 PENDING
CREATE INDEX IF NOT EXISTS idx_sn_emp_read_time ON sales_app_notification(employee_id, is_read, create_time);
CREATE INDEX IF NOT EXISTS idx_sn_emp_type      ON sales_app_notification(employee_id, notify_type);
CREATE INDEX IF NOT EXISTS idx_sn_push          ON sales_app_notification(push_status);
CREATE INDEX IF NOT EXISTS idx_sn_time          ON sales_app_notification(create_time);

-- ------------------------------------------------------------
-- 2. 设备推送令牌（真推送预留）
-- ------------------------------------------------------------
-- device_id 是 APP 生成并持久化的设备唯一标识（区别于 device_token 个推 CID）；
-- 唯一约束挂在 device_id 上：同一台设备换员工登录时更新行内 employee_id 完成改绑，
-- 换绑后旧员工的消息不再推给这台设备，绝不串司机/串业务员。
-- device_token 属于设备标识，服务端不回传、不写日志。
CREATE TABLE IF NOT EXISTS sales_app_push_token (
  token_id     VARCHAR(32) PRIMARY KEY,
  employee_id  VARCHAR(32) NOT NULL,             -- 当前绑定员工；同设备换员工即更新本列
  device_id    VARCHAR(64) NOT NULL,             -- APP 生成的设备唯一标识
  platform     VARCHAR(20) NOT NULL DEFAULT 'ANDROID', -- ANDROID/IOS
  device_token VARCHAR(500) NOT NULL,            -- 个推 CID 等
  enabled      BOOLEAN NOT NULL DEFAULT TRUE,    -- 登出/关闭通知时置 FALSE，不删记录
  last_active  TIMESTAMP,
  create_time  TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS uk_sn_push_device ON sales_app_push_token(device_id);
CREATE INDEX IF NOT EXISTS idx_sn_push_emp ON sales_app_push_token(employee_id, enabled);

-- ------------------------------------------------------------
-- 3. 推送系统参数（与 V65 TMS 的参数机制一致）
-- ------------------------------------------------------------
INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0197', 'SALES_APP_PUSH_ENABLED', '业务员端第三方推送开关', 'false', 'false', '业务员端', 'false=只写站内消息由APP轮询拉取；true=同时调用个推。业务员APP接入推送SDK前保持 false')
ON DUPLICATE KEY UPDATE param_name = VALUES(param_name), default_value = VALUES(default_value), remark = VALUES(remark);

INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0198', 'SALES_APP_PUSH_CHANNEL', '业务员端推送通道', 'GETUI', 'GETUI', '业务员端', 'GETUI=个推')
ON DUPLICATE KEY UPDATE param_name = VALUES(param_name), default_value = VALUES(default_value), remark = VALUES(remark);

INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0199', 'SALES_APP_PUSH_GETUI_APP_ID', '业务员端个推AppId', '', '', '业务员端', '业务员端独立的个推应用凭据，与司机端互不混用')
ON DUPLICATE KEY UPDATE param_name = VALUES(param_name), default_value = VALUES(default_value), remark = VALUES(remark);

INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0200', 'SALES_APP_PUSH_GETUI_APP_KEY', '业务员端个推AppKey', '', '', '业务员端', '业务员端独立的个推应用凭据')
ON DUPLICATE KEY UPDATE param_name = VALUES(param_name), default_value = VALUES(default_value), remark = VALUES(remark);

INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0201', 'SALES_APP_PUSH_GETUI_MASTER_SECRET', '业务员端个推MasterSecret', '', '', '业务员端', '业务员端独立的个推应用凭据')
ON DUPLICATE KEY UPDATE param_name = VALUES(param_name), default_value = VALUES(default_value), remark = VALUES(remark);
