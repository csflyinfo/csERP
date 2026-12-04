# 业务员移动端 APP 产品方案（V1.3）

> 版本：V1.3（决策定稿）｜ 日期：2026-10-30 ｜ 状态：待开发排期
> 定位：基于 ERP 后台现有能力，为快消/商贸经销商行业打造业务员外勤移动办公 APP
>
> **修订记录**
> - **V1.3**（本版，依据业务方决策）：**不新增业务员编号，复用人员编号（工号 `employee_code`）**。各业务单据一律存人员编号，前台展示姓名。取消 V1.2 的 A/B 口径选择。
> - **V1.2**：收款不建预占表，改为在应收单上直接打标【结算中】，锁定期间禁止后台及他人对该单据收款结算
> - V1.1：客户档案变更申请、飞单移出一期、收款+交账流程、多仓切换与自提/配送、一期仅 Android
> - V1.0：初版方案

---

## 1. 背景与目标

### 1.1 现状

系统已有 PC 端 ERP（进销存+财务+WMS+TMS）、WMS PDA（仓管员）、TMS 司机 APP 三端，**业务员（外勤销售）尚无移动端**。跑店拜访、查库存价格、现场开单、催收回款目前只能回办公室用 PC 完成。

### 1.2 目标

| 目标 | 衡量指标 |
|---|---|
| 开单移动化 | 业务员 80% 以上订单在门店现场用 APP 下达 |
| 缩短链路 | 门店下单到仓库备货从"小时级"压缩到"分钟级" |
| 客情数字化 | 客户档案由业务员在门店维护，变更有迹可循 |
| 资金闭环 | 业务员收款全程留痕，杜绝重复结算 |
| 账务透明 | 业务员随时可查自己客户的应收、逾期、信用额度 |

### 1.3 一期不做

飞单（厂家直发）、客户自助订货商城、车销模式、拜访计划与 GPS 签到/巡店表单、iOS 端。

---

## 2. 决策一：复用人员编号（不新增业务员编号）

### 2.1 定稿口径

**不新增 `salesman_code`，直接复用人员档案的人员编号 `base_employee.employee_code`。** 各业务单据一律存人员编号，前台一律显示姓名。

`base_employee.employee_code` 已存在且 **`NOT NULL UNIQUE`**（`V1__schema.sql:186`），"一人一编号、不可重复"的约束现成有效，无需新建编号体系，也无需新增编号生成规则。

问题不在缺编号，而在**业务单据从来没存过编号**：`base_customer.salesman`、`sales_order.salesman`、`fin_ar.salesman`、`fly_order.salesman` 全是姓名字符串，数据权限 `DataScopeService` 的 SALESMAN 维度也按姓名匹配——重名或改名即串数据。

### 2.2 落地设计

**业务表冗余人员编号（核心改造）**：

| 表 | 现有列 | 新增列 | 取值 |
|---|---|---|---|
| `base_customer` | `salesman`（姓名） | `salesman_code` | `base_employee.employee_code` |
| `sales_order` | `salesman` | `salesman_code` | 同上 |
| `sales_outbound` | `salesman` | `salesman_code` | 同上 |
| `sales_return_apply` | — | `salesman_code` | 取自原客户归属 |
| `fly_order` | `salesman` | `salesman_code` | 二期用 |
| `fin_ar` | `salesman` | `salesman_code` | 同上 |
| `fin_customer_account` | `salesman` | `salesman_code` | 同上 |
| 对账单 / 拒收入库 | `salesman` | `salesman_code` | 同上 |

> 列名统一为 `salesman_code`，但**含义是"该单业务员的人员编号"**，值直接存 `employee_code`，不引入第二套编号。姓名列 `salesman` 保留，仅用于展示与打印。

**写入与查询规则**：
- 新单据一律**同时写编号与姓名**：编号用于匹配/权限/统计，姓名用于展示
- 数据权限 SALESMAN 维度改为按 `salesman_code` 过滤（`DataScopeService`）
- 开单时业务员的人员编号从**登录账号绑定的员工**取（`sys_user_runtime.employee_id` → `employee_code`），**不由前端传**，杜绝伪造
- 报表与看板口径统一按编号聚合

