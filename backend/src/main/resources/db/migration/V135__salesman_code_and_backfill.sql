-- PRD-38 M0：复用 base_employee.employee_code 作为业务员编号。
-- 历史名称只在全量人员档案（含离职）中唯一匹配时回填；重名/缺档进入人工核对表，绝不猜测。
ALTER TABLE base_customer ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE sales_order ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE sales_outbound ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE sales_receipt ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS salesman VARCHAR(100);
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE sales_return_inbound ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE fin_ar ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS salesman VARCHAR(100);
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE fin_customer_account ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);
ALTER TABLE inv_reject_inbound ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50);

CREATE INDEX IF NOT EXISTS idx_customer_salesman_code ON base_customer(salesman_code);
CREATE INDEX IF NOT EXISTS idx_sales_order_salesman_code ON sales_order(salesman_code, bill_date);
CREATE INDEX IF NOT EXISTS idx_sales_outbound_salesman_code ON sales_outbound(salesman_code, bill_date);
CREATE INDEX IF NOT EXISTS idx_sales_receipt_salesman_code ON sales_receipt(salesman_code, receipt_date);
CREATE INDEX IF NOT EXISTS idx_return_apply_salesman_code ON sales_return_apply(salesman_code, bill_date);
CREATE INDEX IF NOT EXISTS idx_sales_return_inbound_salesman_code ON sales_return_inbound(salesman_code, bill_date);
CREATE INDEX IF NOT EXISTS idx_fin_ar_salesman_code ON fin_ar(salesman_code);
CREATE INDEX IF NOT EXISTS idx_fin_receipt_salesman_code ON fin_receipt_bill(salesman_code, created_at);

CREATE TABLE IF NOT EXISTS sales_ownership_backfill_exception (
  exception_id   VARCHAR(32) PRIMARY KEY,
  table_name     VARCHAR(64) NOT NULL,
  record_key     VARCHAR(100) NOT NULL,
  record_no      VARCHAR(100),
  salesman_name  VARCHAR(100),
  reason         VARCHAR(30) NOT NULL,
  status         VARCHAR(20) NOT NULL DEFAULT 'OPEN',
  resolved_by    VARCHAR(100),
  resolved_at    TIMESTAMP,
  remark         VARCHAR(500),
  created_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT uk_sales_ownership_exception UNIQUE (table_name, record_key)
);
CREATE INDEX IF NOT EXISTS idx_sales_ownership_exception_status
  ON sales_ownership_backfill_exception(status, table_name);

-- 一、带业务员姓名快照的主表：仅唯一匹配回填。
UPDATE base_customer c SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = c.salesman)
WHERE COALESCE(c.salesman_code, '') = '' AND COALESCE(c.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = c.salesman) = 1;
UPDATE sales_order o SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = o.salesman)
WHERE COALESCE(o.salesman_code, '') = '' AND COALESCE(o.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = o.salesman) = 1;
UPDATE sales_outbound o SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = o.salesman)
WHERE COALESCE(o.salesman_code, '') = '' AND COALESCE(o.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = o.salesman) = 1;
UPDATE fin_ar a SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = a.salesman)
WHERE COALESCE(a.salesman_code, '') = '' AND COALESCE(a.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = a.salesman) = 1;
UPDATE fin_customer_account a SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = a.salesman)
WHERE COALESCE(a.salesman_code, '') = '' AND COALESCE(a.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = a.salesman) = 1;
UPDATE inv_reject_inbound r SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = r.salesman)
WHERE COALESCE(r.salesman_code, '') = '' AND COALESCE(r.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = r.salesman) = 1;

-- 二、下游单据沿确定来源透传；没有确定来源时保持空值，不按客户当前归属倒猜历史。
UPDATE sales_receipt r SET salesman_code = (
  SELECT o.salesman_code FROM sales_order o
  WHERE o.order_no = r.source_order_no AND COALESCE(o.salesman_code, '') <> '')
WHERE COALESCE(r.salesman_code, '') = ''
  AND EXISTS (SELECT 1 FROM sales_order o
              WHERE o.order_no = r.source_order_no AND COALESCE(o.salesman_code, '') <> '');
UPDATE sales_receipt r SET salesman_code = (
  SELECT o.salesman_code FROM sales_outbound o
  WHERE o.outbound_no = r.source_outbound_no AND COALESCE(o.salesman_code, '') <> '')
WHERE COALESCE(r.salesman_code, '') = ''
  AND EXISTS (SELECT 1 FROM sales_outbound o
              WHERE o.outbound_no = r.source_outbound_no AND COALESCE(o.salesman_code, '') <> '');
UPDATE sales_return_apply a SET salesman_code = (
  SELECT o.salesman_code FROM sales_outbound o
  WHERE o.outbound_no = a.source_outbound_no AND COALESCE(o.salesman_code, '') <> '')
WHERE COALESCE(a.salesman_code, '') = ''
  AND EXISTS (SELECT 1 FROM sales_outbound o
              WHERE o.outbound_no = a.source_outbound_no AND COALESCE(o.salesman_code, '') <> '');
