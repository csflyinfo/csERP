-- 管理通 APP 批二：业务员收款登记后的应收结算锁。
-- 独立列，禁止把 SETTLING 塞入 fin_ar.status（该列由未收金额派生回写）。
ALTER TABLE fin_ar ADD COLUMN IF NOT EXISTS settle_status VARCHAR(20) DEFAULT 'NORMAL';
ALTER TABLE fin_ar ADD COLUMN IF NOT EXISTS settling_receipt_no VARCHAR(50);

UPDATE fin_ar SET settle_status='NORMAL' WHERE settle_status IS NULL OR settle_status='';

CREATE INDEX IF NOT EXISTS idx_fin_ar_settle_status ON fin_ar(settle_status);
CREATE INDEX IF NOT EXISTS idx_fin_ar_settling_receipt ON fin_ar(settling_receipt_no);