**人员档案的两条硬约束**（保证编号永不复用）：
- 人员档案**禁止物理删除，只允许停用**（离职业务员历史单据仍能正常显示姓名）
- 若现有系统允许删除人员，需改为软删除并禁止重建同编号

### 2.3 历史数据回填（M0 关键动作）

按 `base_employee.employee_name` 匹配回填 `employee_code`，重点关注三类异常：

| 异常 | 处理 |
|---|---|
| **重名员工**（同名多条人员档案） | 无法自动判定，导出清单**人工确认**后再回填 |
| **单据上的姓名在人员档案里不存在**（离职未建档、手工录入错字） | **先补建离职人员档案（标记停用）**，再回填；否则这些单据永远无编号 |
| 客户归属的业务员已离职 | 业务确认实际接手人，改客户 `salesman_code` 归属（历史单据不回改） |

回填后必须出校验报表：**"有姓名但无编号"的记录数应趋近 0**，作为 M0 验收标准。

> ⚠️ **报表视图需同步**：V110~V118 等报表视图引用了 `salesman` 列，加列后需确认视图是否带出 `salesman_code`，并复核"业务员销售汇总 R13/R14"的聚合口径是否改按编号。

---

## 3. 决策二：收款打标【结算中】（不建预占表）

### 3.1 方案：状态直接打在应收单上

**放弃 V1.1 的 `fin_receipt_ar_link` 预占表**，改为在 `fin_ar` 上直接标识。更简单、更直观、查询成本更低。

`fin_ar` 新增两列：

| 列 | 类型 | 取值 | 说明 |
|---|---|---|---|
| `settle_status` | VARCHAR(20) DEFAULT `'NORMAL'` | `NORMAL` / `SETTLING` | **结算中**标记。注意与现有 `status`（核销状态 UNVERIFIED/VERIFIED）、`reconcile_status`（对账状态）三者语义独立 |
| `settling_receipt_no` | VARCHAR(64) | 收款单号 / NULL | 锁来源，用于追溯、反查与释放 |

> 为什么不用 `status` 加枚举值：`fin_ar.status` 在多处由 `unreceived_amount <= 0 ? VERIFIED : UNVERIFIED` **派生回写**（共 8 处更新点），塞进第三个值会被派生逻辑覆盖。必须独立列。

### 3.2 状态流转

```
                     业务员创建待审收款单
NORMAL ─────────────────────────────────▶ SETTLING
  ▲                                          │
  │                                          │ 财务审交账 → 定向核销 → 核销完成
  │                                          ▼
  └────── 业务员取消收款单 / 交账驳回 ──── NORMAL（解锁）
```

**加锁（创建待审收款单时）**，用影响行数做乐观锁防并发：

```sql
UPDATE fin_ar SET settle_status='SETTLING', settling_receipt_no=?
 WHERE ar_no=? AND settle_status='NORMAL'
-- 影响行数 = 0 → 该笔已被占用，直接拒绝并提示占用它的收款单号
```

**解锁**：业务员取消收款单、交账被驳回（DISPUTED）、财务审交账完成核销后，一律置回 `NORMAL` 并清空 `settling_receipt_no`。

**审核时定向核销哪些应收**（不再需要关联表）：

```sql
SELECT ar_no FROM fin_ar WHERE settling_receipt_no = :receiptNo
```

收款单与应收的对应关系由打标本身承载，**反查即可，零冗余表**。

### 3.3 防重复结算：写侧守卫清单

加锁后，这 **5 个通道**必须校验 `settle_status <> 'SETTLING'`，否则拒绝并提示"该单据正在业务员收款结算中（收款单号 XXX）"：

| # | 位置 | 说明 |
|---|---|---|
| 1 | `FinanceController.arSettle` L343-352 | 应收结算（主入口） |
| 2 | `FinanceController.csSettle` L2928-2941 | 客户对账单结算 |
| 3 | `FinanceController.reconcileReceipt` L1249-1252 | 手工核销 |
| 4 | `FinanceController.receiveReconcile` L984-995 | 快速核销旁路（易漏） |
| 5 | `AdvanceWriteoffService.doAudit` L385-396 | 预收核销 XH（已有 `FOR UPDATE` 行锁，是并发控制的最佳范式参考） |

