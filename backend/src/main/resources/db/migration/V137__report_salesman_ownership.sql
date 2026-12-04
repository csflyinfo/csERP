-- PRD-38 M0：报表与客户账户沿用历史来源业务员编号。
-- 编号优先；仅空编号历史行在全量员工档案中同名恰好一人时补码。
-- 当前客户负责人只是客户维度快照，不得重写历史单据归属。
-- 兼容：H2(MODE=MySQL) 与 MySQL 8；蛇形别名、单引号、限定 JOIN 列。

-- ① 客户账户是当前客户快照，同步姓名与编号（不得据此回写历史业务单据）。
UPDATE fin_customer_account a
SET salesman = (SELECT c.salesman FROM base_customer c WHERE c.customer_code = a.customer_code),
    salesman_code = (SELECT c.salesman_code FROM base_customer c WHERE c.customer_code = a.customer_code)
WHERE EXISTS (SELECT 1 FROM base_customer c WHERE c.customer_code = a.customer_code);

-- ② 销售 DWS 保留人员编号。既有空编号只按唯一姓名补码，重名/缺档保持空归属。
ALTER TABLE rpt_dws_sales_d ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50) DEFAULT '' NOT NULL;
ALTER TABLE rpt_dws_sales_bill_d ADD COLUMN IF NOT EXISTS salesman_code VARCHAR(50) DEFAULT '' NOT NULL;

UPDATE rpt_dws_sales_d d SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = d.salesman)
WHERE COALESCE(d.salesman_code, '') = '' AND COALESCE(d.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = d.salesman) = 1;
UPDATE rpt_dws_sales_bill_d d SET salesman_code = (
  SELECT MIN(e.employee_code) FROM base_employee e WHERE e.employee_name = d.salesman)
WHERE COALESCE(d.salesman_code, '') = '' AND COALESCE(d.salesman, '') <> ''
  AND (SELECT COUNT(1) FROM base_employee e WHERE e.employee_name = d.salesman) = 1;

ALTER TABLE rpt_dws_sales_d DROP PRIMARY KEY;
ALTER TABLE rpt_dws_sales_d ADD CONSTRAINT pk_rpt_dws_sales_d
    PRIMARY KEY (bill_date, customer_code, salesman_code, goods_code, warehouse, biz_type);
CREATE INDEX IF NOT EXISTS idx_rpt_dws_sales_salesman_code
    ON rpt_dws_sales_d(salesman_code, bill_date);
CREATE INDEX IF NOT EXISTS idx_rpt_dws_sales_bill_salesman_code
    ON rpt_dws_sales_bill_d(salesman_code, bill_date);

-- ③ 唯一姓名是历史空编号唯一的自动恢复依据；重名姓名不进入该视图。
CREATE OR REPLACE VIEW v_rpt_unique_employee_name AS
SELECT e.employee_name, MIN(e.employee_code) AS employee_code
FROM base_employee e
WHERE COALESCE(e.employee_name, '') <> ''
GROUP BY e.employee_name
HAVING COUNT(1) = 1;

-- ④ 签收归属：发货快照 → 来源出库 → 来源订单；编号优先，空编号唯一姓名补码。
CREATE OR REPLACE VIEW v_rpt_sales_receipt_owner AS
SELECT x.receipt_no,
       CASE WHEN COALESCE(x.salesman_code, '') <> ''
            THEN COALESCE(ec.employee_name, x.salesman, '')
            ELSE COALESCE(x.salesman, ue.employee_name, '') END AS salesman,
       COALESCE(NULLIF(x.salesman_code, ''), ue.employee_code, '') AS salesman_code
FROM (
  SELECT h.receipt_no,
         COALESCE(NULLIF(h.salesman, ''), NULLIF(ob.salesman, ''),
                  NULLIF(so.salesman, ''), '') AS salesman,
         COALESCE(NULLIF(h.salesman_code, ''), NULLIF(ob.salesman_code, ''),
                  NULLIF(so.salesman_code, ''), '') AS salesman_code
  FROM sales_receipt h
  LEFT JOIN sales_outbound ob ON ob.outbound_no = h.source_outbound_no
  LEFT JOIN sales_order so ON so.order_no = COALESCE(h.source_order_no, ob.source_order)
) x
LEFT JOIN base_employee ec ON ec.employee_code = x.salesman_code
LEFT JOIN v_rpt_unique_employee_name ue ON ue.employee_name = x.salesman;

