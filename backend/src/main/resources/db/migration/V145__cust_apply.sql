-- ============================================
-- V145: 管理通 APP 批三 —— 拓店申请（A2，dlg-custnew + 屏36）
--
-- APP 首页「拓店」提交门店名称/联系人/电话/经营地址（必填）+ 渠道/预估等级/GPS/门店照片；
-- 申请人身份（employee_id/salesman_code）只取 JWT，请求体不可覆盖。
-- 状态机：PENDING → APPROVED（同事务建档 base_customer + 地址 + 回写 created_customer_code）/
--                 REJECTED（驳回原因必填，APP 端持久可见；重提是新申请，apply_no 每次新生成）。
-- 审核时录的默认价格组/信用额度落 audit_* 列，建档时写入正式客户档案。
-- ============================================

CREATE TABLE IF NOT EXISTS cust_apply (
  apply_id                VARCHAR(32) PRIMARY KEY,
  apply_no                VARCHAR(50) NOT NULL UNIQUE,
  customer_name           VARCHAR(100) NOT NULL,
  contact_name            VARCHAR(100) NOT NULL,
  mobile                  VARCHAR(30) NOT NULL,
  province                VARCHAR(50),
  city                    VARCHAR(50),
  district                VARCHAR(50),
  detail_address          VARCHAR(500) NOT NULL,
  channel_type            VARCHAR(50),
  estimated_level         VARCHAR(50),
  longitude               DECIMAL(11,7),
  latitude                DECIMAL(10,7),
  store_photo_url         VARCHAR(500),
  store_photo_object_key  VARCHAR(500),
  applicant_employee_id   VARCHAR(32) NOT NULL,
  applicant_salesman_code VARCHAR(50) NOT NULL,
  applicant_salesman_name VARCHAR(100) NOT NULL,
  status                  VARCHAR(20) NOT NULL DEFAULT 'PENDING',
  reject_reason           VARCHAR(500),
  audit_price_group_code  VARCHAR(50),
  audit_credit_limit      DECIMAL(18,2),
  created_customer_code   VARCHAR(50),
  audited_by              VARCHAR(100),
  audited_at              TIMESTAMP,
  created_at              TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_cust_apply_applicant
  ON cust_apply(applicant_salesman_code, status, created_at);
CREATE INDEX IF NOT EXISTS idx_cust_apply_status ON cust_apply(status, created_at);