**不能加守卫的位置**：`auditReceiptForSettle`、`doAuditReceipt`——它们本身就是"待审 → 已审核定向核销"的合法通道，加校验会自锁。

**建议做成软提示（不硬拦）的位置**：`unsettledBills`（核销弹窗数据源，返回时带 `settling = true` 标记）、`csAvailableBills`、`arSettlementPage`——让财务在界面上直接看到"该笔结算中"。

### 3.4 需要提示的副作用：整单锁定

按你的规则，业务员收款后**整张应收单**进入结算中，期间后台与他人均不可结算。由此产生一个场景需要明确：

> **部分收款**：应收 1000 元，业务员只收了 500 元 → 整单锁住，剩余 500 元在交账确认前**后台也不能结算**。

建议一期接受整单锁（规则简单、不易出错），并在文档与培训中说明。若后续尾款结算需求明确，二期再评估"部分结算中允许后台结算剩余金额"（需拆锁逻辑，复杂度较高）。

### 3.5 数据一致性兜底

打标在应收单上后，需防止"标还在、单没了"的悬挂状态：

- 收款单作废/删除/交账驳回 → **必须同步解锁**（同一事务内）
- 新增后台**一致性校验**入口（权限控制 + 操作日志）：列出"标记 SETTLING 但无对应待审收款单"、"有待审收款单但应收未标记"两类异常，支持一键修复
- 建议接入定时任务每日巡检，异常推送财务

---

## 4. 一期功能架构

```
业务员APP（Android，Flutter）
├── 1. 登录与我的
│   ├── 账号密码登录 + 两步选仓（默认主仓）
│   ├── APP 内切换仓库（退登重选）
│   ├── 个人资料（含我的编号）、我的收款账户（后台配置，只读）
│   └── 消息通知中心
├── 2. 工作台（首页）
│   ├── 今日概览：开单额 / 回款额 / 待交账金额 / 待办数
│   ├── 当前仓标识（显著位展示，可切换）
│   ├── 快捷入口：扫一扫开单、快速开单、收款登记、交账
│   └── 通知与待办（订单审核结果、逾期提醒、交账驳回）
├── 3. 我的客户
│   ├── 客户列表（搜索/筛选：渠道/片区/欠款状态）
│   ├── 客户详情：欠款&逾期、信用额度、历史订单/退货/收款
│   ├── 客户档案变更申请（地址/联系人/电话/定位/门店照片）
│   └── 申请进度查看（待审/已通过/已驳回+原因）
├── 4. 商品与取价
│   ├── 商品搜索（关键词/助记码/条码扫码/分类）
│   ├── 商品详情：当前仓可用库存、多级价格、价格来源标识、最低价红线
│   └── 历史成交价
├── 5. 开单（核心）
│   ├── 销售订单：购物车式开单、多单位、自动取价、草稿本地暂存
│   ├── 快速开单：创建并审核一步完成
│   ├── 配送方式：物流配送 / 客户自提
│   ├── 历史订单一键复购
│   └── 我的单据：订单/出库/发货/退货 全流程状态跟踪
├── 6. 收款与交账 ★重点
│   ├── 应收明细（标注【结算中】状态）、预收余额、逾期账单
│   ├── 收款登记：选应收单 → 选资金账户 → 上传凭证 → 生成待审收款单
│   ├── 我的收款单（仅本人可修改/取消）
│   ├── 交账：勾选收款单打包提交交账单
│   └── 交账记录（待审核/已审核/已驳回）
├── 7. 退货申请
│   └── 选仓 → 自提到仓模式退货单创建（拍照+商品明细）
└── 8. 业绩看板
    ├── 今日/本周/本月：销售额、回款、开单数（毛利受字段权限）
    ├── 待交账金额、已交账未审核金额
    └── 主管视角：团队成员业绩对比
```

---

## 5. 核心功能详细设计

### 5.1 登录、多仓切换与业务员身份

