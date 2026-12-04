-- ============================================
-- V144: 管理通 APP 批三 —— 拜访轻记录（A3 / §5.8，屏25/26/27/33/34/35）
--
-- 一期只做四件事：计划（今天去哪几家）、签到、离店、结果（订单/收款/退货/沟通）。
-- 无围栏、无轨迹、无异常清单、无主管复核 —— 本迁移不建任何围栏/异常表。
-- 计划状态机：PENDING 待拜访 → VISITING 拜访中 → COMPLETED 已完成（无 SKIPPED）。
-- planned_at 存 "HH:mm" 计划时刻（可空），供后台「计划时刻已超 2 小时未签到」逾期判定。
-- visit_record.results 存结果类型（ORDER/RECEIPT/RETURN/COMMUNICATION，可多选）；
-- visit_result_ref 存显式单据关联（order_no/receipt_no/apply_no 数组），服务端校验
-- 同客户/本人/单据真实性，禁止按同客户时间窗猜测；无关联时统计返回 0 并注明无关联。
-- valid_visit：有签到 + 有离店 + 至少一项结果 = 1；仅打卡（未完成）恒为 0 不计有效。
-- ============================================

CREATE TABLE IF NOT EXISTS sales_visit_plan (
  plan_id       VARCHAR(32) PRIMARY KEY,
  salesman_code VARCHAR(50) NOT NULL,
  salesman_name VARCHAR(100),
  plan_date     DATE NOT NULL,
  source        VARCHAR(10) NOT NULL DEFAULT 'SELF',   -- SELF 业务员自建 / ADMIN 后台代建
  remark        VARCHAR(500),
  created_by    VARCHAR(100),
  created_at    TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at    TIMESTAMP,
  CONSTRAINT uk_sales_visit_plan UNIQUE (salesman_code, plan_date)
);
CREATE INDEX IF NOT EXISTS idx_visit_plan_date ON sales_visit_plan(plan_date, source);

CREATE TABLE IF NOT EXISTS sales_visit_plan_item (
  item_id         VARCHAR(32) PRIMARY KEY,
  plan_id         VARCHAR(32) NOT NULL,
  customer_code   VARCHAR(50) NOT NULL,
  customer_name   VARCHAR(200),
  seq             INT NOT NULL DEFAULT 0,
  planned_at      VARCHAR(8),             -- "HH:mm" 计划时刻，可空
  status          VARCHAR(20) NOT NULL DEFAULT 'PENDING', -- PENDING/VISITING/COMPLETED
  visit_record_id VARCHAR(32),
  source          VARCHAR(10) NOT NULL DEFAULT 'SELF',
  remark          VARCHAR(500),
  created_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at      TIMESTAMP,
  CONSTRAINT uk_visit_plan_item UNIQUE (plan_id, customer_code)
);
CREATE INDEX IF NOT EXISTS idx_visit_item_customer ON sales_visit_plan_item(customer_code, status);

CREATE TABLE IF NOT EXISTS sales_visit_record (
  record_id              VARCHAR(32) PRIMARY KEY,
  customer_code          VARCHAR(50) NOT NULL,
  customer_name          VARCHAR(200),
  employee_id            VARCHAR(32) NOT NULL,
  salesman_code          VARCHAR(50) NOT NULL,
  plan_id                VARCHAR(32),
  plan_item_id           VARCHAR(32),
  checkin_time           TIMESTAMP,
  checkin_longitude      DECIMAL(11,7),
  checkin_latitude       DECIMAL(10,7),
  checkin_accuracy       DECIMAL(10,2),
  checkin_reference_time VARCHAR(40),
  leave_time             TIMESTAMP,
  status                 VARCHAR(20) NOT NULL DEFAULT 'VISITING', -- VISITING 拜访中 / COMPLETED 已完成
  results                VARCHAR(100),
  communication          VARCHAR(2000),
  visit_result_ref       CLOB,
  valid_visit            TINYINT(1) NOT NULL DEFAULT 0,
  created_at             TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_visit_record_owner ON sales_visit_record(salesman_code, checkin_time);
CREATE INDEX IF NOT EXISTS idx_visit_record_customer ON sales_visit_record(customer_code, checkin_time);

CREATE TABLE IF NOT EXISTS sales_visit_photo (
  photo_id      VARCHAR(32) PRIMARY KEY,
  record_id     VARCHAR(32) NOT NULL,
  customer_code VARCHAR(50),
  photo_url     VARCHAR(500) NOT NULL,
  object_key    VARCHAR(500) NOT NULL,
  photo_type    VARCHAR(20) NOT NULL DEFAULT 'SCENE',  -- CHECKIN 签到门头照 / SCENE 现场照
  created_at    TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_visit_photo_record ON sales_visit_photo(record_id);

-- 系统参数：拜访门店照片是否必拍（默认 false 非必拍；true=完成拜访前必须至少上传一张）
INSERT INTO sys_param_runtime (param_id, param_key, param_name, param_value, default_value, param_group, remark)
VALUES ('P0192', 'SALES_APP_VISIT_PHOTO_REQUIRED', '拜访门店照片必拍',
        'false', 'false', '销售拜访',
        '拜访完成（离店）时门店照片是否必拍；false=选拍，true=必拍')
