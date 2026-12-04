-- PRD-38：业务员端订单/收款/交账/退货共用幂等基座。
-- 唯一键不含仓库：同一人员复用 client_request_id 时，即使切仓也不能绕过冲突检测。
CREATE TABLE IF NOT EXISTS sys_idempotency (
  id                VARCHAR(32) PRIMARY KEY,
  app_type          VARCHAR(20) NOT NULL,
  employee_id       VARCHAR(32) NOT NULL,
  biz_type          VARCHAR(50) NOT NULL,
  client_request_id VARCHAR(100) NOT NULL,
  request_hash      VARCHAR(64) NOT NULL,
  status            VARCHAR(20) NOT NULL DEFAULT 'PROCESSING',
  response_body     CLOB,
  created_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  completed_at      TIMESTAMP,
  CONSTRAINT uk_sys_idempotency
    UNIQUE (app_type, employee_id, biz_type, client_request_id)
);
CREATE INDEX IF NOT EXISTS idx_idempotency_created
  ON sys_idempotency(status, created_at);
