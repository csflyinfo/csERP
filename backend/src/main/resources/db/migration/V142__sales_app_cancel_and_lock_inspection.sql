-- 管理通 APP 批二收尾：收款撤销原因、应收结算锁强制解锁审计与每日巡检任务。
-- 撤销/作废与解锁同事务逻辑在代码中；本迁移只补列与审计表，不改任何既有结构。

-- 撤销原因：APP/PC 撤销业务员端收款单时回写，列表/详情可追溯。
ALTER TABLE fin_receipt_bill ADD COLUMN IF NOT EXISTS cancel_reason VARCHAR(500);

-- 强制解锁审计：逐笔记录解锁前后快照、原因与操作人；绝不静默修改锁主。
CREATE TABLE IF NOT EXISTS sales_ar_lock_unlock_audit (
  audit_id                   VARCHAR(32) PRIMARY KEY,
  ar_no                      VARCHAR(50) NOT NULL,
  receipt_no                 VARCHAR(50),
  before_settle_status       VARCHAR(20),
  before_settling_receipt_no VARCHAR(50),
  after_settle_status        VARCHAR(20),
  after_settling_receipt_no  VARCHAR(50),
  reason                     VARCHAR(500) NOT NULL,
  operator_id                VARCHAR(32),
  operator_name              VARCHAR(100),
  created_at                 TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_sales_ar_unlock_audit
  ON sales_ar_lock_unlock_audit(ar_no, created_at);

-- 每日应收结算锁巡检：代码注册 handler（白名单），数据库只管 cron/启停。
MERGE INTO sys_scheduled_task (task_code, task_name, handler_bean, cron_expr, enabled, remark)
KEY(task_code) VALUES
('SALES_AR_LOCK_INSPECT','应收结算锁每日巡检','salesArLockInspectionJob','0 20 1 * * ?','Y',
 '每日凌晨巡检应收结算锁与业务员端待处理收款一致性（双向），发现异常推送财务消息中心；可随时在定时任务页立即执行');
