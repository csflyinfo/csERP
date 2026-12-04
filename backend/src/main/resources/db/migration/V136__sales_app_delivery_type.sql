-- PRD-38 M0：配送方式随订单→出库→发货单快照透传。
-- 历史单据保持原有配送行为；自提单由 TMS 派单池查询与创建派单双重排除。
ALTER TABLE sales_receipt ADD COLUMN IF NOT EXISTS salesman VARCHAR(100);
ALTER TABLE sales_order ADD COLUMN IF NOT EXISTS delivery_type VARCHAR(20) NOT NULL DEFAULT 'DELIVERY';
ALTER TABLE sales_outbound ADD COLUMN IF NOT EXISTS delivery_type VARCHAR(20) NOT NULL DEFAULT 'DELIVERY';
ALTER TABLE sales_receipt ADD COLUMN IF NOT EXISTS delivery_type VARCHAR(20) NOT NULL DEFAULT 'DELIVERY';

UPDATE sales_receipt r SET salesman = (
  SELECT o.salesman FROM sales_order o
  WHERE o.order_no = r.source_order_no AND COALESCE(o.salesman, '') <> '')
WHERE COALESCE(r.salesman, '') = ''
  AND EXISTS (SELECT 1 FROM sales_order o
              WHERE o.order_no = r.source_order_no AND COALESCE(o.salesman, '') <> '');
UPDATE sales_receipt r SET salesman = (
  SELECT o.salesman FROM sales_outbound o
  WHERE o.outbound_no = r.source_outbound_no AND COALESCE(o.salesman, '') <> '')
WHERE COALESCE(r.salesman, '') = ''
  AND EXISTS (SELECT 1 FROM sales_outbound o
              WHERE o.outbound_no = r.source_outbound_no AND COALESCE(o.salesman, '') <> '');

CREATE INDEX IF NOT EXISTS idx_sales_receipt_delivery_dispatch
  ON sales_receipt(delivery_type, dispatch_status);