- 新增 `app_type = SALES_APP` 端，配套 `SalesAppGuardInterceptor`（注册 `/sales/app/**`）、`CurrentUser.isSalesApp()`
- 登录 `POST /sales/app/login`：两步式选仓，复用 `AuthSupport.warehouses(userId)`（已按 `sys_user_warehouse.is_primary` 主仓排序，`base_warehouse` 表本身无主仓字段）
- **业务员身份 = 登录账号绑定的员工编号**（`sys_user_runtime.employee_id` → `employee_code`），全程使用编号，不再依赖姓名匹配；APP 也支持用编号/工号登录（PDA 已支持）
- 开单/退货仓库直接取登录仓，不让前端传

### 5.2 工作台首页

今日数据卡（开单额、回款额、**待交账金额**、待处理单据数）+ 当前仓标签 + 快捷操作 + 消息流。新增轻量聚合接口 `GET /sales-app/dashboard/today`（基于报表中心 DWS 汇总，不直查明细表）。

### 5.3 我的客户 + 客户档案变更申请

**客户详情（进店前概况卡）**：应收余额、逾期金额、信用额度及剩余可用、预收余额、结算方式/账期、最近订单与收款、档案信息、快捷操作（开单/收款/退货/档案纠错/拨号/导航）。

> 客户已有经纬度字段，可直接调起地图导航。

**客户档案变更申请**（新增 P0）：

| 可改（白名单） | 不可改（涉及价格与资金） |
|---|---|
| 收货地址（含多地址增删改） | 客户编码、客户名称 |
| 联系人 `contact_name` | 价格组、客户级别 |
| 联系电话 `mobile` / `contact_mobile` | 信用额度、账期结算方式 |
| 定位（经纬度） | 业务员归属 |
| 门店照片（新增列 `base_customer.store_photo_url`，当前无此字段） | |

流程：`PENDING → APPROVED（回写档案）/ REJECTED（带原因，可重新提交）/ CANCELLED（本人撤回）`

**数据设计**：新建 `base_customer_change_apply` 头表 + `payload_json`（变更后快照）+ `before_json`（审核页做 diff）+ `addresses_json`（多地址全量）。用 JSON 而非明细表：可改字段仅 5 类，建明细表性价比低。

**接口布局**照抄 `TmsStoreLocationController`（"APP 提交 + 后台审核"现成范式）：

| 端 | 接口 | 权限 |
|---|---|---|
| APP | `POST /sales/app/customer-change/submit` `/cancel` `/page` `/detail` | `sales.customer_change.biz_submit` |
| 后台 | `POST /base/customer-change/page` `/detail` | `base.customer_change.view` |
| 后台 | `POST /base/customer-change/{id}/approve` `/{id}/reject` | `base.customer_change.audit` / `.biz_reject` |

审核通过回写**必须复用** `BaseController.fillCustomerEntity()` 与 `saveCustomerAddresses()`，保证与手工改档口径一致。

> ⚠️ 顺带修隐患：`/base/customer/update` 缺 `@Transactional`，而地址是"先 DELETE 再 INSERT"全量替换，中途失败会留下已删空的地址。

### 5.4 商品与取价

- 四种找货方式：关键词、助记码、条码扫码、分类浏览
- 取价 100% 复用 `GET /base/goods/sale-price`：客户专属价 → 价格组价 → 商品标价，返回 `priceSource` 展示价格来源徽标
- 多单位三级矩阵按 `unit_config` 启用状态渲染
- `/base/goods/stock-summary` 展示**当前仓**可用库存
- 低于 `min_sale_price` 即时标红，提交触发授权

### 5.5 开单

1. 选客户 → 自动加载价格档案与信用额度
2. 确认仓库（默认登录仓）
3. **选择配送方式**：物流配送 / 客户自提
4. 加商品（扫码/搜索/历史复购）→ 自动带价 → 改数量/单位/折扣
5. 校验链：可用库存 → 低价红线 → 超信用红线（"当前未收+本单未收 > credit_limit"）
6. 提交 → 生成销售订单（自动锁库存）；快速开单同时审核

移动端特有：草稿本地暂存、一键复购、账号密码授权（复用现有）。

#### 自提 vs 物流配送（新增字段）