-- ⑤ 实际退货归属：退货入库 → 退货申请 → 原出库 → 原订单；禁用客户当前负责人。
CREATE OR REPLACE VIEW v_rpt_sales_return_owner AS
SELECT x.inbound_id, x.inbound_no, x.source_apply_no,
       CASE WHEN COALESCE(x.salesman_code, '') <> ''
            THEN COALESCE(ec.employee_name, x.salesman, '')
            ELSE COALESCE(x.salesman, ue.employee_name, '') END AS salesman,
       COALESCE(NULLIF(x.salesman_code, ''), ue.employee_code, '') AS salesman_code
FROM (
  SELECT h.inbound_id, h.inbound_no, h.source_apply_no,
         COALESCE(NULLIF(ra.salesman, ''), NULLIF(ob.salesman, ''),
                  NULLIF(so.salesman, ''), '') AS salesman,
         COALESCE(NULLIF(h.salesman_code, ''), NULLIF(ra.salesman_code, ''),
                  NULLIF(ob.salesman_code, ''), NULLIF(so.salesman_code, ''), '') AS salesman_code
  FROM sales_return_inbound h
  LEFT JOIN sales_return_apply ra ON ra.apply_no = h.source_apply_no
  LEFT JOIN sales_outbound ob ON ob.outbound_no = ra.source_outbound_no
  LEFT JOIN sales_order so ON so.order_no = ob.source_order
) x
LEFT JOIN base_employee ec ON ec.employee_code = x.salesman_code
LEFT JOIN v_rpt_unique_employee_name ue ON ue.employee_name = x.salesman;

-- ⑥ 应收归属：应收自身 → 来源发货 / 退货申请；禁用客户当前负责人。
CREATE OR REPLACE VIEW v_rpt_ar_owner AS
SELECT x.ar_no,
       CASE WHEN COALESCE(x.salesman_code, '') <> ''
            THEN COALESCE(ec.employee_name, x.salesman, '')
            ELSE COALESCE(x.salesman, ue.employee_name, '') END AS salesman,
       COALESCE(NULLIF(x.salesman_code, ''), ue.employee_code, '') AS salesman_code
FROM (
  SELECT a.ar_no,
         COALESCE(NULLIF(a.salesman, ''), NULLIF(sro.salesman, ''),
                  NULLIF(rro.salesman, ''), '') AS salesman,
         COALESCE(NULLIF(a.salesman_code, ''), NULLIF(sro.salesman_code, ''),
                  NULLIF(rro.salesman_code, ''), '') AS salesman_code
  FROM fin_ar a
  LEFT JOIN v_rpt_sales_receipt_owner sro ON sro.receipt_no = a.source_bill
  LEFT JOIN v_rpt_sales_return_owner rro ON rro.source_apply_no = a.source_bill
) x
LEFT JOIN base_employee ec ON ec.employee_code = x.salesman_code
LEFT JOIN v_rpt_unique_employee_name ue ON ue.employee_name = x.salesman;

-- ⑦ 应收 DWD：保留 V118 立账/账龄口径，仅修复历史归属并输出 salesman_code。
CREATE OR REPLACE VIEW v_rpt_ar_bill AS
SELECT a.ar_no,
       a.source_bill,
       a.customer,
       COALESCE(c.customer_code, '') AS customer_code,
       COALESCE(ao.salesman, '') AS salesman,
       COALESCE(ao.salesman_code, '') AS salesman_code,
       COALESCE(c.territory, '') AS territory,
       COALESCE(c.customer_level, '') AS customer_level,
       COALESCE(c.route_line, '') AS route_line,
       COALESCE(c.credit_limit, 0) AS credit_limit,
       a.ar_amount,
       a.received_amount,
       a.unreceived_amount,
       a.due_date,
       a.invoice_status,
       a.reconcile_status,
       a.status,
       a.created_at,
       COALESCE(CAST(sr.sign_time AS DATE),
                CAST(sr.audit_time AS DATE),
                CAST(ra.audit_time AS DATE),
                CAST(a.created_at AS DATE)) AS bill_date,
       CASE WHEN sr.receipt_no IS NOT NULL THEN '销售签收'
            WHEN ra.apply_no IS NOT NULL THEN '销售退货'
            ELSE '其他' END AS bill_source_type
