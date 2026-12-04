-- ============================================
-- V143: 管理通 APP 批三 —— 客户档案变更申请（屏7/8，方案 §5.3）
--
-- 业务员只能改「门店现场可见」的五类字段：多地址、联系人、电话、定位、门店照片。
-- 服务端重取 before 快照落 before_json，提交载荷落 payload_json，
-- 审核回写后实际快照落 after_json —— PC 审核与 APP 进度展示真实 before/after diff。
-- base_hash 为提交时五类字段的 SHA-256，审核时重算当前值比对，防止旧申请覆盖 PC 新改动。
-- 状态机：PENDING → APPROVED（同事务回写主档+地址+照片）/ REJECTED（原因必填）/ CANCELLED（本人撤回）。
-- 审核期间 base_customer 始终保持 NORMAL 可交易，本迁移不动客户表状态。
-- ============================================

ALTER TABLE base_customer ADD COLUMN IF NOT EXISTS store_photo_url VARCHAR(500);

CREATE TABLE IF NOT EXISTS base_customer_change_apply (
  apply_id                VARCHAR(32) PRIMARY KEY,
  customer_code           VARCHAR(50) NOT NULL,
  applicant_employee_id   VARCHAR(32) NOT NULL,
  applicant_salesman_code VARCHAR(50) NOT NULL,
  applicant_salesman_name VARCHAR(100) NOT NULL,
  status                  VARCHAR(20) NOT NULL DEFAULT 'PENDING',
  payload_json            CLOB,
  before_json             CLOB,
  after_json              CLOB,
  reason                  VARCHAR(500),
  audit_reason            VARCHAR(500),
  base_hash               VARCHAR(64),
  audited_by              VARCHAR(100),
  audited_at              TIMESTAMP,
  cancelled_at            TIMESTAMP,
  created_at              TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_cust_change_apply_applicant
  ON base_customer_change_apply(applicant_salesman_code, status, created_at);
CREATE INDEX IF NOT EXISTS idx_cust_change_apply_customer
  ON base_customer_change_apply(customer_code, status);
