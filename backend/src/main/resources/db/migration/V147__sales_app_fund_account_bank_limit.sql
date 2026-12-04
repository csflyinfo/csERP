-- 管理通 APP 屏31「我的收款账户」：资金账户补开户行与单笔限额。
-- 通用账户级字段（非 sales_app 前缀），PC 资金账户配置页后续接入同一字段。
-- 兼容：H2(MODE=MySQL) 与 MySQL 8；只加列不改既有列，幂等可重复执行。
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS bank_name VARCHAR(100);
ALTER TABLE base_fund_account ADD COLUMN IF NOT EXISTS per_single_limit DECIMAL(18,2);