FROM fin_ar a
LEFT JOIN v_rpt_ar_owner ao ON ao.ar_no = a.ar_no
LEFT JOIN base_customer c ON c.customer_name = a.customer
LEFT JOIN sales_receipt sr ON sr.receipt_no = a.source_bill
LEFT JOIN sales_return_apply ra ON ra.apply_no = a.source_bill;

-- ⑧ 销售 DWD：保留 V133 签收/退货与飞单口径，透出编号并统一来源归属。
CREATE OR REPLACE VIEW v_rpt_sales_detail AS
SELECT x.bill_type, x.bill_no, x.bill_date, x.source_bill_no,
       x.customer_code, x.customer_name, x.salesman, x.salesman_code, x.warehouse,
       x.driver, x.territory, x.route_line,
       x.goods_code, x.goods_name, x.order_unit, x.order_qty,
       x.factor AS convert_qty,
       x.order_qty * x.factor AS base_qty,
       CASE WHEN COALESCE(x.large_convert_qty, 0) > 0
            THEN x.order_qty * x.factor / x.large_convert_qty
            ELSE x.order_qty * x.factor END AS package_qty,
       x.large_unit AS large_unit,
       x.amount AS amount,
       CASE WHEN x.order_qty * x.factor = 0 THEN NULL
            ELSE x.amount / (x.order_qty * x.factor) END AS unit_price_base,
       x.cost_raw AS cost_amount,
       CASE WHEN x.order_qty * x.factor = 0 THEN NULL
            ELSE x.cost_raw / (x.order_qty * x.factor) END AS unit_cost_base,
       x.amount - x.cost_raw AS gross_profit,
       CASE WHEN x.amount = 0 THEN NULL
            ELSE (x.amount - x.cost_raw) / x.amount END AS gross_profit_rate,
       x.biz_type AS biz_type