`sales_order` / `sales_outbound` / `sales_receipt` 均无配送方式字段（`delivery_method` 只存在于 `base_supplier`），需各加 `delivery_type VARCHAR(20) DEFAULT 'DELIVERY'`。

> **默认值必须取 `DELIVERY`（配送）**。历史单据全是配送口径，默认反了会让历史单凭空从派单池消失——`sales_return_apply.return_type` 加列时踩过这个坑，其 `normalizeReturnType()` 有明确注释。

**避免自提单进 TMS 派单池（双保险）**：
- A：生成发货单时若自提，`dispatch_status` 置为非 `'UNDISPATCHED'`（如 `'SELF_PICKUP'`），派单池 WHERE 是等值匹配，天然不进池
- B：派单池 WHERE 追加 `AND COALESCE(r.delivery_type,'DELIVERY') <> 'SELF_PICKUP'`

受影响需透传：`OrderController`（create/update）、`SalesOutboundController`（from-order/create/update/audit）、`SalesReceiptController`（自动生成发货单）、`TmsDispatchController`（pool/create）。

> 退货侧已现成：`sales_return_apply.return_type` 有 `WAREHOUSE`（自提到仓）/ `DRIVER`（司机回收）双路径，APP 直接用 `WAREHOUSE`，无需改造。

### 5.6 收款与交账 ★ 核心

```
① 业务员 APP 收款登记
   选客户 → 勾选要收的应收单据（可多选、可部分金额）→ 选资金账户（后台配置的可用账户）
   → 上传凭证照片（/tms/app/upload/image，bizType 白名单加 RECEIPT）→ 提交
   写入：fin_receipt_bill(PENDING, business_source='SALES_APP')
        + fin_receipt_detail + fin_receipt_attachment
        + UPDATE fin_ar SET settle_status='SETTLING', settling_receipt_no=?  ★打标锁定
   ❗ 不核销应收、不写资金流水（钱还在业务员手里）

② 中间态
   ├─ 应收单标记为【结算中】，后台与他人不可对该单据收款结算（5 处守卫）
   ├─ 仅业务员本人在 APP 可修改 / 取消（取消则解锁）
   └─ 后台不可审核、修改、删除该收款单（照抄 deleteReceipt 对 DRIVER_SETTLE 的硬拦）

③ 业务员交账
   勾选若干张自己的 PENDING 收款单 → 填实缴金额 → 提交交账单
   写入：sales_handover(PENDING, declare_amount=收款单合计, actual_amount=实缴)
        + sales_handover_receipt + 反写收款单 handover_id（认领）

④ 财务审核交账
   sales_handover → APPROVED
   → 逐张收款单：SELECT ar_no FROM fin_ar WHERE settling_receipt_no=?
     → auditReceiptForSettle(receiptId, ar_no 列表) 定向核销
       （★ 必须定向传 ar_no，默认 FIFO 会跳过错退货产生的负向应收，司机端已验证）
     → 资金入账 + 往来台账 + GL 事件 + 收款单置 APPROVED
     → 解锁 fin_ar（settle_status 回 NORMAL）
   单张失败不阻断整批（catch 记日志）

⑤ 差异处理
   实缴 ≠ 应交 → DISPUTED 退回业务员；收款单回 PENDING，标记保留，可修改后重新交账
```

**新建表**：

| 表 | 作用 |
|---|---|
| `sales_handover`（交账单） | `handover_no` / `salesman_code` / `status`(PENDING/APPROVED/DISPUTED) / `declare_amount` / `actual_amount` / `diff_amount` / 提交与审核人时间 |
| `sales_handover_receipt` | 交账单 ↔ 收款单明细 |
| `fin_receipt_attachment` | 收款凭证（全库无统一附件表，按业务各自存 URL 是现状） |
| `sales_salesman_fund_account` | 业务员收款账户绑定（克隆 `tms_driver_fund_account`） |

**资金账户配置**：后台可为每位业务员绑定多个可用账户 + 设默认；APP 未配置时**返回空数组绝不猜测**（V71 注释："账户归属涉及资金安全"）。

### 5.7 业绩看板

