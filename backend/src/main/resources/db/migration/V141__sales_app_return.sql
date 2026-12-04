-- ============================================
-- V141: 管理通 APP 批二 —— 业务员端销售退货
--
-- 背景：
--   业务员端按单退货（BY_BILL）/ 按品退货（BY_GOODS）复用 sales_return_apply 全链
--   （申请 → 确认 → 推送仓库 → WMS 实收 → 实际入库 → 负向应收），但需要：
--     · 表头可筛选退货来源方式（source_type，与行级 return_mode 保持同值）
--     · 异常标记：按品退货超期/超量/无历史出库只标异常留待后台审核，不直接拒绝
--     · 可信多单位快照：unit_level / convert_qty / base_qty 随申请行落库，
--       保证入库、库存、金额全链用同一换算口径
--     · 行级原因与改价原因（price_adjust_reason / line_reason）
--     · 创建人 employee_id（APP 写接口只认 JWT 身份，头像/个人中心按人追溯）
--     · 撤回痕迹（cancel_time / cancel_user，PENDING 撤回后详情时间线可查）
--
-- 兼容性：全部 ADD COLUMN IF NOT EXISTS + 幂等 INSERT，H2(MODE=MySQL) 与 MySQL 均可执行；
-- 不动既有列；历史 PC 单据 source_type 按明细行 return_mode 回填（无明细行一律 BY_BILL）。
-- ============================================

-- ------------------------------------------------------------
-- 1. 销售退货单表头
-- ------------------------------------------------------------
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS source_type VARCHAR(20) DEFAULT 'BY_BILL';
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS exception_flag VARCHAR(20);
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS exception_reason VARCHAR(500);
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS creator_employee_id VARCHAR(32);
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS cancel_time TIMESTAMP;
ALTER TABLE sales_return_apply ADD COLUMN IF NOT EXISTS cancel_user VARCHAR(100);

CREATE INDEX IF NOT EXISTS idx_sales_return_apply_source_type ON sales_return_apply(source_type);
CREATE INDEX IF NOT EXISTS idx_sales_return_apply_exception ON sales_return_apply(exception_flag);

-- 历史单据回填：表头来源方式 = 明细行 return_mode 的并集（任一按品则整体按品）
UPDATE sales_return_apply a
   SET source_type = CASE WHEN EXISTS (
           SELECT 1 FROM sales_return_apply_detail d
            WHERE d.apply_id = a.apply_id AND d.return_mode = 'BY_GOODS'
       ) THEN 'BY_GOODS' ELSE 'BY_BILL' END
 WHERE a.source_type IS NULL;

-- ------------------------------------------------------------
-- 2. 销售退货单明细：多单位快照 + 行原因
-- ------------------------------------------------------------
ALTER TABLE sales_return_apply_detail ADD COLUMN IF NOT EXISTS unit_level INT DEFAULT 1;
ALTER TABLE sales_return_apply_detail ADD COLUMN IF NOT EXISTS convert_qty DECIMAL(18,6) DEFAULT 1;
ALTER TABLE sales_return_apply_detail ADD COLUMN IF NOT EXISTS base_qty DECIMAL(18,4) DEFAULT 0;
ALTER TABLE sales_return_apply_detail ADD COLUMN IF NOT EXISTS line_reason VARCHAR(200);
ALTER TABLE sales_return_apply_detail ADD COLUMN IF NOT EXISTS price_adjust_reason VARCHAR(200);

-- 历史明细回填基本单位数量：qty（业务单位）× convert_qty（默认 1）
UPDATE sales_return_apply_detail
   SET base_qty = qty * convert_qty
 WHERE base_qty = 0 AND COALESCE(qty, 0) > 0;

-- ------------------------------------------------------------
-- 3. 系统参数：业务员退货期限（天）
-- ------------------------------------------------------------
INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0191', 'SALES_RETURN_APP_WINDOW_DAYS', '业务员退货期限(天)',
        '30', '30', '销售退货',
        '业务员端可退发货单的期限（按发货单日期往前数 N 天，含当天）；超期单在列表可见但不可退，按品退货超期仅标记异常待后台审核')
ON DUPLICATE KEY UPDATE param_name = VALUES(param_name), default_value = VALUES(default_value), remark = VALUES(remark);