UPDATE sales_return_apply a SET salesman = (
  SELECT o.salesman FROM sales_outbound o
  WHERE o.outbound_no = a.source_outbound_no AND COALESCE(o.salesman, '') <> '')
WHERE COALESCE(a.salesman, '') = ''
  AND EXISTS (SELECT 1 FROM sales_outbound o
              WHERE o.outbound_no = a.source_outbound_no AND COALESCE(o.salesman, '') <> '');
UPDATE sales_return_inbound i SET salesman_code = (
  SELECT a.salesman_code FROM sales_return_apply a
  WHERE a.apply_no = i.source_apply_no AND COALESCE(a.salesman_code, '') <> '')
WHERE COALESCE(i.salesman_code, '') = ''
  AND EXISTS (SELECT 1 FROM sales_return_apply a
              WHERE a.apply_no = i.source_apply_no AND COALESCE(a.salesman_code, '') <> '');
UPDATE fin_ar a SET salesman_code = (
  SELECT r.salesman_code FROM sales_receipt r
  WHERE r.receipt_no = a.source_bill AND COALESCE(r.salesman_code, '') <> '')
WHERE COALESCE(a.salesman_code, '') = ''
  AND EXISTS (SELECT 1 FROM sales_receipt r
              WHERE r.receipt_no = a.source_bill AND COALESCE(r.salesman_code, '') <> '');
UPDATE fin_receipt_bill b SET salesman_code = (
  SELECT a.salesman_code FROM fin_ar a
  WHERE a.ar_no = b.source_ar_no AND COALESCE(a.salesman_code, '') <> '')
WHERE COALESCE(b.salesman_code, '') = ''
  AND EXISTS (SELECT 1 FROM fin_ar a
              WHERE a.ar_no = b.source_ar_no AND COALESCE(a.salesman_code, '') <> '');
UPDATE fin_receipt_bill b SET salesman = (
  SELECT a.salesman FROM fin_ar a
  WHERE a.ar_no = b.source_ar_no AND COALESCE(a.salesman, '') <> '')
WHERE COALESCE(b.salesman, '') = ''
  AND EXISTS (SELECT 1 FROM fin_ar a
              WHERE a.ar_no = b.source_ar_no AND COALESCE(a.salesman, '') <> '');

-- 三、仍有姓名的未回填记录进入 OPEN 清单。空业务员是历史未分配，不伪造异常人员。
INSERT INTO sales_ownership_backfill_exception
  (exception_id, table_name, record_key, record_no, salesman_name, reason)
SELECT REPLACE(UUID(), '-', ''), 'base_customer', c.customer_code, c.customer_code, c.salesman,
       CASE WHEN (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = c.salesman) > 1
            THEN 'AMBIGUOUS_NAME' ELSE 'NO_MATCH' END
FROM base_customer c
WHERE COALESCE(c.salesman_code, '') = '' AND COALESCE(c.salesman, '') <> ''
  AND NOT EXISTS (SELECT 1 FROM sales_ownership_backfill_exception x
                  WHERE x.table_name = 'base_customer' AND x.record_key = c.customer_code);
INSERT INTO sales_ownership_backfill_exception
  (exception_id, table_name, record_key, record_no, salesman_name, reason)
SELECT REPLACE(UUID(), '-', ''), 'sales_order', o.order_id, o.order_no, o.salesman,
       CASE WHEN (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = o.salesman) > 1
            THEN 'AMBIGUOUS_NAME' ELSE 'NO_MATCH' END
FROM sales_order o
WHERE COALESCE(o.salesman_code, '') = '' AND COALESCE(o.salesman, '') <> ''
  AND NOT EXISTS (SELECT 1 FROM sales_ownership_backfill_exception x
                  WHERE x.table_name = 'sales_order' AND x.record_key = o.order_id);
INSERT INTO sales_ownership_backfill_exception
  (exception_id, table_name, record_key, record_no, salesman_name, reason)
SELECT REPLACE(UUID(), '-', ''), 'sales_outbound', o.outbound_id, o.outbound_no, o.salesman,
       CASE WHEN (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = o.salesman) > 1
            THEN 'AMBIGUOUS_NAME' ELSE 'NO_MATCH' END
FROM sales_outbound o
WHERE COALESCE(o.salesman_code, '') = '' AND COALESCE(o.salesman, '') <> ''
  AND NOT EXISTS (SELECT 1 FROM sales_ownership_backfill_exception x
                  WHERE x.table_name = 'sales_outbound' AND x.record_key = o.outbound_id);
INSERT INTO sales_ownership_backfill_exception
  (exception_id, table_name, record_key, record_no, salesman_name, reason)
SELECT REPLACE(UUID(), '-', ''), 'fin_ar', a.ar_id, a.ar_no, a.salesman,
       CASE WHEN (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = a.salesman) > 1
            THEN 'AMBIGUOUS_NAME' ELSE 'NO_MATCH' END
FROM fin_ar a
WHERE COALESCE(a.salesman_code, '') = '' AND COALESCE(a.salesman, '') <> ''
  AND NOT EXISTS (SELECT 1 FROM sales_ownership_backfill_exception x
                  WHERE x.table_name = 'fin_ar' AND x.record_key = a.ar_id);