基于报表中心 R13（业务员销售汇总）、R14（业务员商品销售汇总）新增轻量聚合接口；维度今日/本周/本月；新增待交账与已交账未审核金额；主管看团队对比（`SALESMAN=SUB_TREE`）。报表口径统一按 `salesman_code`。

---

## 6. 后端改造清单

### 6.1 数据库迁移（从 V134 起，当前最大 V133）

| 迁移 | 内容 |
|---|---|
| V134 | **人员编号冗余**：业务表加 `salesman_code`（客户/销售订单/出库/退货/fly_order/fin_ar/客户账户/对账单/拒收入库），值取 `base_employee.employee_code`，建索引 |
| V135 | 历史数据回填脚本 + 重名清单导出（数据清洗用） |
| V136 | `fin_ar.settle_status` + `fin_ar.settling_receipt_no` ★收款打标 |
| V137 | `sales_handover` + `sales_handover_receipt` |
| V138 | `fin_receipt_attachment`；上传 bizType 白名单加 `RECEIPT` |
| V139 | `sales_salesman_fund_account`（业务员收款账户绑定） |
| V140 | `base_customer_change_apply`（客户档案变更申请单） |
| V141 | `base_customer.store_photo_url`（门头照，当前无此列） |
| V142 | `sales_order` / `sales_outbound` / `sales_receipt` 加 `delivery_type` |
| V143 | `sys_role_runtime.app_type` 扩 `SALES`；业务员端菜单树 |

> 工程约束（CLAUDE.md）：H2 不支持 `DROP COLUMN IF EXISTS`，新列一律 `ADD COLUMN IF NOT EXISTS`；已应用脚本禁止修改；H2 列别名会被大写，查询不要写驼峰别名（参考 `CustomerPriceController.toCamel()`）；新迁移需登记连续区段避免与并行分支撞号。

### 6.2 新建接口

| 端 | 接口 |
|---|---|
| APP | `POST /sales/app/login`（两步选仓） |
| APP | `GET /sales-app/dashboard/today`、`GET /sales-app/performance/summary` |
| APP | `POST /sales/app/customer-change/submit` `/cancel` `/page` `/detail` |
| 后台 | `POST /base/customer-change/page` `/detail` `/{id}/approve` `/{id}/reject` |
| APP | `POST /sales/app/receipt/create` `/update` `/cancel` `/page` `/detail` |
| APP | `POST /sales/app/handover/create` `/submit` `/page` `/detail` |
| 后台 | `POST /finance/handover/page` `/detail` `/{id}/audit` `/{id}/dispute` |
| 后台 | `POST /finance/salesman-accounts/list` `/save` |
| 后台 | 一致性校验与强制解锁入口（收款标记巡检） |

### 6.3 改造接口

| 位置 | 改造 |
|---|---|
| `DataScopeService` | SALESMAN 维度改为按 `salesman_code` 匹配 |
| 各业务单据写入点 | 同时写 `salesman_code` |
| `WebConfig` / `CurrentUser` | 注册 `SalesAppGuardInterceptor`、增加 `isSalesApp()` |
| `OrderController` / `SalesOutboundController` / `SalesReceiptController` | 透传 `delivery_type` |
| `TmsDispatchController.pool` / `.create` | 排除自提单 |
| `FinanceController` × 4 处 + `AdvanceWriteoffService` | 加【结算中】守卫 |
| `BaseController.customer/update` | 补 `@Transactional` |
| `TmsUploadController` | bizType 白名单加 `RECEIPT` |

### 6.4 直接复用（零改造）

登录鉴权、客户查询、商品搜索、四级取价、销售开单、快速开单、单据查询、退货创建（自提到仓）、通知待办、RBAC 与七维数据范围、字段权限、图片上传通道、`BizDayCloseGuard` 封单守卫。

---

## 7. 技术选型与风险

### 7.1 选型：Flutter（Android 优先）

`wms_pda_app`、`tms_driver_app` 均为 Flutter，登录/推送/扫码/定位组件可复用；一期仅 Android，iOS 二期同一套代码发布。

### 7.2 风险清单