FROM (
  SELECT '销售签收' AS bill_type, h.bill_no AS bill_no, h.bill_date AS bill_date, h.source_bill_no,
         h.customer_code AS customer_code, h.customer_name AS customer_name,
         h.salesman AS salesman, h.salesman_code AS salesman_code, h.header_warehouse AS warehouse,
         h.driver AS driver, h.territory AS territory, h.route_line AS route_line,
         d.goods_code AS goods_code, d.goods_name AS goods_name,
         d.unit_name AS order_unit, d.signed_qty AS order_qty,
         COALESCE(sfm.factor_qty,
                  CASE WHEN d.unit_name = dg.large_unit THEN dg.large_convert_qty END,
                  1) AS factor,
         dg.large_unit AS large_unit, dg.large_convert_qty AS large_convert_qty,
         d.sign_amount AS amount,
         COALESCE((SELECT SUM(od.cost_amount)
                     FROM sales_outbound o
                     JOIN sales_outbound_detail od ON od.outbound_id = o.outbound_id
                    WHERE o.outbound_no = h.source_outbound_no
                      AND od.goods_code = d.goods_code), 0)
         - COALESCE((SELECT SUM(jd.cost_amount)
                       FROM inv_reject_inbound_detail jd
                      WHERE jd.source_detail_id = d.detail_id), 0) AS cost_raw,
         h.biz_type AS biz_type
  FROM (
    SELECT h.receipt_id, h.receipt_no AS bill_no, CAST(h.sign_time AS DATE) AS bill_date,
           h.source_outbound_no AS source_outbound_no,
           h.source_order_no AS source_bill_no,
           COALESCE(h.customer_code, '') AS customer_code,
           h.customer_name AS customer_name, h.warehouse AS header_warehouse,
           h.biz_type AS biz_type,
           COALESCE(own.salesman, '') AS salesman,
           COALESCE(own.salesman_code, '') AS salesman_code,
           COALESCE(NULLIF(h.sign_user, ''),
                    (SELECT de.employee_name FROM tms_dispatch td
                      JOIN base_employee de ON de.employee_id = td.driver_id
                     WHERE td.dispatch_id = h.dispatch_id),
                    h.driver, '') AS driver,
           COALESCE((SELECT o.territory FROM sales_outbound o
                      WHERE o.outbound_no = h.source_outbound_no), '') AS territory,
           COALESCE((SELECT o.route_line FROM sales_outbound o
                      WHERE o.outbound_no = h.source_outbound_no), '') AS route_line
    FROM sales_receipt h
    LEFT JOIN v_rpt_sales_receipt_owner own ON own.receipt_no = h.receipt_no
    WHERE h.status = 'APPROVED'
      AND h.sign_status IN ('已签收', '部分拒收')
      AND h.sign_time IS NOT NULL
  ) h
  JOIN sales_receipt_detail d ON d.receipt_id = h.receipt_id
  LEFT JOIN rpt_dim_unit_factor sfm
         ON sfm.biz_type = 'S' AND sfm.goods_code = d.goods_code AND sfm.unit_name = d.unit_name
  LEFT JOIN rpt_dim_goods dg ON dg.goods_code = d.goods_code
  WHERE d.signed_qty > 0
  UNION ALL
  SELECT '销售退货' AS bill_type, h.bill_no AS bill_no, h.bill_date AS bill_date, h.source_bill_no,
         h.customer_code AS customer_code, h.customer_name AS customer_name,
         h.salesman AS salesman, h.salesman_code AS salesman_code, h.header_warehouse AS warehouse,
         h.driver AS driver, h.territory AS territory, h.route_line AS route_line,
         d.goods_code AS goods_code, d.goods_name AS goods_name,
         d.unit_name AS order_unit, -d.qty AS order_qty,
         COALESCE(sfm.factor_qty,
                  CASE WHEN d.unit_name = dg.large_unit THEN dg.large_convert_qty END,
                  1) AS factor,
         dg.large_unit AS large_unit, dg.large_convert_qty AS large_convert_qty,
         -d.amount AS amount,
         -COALESCE(d.cost_amount, 0) AS cost_raw,
         'NORMAL' AS biz_type
  FROM (
    SELECT h.inbound_id, h.inbound_no AS bill_no, h.bill_date, h.source_apply_no AS source_bill_no,
           COALESCE(h.customer_code, '') AS customer_code, h.customer_name AS customer_name,
           h.warehouse AS header_warehouse,
           COALESCE(own.salesman, '') AS salesman,
           COALESCE(own.salesman_code, '') AS salesman_code,
           COALESCE((SELECT ra.driver_name FROM sales_return_apply ra
                      WHERE ra.apply_no = h.source_apply_no), '') AS driver,
           COALESCE((SELECT o.territory FROM sales_return_apply ra
                      JOIN sales_outbound o ON o.outbound_no = ra.source_outbound_no
                     WHERE ra.apply_no = h.source_apply_no), '') AS territory,
           COALESCE((SELECT o.route_line FROM sales_return_apply ra
                      JOIN sales_outbound o ON o.outbound_no = ra.source_outbound_no
                     WHERE ra.apply_no = h.source_apply_no), '') AS route_line
    FROM sales_return_inbound h
    LEFT JOIN v_rpt_sales_return_owner own ON own.inbound_id = h.inbound_id
    WHERE h.status = 'APPROVED' AND h.stock_updated = TRUE
  ) h
  JOIN sales_return_inbound_detail d ON d.inbound_id = h.inbound_id
  LEFT JOIN rpt_dim_unit_factor sfm
         ON sfm.biz_type = 'S' AND sfm.goods_code = d.goods_code AND sfm.unit_name = d.unit_name
  LEFT JOIN rpt_dim_goods dg ON dg.goods_code = d.goods_code
) x;
