-- V150: 业务员端本人消息推送偏好
-- 只控制设备推送，不控制 sales_app_notification 站内消息；无记录时默认全部开启。
CREATE TABLE IF NOT EXISTS sales_app_push_preference (
  employee_id                VARCHAR(32) PRIMARY KEY,
  push_enabled               BOOLEAN NOT NULL DEFAULT TRUE,
  order_enabled              BOOLEAN NOT NULL DEFAULT TRUE,
  handover_enabled           BOOLEAN NOT NULL DEFAULT TRUE,
  receipt_enabled            BOOLEAN NOT NULL DEFAULT TRUE,
  return_enabled             BOOLEAN NOT NULL DEFAULT TRUE,
  customer_application_enabled BOOLEAN NOT NULL DEFAULT TRUE,
  visit_enabled              BOOLEAN NOT NULL DEFAULT TRUE,
  system_enabled             BOOLEAN NOT NULL DEFAULT TRUE,
  create_time                TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  update_time                TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 不建员工外键：停用员工的历史偏好可保留；员工身份由 SALES_APP JWT 决定。