| 风险 | 等级 | 应对 |
|---|---|---|
| **人员编号历史回填**：历史单据只有姓名，重名、改名、离职会导致回填错位；离职人员可能无档案可匹配 | 🔴 高 | 重名清单人工确认；先补建离职人员档案（停用）再回填；回填后校验"有姓名无编号"记录数趋近 0 |
| **结算中标记悬挂**：收款单作废但应收未解锁 → 该笔永久不可结算 | 🔴 高 | 解锁与作废同事务；提供一致性巡检 + 强制解锁入口（权限控制 + 操作日志） |
| 并发双锁：两个业务员同时收同一笔应收 | 🟡 中 | `UPDATE ... WHERE settle_status='NORMAL'` 用影响行数做乐观锁；参照 `AdvanceWriteoffService` 的 `FOR UPDATE` 行锁 |
| **整单锁导致尾款无法结算**（部分收款场景） | 🟡 中 | 一期接受整单锁并明确告知；二期评估拆锁 |
| 弱网/无网开单失败 | 🟡 中 | 一期本地草稿暂存 + 重试；二期离线队列 |
| 业务员误见敏感数据 | 🟡 中 | 字段权限 + 数据范围上线前全量回归 |
| 历史单据被新字段默认值影响 | 🟡 中 | 新列默认值一律取"保持现状"的值（`DELIVERY` / `NORMAL`） |
| 报表视图未同步新列 | 🟡 中 | V110~V118 报表视图需确认是否带出 `salesman_code` 与 `delivery_type` |
| 老业务员上手难 | 🟡 中 | 开单 3 步内；大字号；首月驻场 |

### 7.3 安全要求

- JWT 会话超时自动退出；敏感页（欠款明细）评估 Android `FLAG_SECURE` 禁截图
- 收款单严格归属校验：任何操作校验 `salesman_code` 与当前登录人一致
- 资金账户未配置时绝不猜测，返回空

---

## 8. 里程碑与验收

### 8.1 排期（约 10.5 周）

| 阶段 | 内容 | 周期 |
|---|---|---|
| **M0 前置** | **人员编号冗余与回填**：业务表加列 + 历史回填 + 离职档案补建 + 数据清洗（阻塞后续） | 1 周 |
| M1 | 端标识/选仓登录/权限打通 + 首页 + 我的客户 | 1.5 周 |
| M2 | 商品取价 + 开单（自提/配送、授权流）+ 单据跟踪 | 3 周 |
| M3 | **收款改造**：AR 打标 + 待审收款单 + 资金账户 + 凭证上传 + 5 处守卫 + 巡检解锁 | 2.5 周 |
| M4 | 交账流水 + 财务审核 + 客户档案变更申请 + 业绩看板 | 2 周 |
| M5 | 联调、权限与资损回归、灰度试点（1~2 名业务员跑 1 周） | 1.5 周 |

### 8.2 验收标准（摘要）

- 业务员 60 秒内完成一单 5 个商品的开单（扫码路径）
- 数据隔离：任意业务员账号无法通过任何接口访问非本人客户与单据
- 业务员身份：所有单据均带人员编号；"有姓名无编号"记录数 = 0；重名业务员数据不串
- **资损回归（重点）**：标记【结算中】的应收，在应收结算 / 对账单结算 / 手工核销 / 快速核销 / 预收核销 五通道全部被拦截且有明确提示
- 交账审核后：收款单转已审核、应收准确核销、资金流水与账户余额正确、GL 事件已生成、**应收解锁**
- 取消收款单 / 交账驳回后应收立即解锁，可正常结算
- 断网时草稿不丢失；客户档案变更审核通过后字段完全一致（含多地址事务一致性）

---

## 9. 待确认（3 项）

1. **交账差异容差**：实缴与应交有差额时强制退回，还是允许小额尾差（如 ±5 元）直接通过？建议做成可配参数
2. **司机端待审收款单是否也纳入拦截**：司机在途收款属正常中间态，建议暂不纳入，仅拦截业务员来源
3. **客户档案变更审核人**：主管审还是指定专员审？建议配置给主管角色

> 已定稿：业务员身份复用人员编号 `employee_code`，不新增编号体系（见 §2）。
