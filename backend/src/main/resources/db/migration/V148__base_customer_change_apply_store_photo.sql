-- ============================================
-- V148: 批三补漏 —— 档案变更申请头表补 store_photo_url 列
--
-- V143 只给 base_customer 加了门店照片列，base_customer_change_apply 漏了；
-- 设计文档（V2.1 §5.3 / 迁移表 V143 条目）要求头表持有该列。
-- 照片内容仍随 payload_json 落库，本列用于与文档对齐与后续审核展示。
-- 老库顺延执行（ADD COLUMN IF NOT EXISTS），全新库在 V143 后追加，均幂等。
-- ============================================

ALTER TABLE base_customer_change_apply ADD COLUMN IF NOT EXISTS store_photo_url VARCHAR(500);
