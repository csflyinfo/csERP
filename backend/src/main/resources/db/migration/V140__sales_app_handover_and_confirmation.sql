-- 管理通 APP 批二：业务员现金交账与受控财务确认。
-- 与司机 TMS 交账完全隔离；差异交账只记录待处理，不允许自动核销。

ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS sales_handover_id VARCHAR(32);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS sales_handover_no VARCHAR(50);
CREATE INDEX IF NOT EXISTS idx_fin_receipt_sales_handover
  ON fin_receipt_bill(sales_handover_no, sales_app_status);

CREATE TABLE IF NOT EXISTS sales_handover (
  handover_id       VARCHAR(32) PRIMARY KEY,
  handover_no       VARCHAR(50) NOT NULL UNIQUE,
  employee_id       VARCHAR(32) NOT NULL,
  salesman_code     VARCHAR(50) NOT NULL,
  salesman_name     VARCHAR(100) NOT NULL,
  warehouse_id      VARCHAR(32) NOT NULL,
  warehouse_name    VARCHAR(100) NOT NULL,
  expected_amount   DECIMAL(18,2) NOT NULL,
  actual_amount     DECIMAL(18,2) NOT NULL,
  difference_amount DECIMAL(18,2) NOT NULL,
  receipt_count     INT NOT NULL,
  status            VARCHAR(30) NOT NULL DEFAULT 'PENDING_CONFIRM',
  remark            VARCHAR(500),
  finance_remark    VARCHAR(500),
  reject_reason     VARCHAR(500),
  submitted_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  confirmed_by      VARCHAR(100),
  confirmed_at      TIMESTAMP,
  created_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_sales_handover_employee
  ON sales_handover(employee_id, warehouse_id, status, submitted_at);
CREATE INDEX IF NOT EXISTS idx_sales_handover_finance
  ON sales_handover(status, submitted_at);

CREATE TABLE IF NOT EXISTS sales_handover_receipt (
  detail_id       VARCHAR(32) PRIMARY KEY,
  handover_id     VARCHAR(32) NOT NULL,
  handover_no     VARCHAR(50) NOT NULL,
  receipt_id      VARCHAR(32) NOT NULL,
  receipt_no      VARCHAR(50) NOT NULL,
  customer_code   VARCHAR(50) NOT NULL,
  customer_name   VARCHAR(200) NOT NULL,
  expected_amount DECIMAL(18,2) NOT NULL,
  sort_order      INT NOT NULL DEFAULT 0,
  created_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT uk_sales_handover_receipt UNIQUE (handover_id, receipt_id)
);
CREATE INDEX IF NOT EXISTS idx_sales_handover_receipt_no
  ON sales_handover_receipt(receipt_no, handover_no);
CREATE INDEX IF NOT EXISTS idx_sales_handover_receipt_handover
  ON sales_handover_receipt(handover_id, sort_order);

CREATE TABLE IF NOT EXISTS sales_handover_history (
  history_id   VARCHAR(32) PRIMARY KEY,
  handover_id  VARCHAR(32) NOT NULL,
  handover_no  VARCHAR(50) NOT NULL,
  action       VARCHAR(30) NOT NULL,
  from_status  VARCHAR(30),
  to_status    VARCHAR(30) NOT NULL,
  operator_id  VARCHAR(32),
  operator_name VARCHAR(100),
  remark       VARCHAR(500),
  created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_sales_handover_history
  ON sales_handover_history(handover_id, created_at);
