-- 管理通 APP 批二：收款账户配置、真实登记快照与按应收分配。
-- 登记仅生成待处理收款单并锁定应收；财务确认前不得写资金流水、审核或核销。

-- 资金账户的 APP 收款配置。默认不开放，必须由后台显式启用并绑定业务员。
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_enabled BOOLEAN DEFAULT FALSE;
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_payment_method VARCHAR(20);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_sort_order INT DEFAULT 100;
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_qr_url VARCHAR(500);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_qr_object_key VARCHAR(500);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_account_name VARCHAR(100);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_account_no VARCHAR(100);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_instruction VARCHAR(500);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS sales_app_proof_required BOOLEAN DEFAULT FALSE;

-- 业务员与资金账户独立绑定，不复用司机账户或司机交账单。
CREATE TABLE IF NOT EXISTS sales_app_employee_fund_account (
  binding_id      VARCHAR(32) PRIMARY KEY,
  employee_id     VARCHAR(32) NOT NULL,
  fund_account_id VARCHAR(32) NOT NULL,
  status          VARCHAR(20) NOT NULL DEFAULT 'NORMAL',
  created_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT uk_sales_app_employee_fund UNIQUE (employee_id, fund_account_id)
);
CREATE INDEX IF NOT EXISTS idx_sales_app_fund_employee
  ON sales_app_employee_fund_account(employee_id, status);

-- SALES_APP 状态独立于 fin_receipt_bill.status；后者仍由审核状态机维护。
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS sales_app_status VARCHAR(30);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS payment_method VARCHAR(20);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS fund_account_id VARCHAR(32);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS fund_account_code VARCHAR(50);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS account_name_snapshot VARCHAR(100);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS account_no_snapshot VARCHAR(100);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS qr_url_snapshot VARCHAR(500);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS qr_object_key_snapshot VARCHAR(500);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS payment_instruction_snapshot VARCHAR(500);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS proof_required_snapshot BOOLEAN DEFAULT FALSE;
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS warehouse_id VARCHAR(32);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS warehouse_name VARCHAR(100);
CREATE INDEX IF NOT EXISTS idx_fin_receipt_sales_app
  ON fin_receipt_bill(business_source, salesman_code, sales_app_status, create_time);

-- 多笔应收可以各自部分收款；确认时必须按本快照严格定向核销，不走 FIFO。
CREATE TABLE IF NOT EXISTS sales_receipt_ar_allocation (
  allocation_id       VARCHAR(32) PRIMARY KEY,
  receipt_id          VARCHAR(32) NOT NULL,
  receipt_no          VARCHAR(50) NOT NULL,
  ar_id               VARCHAR(32) NOT NULL,
  ar_no               VARCHAR(50) NOT NULL,
  source_bill         VARCHAR(50),
  allocated_amount    DECIMAL(18,2) NOT NULL,
  unreceived_snapshot DECIMAL(18,2) NOT NULL,
  sort_order          INT NOT NULL DEFAULT 0,
  created_at          TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT uk_sales_receipt_ar UNIQUE (receipt_no, ar_no)
);
CREATE INDEX IF NOT EXISTS idx_sales_receipt_ar_receipt
  ON sales_receipt_ar_allocation(receipt_id, sort_order);
CREATE INDEX IF NOT EXISTS idx_sales_receipt_ar_no
  ON sales_receipt_ar_allocation(ar_no);

-- 只保存上传接口产生的对象元数据，不保存 base64，也不把二维码当成到账证明。
CREATE TABLE IF NOT EXISTS fin_receipt_attachment (
  attachment_id VARCHAR(32) PRIMARY KEY,
  receipt_id    VARCHAR(32) NOT NULL,
  receipt_no    VARCHAR(50) NOT NULL,
  file_url      VARCHAR(500) NOT NULL,
  object_key    VARCHAR(500) NOT NULL,
  sort_order    INT NOT NULL DEFAULT 0,
  created_at    TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT uk_fin_receipt_attachment UNIQUE (receipt_no, object_key)
);
CREATE INDEX IF NOT EXISTS idx_fin_receipt_attachment_receipt
  ON fin_receipt_attachment(receipt_id, sort_order);
