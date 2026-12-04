# 优化记录 - 管理通 APP 业务员端

- 日期：2026-10-30
- 最近更新：2026-11-12
- 分支：`feat/sales-mobile-app`
- PRD：PRD-38；业务规则以 `docs/管理通APP-业务员端一期产品方案-V2.1.md` 为准
- 页面依据：`docs/管理通APP-业务员端-可交互原型.html`
- 追踪：`docs/管理通APP-业务员端-开发前分析与原型追踪清单.md`
- 当前状态：**M0、开单/订单查询、收款/交账/结算锁、退货、拓店/档案变更、拜访、业绩、消息和个人中心均已有真实接口及页面实现；当前仍在补齐禁用占位、跨端契约和边界回归，尚不能宣称整体交付。MySQL、真实后端 + APP + PC 全链联调、38 屏/12 弹层视觉、定位/相机/推送/弱网实机及最终 APK 安装业务验收仍未完成；未提交、未推送。最新实现与准确验证结果以文末追加记录为准**

## 一、本批已实施

### 1. SALES_APP 独立端、认证与权限

- 新增 `/sales/app/login`，复用 `AuthSupport` 的账号查询、BCrypt、登录锁定、人员角色和绑仓能力。
- 仅允许 SALES_APP/ALL 角色，SYS_ADMIN 按既有规则例外；必须绑定状态为 NORMAL 的人员档案和有效仓库。
- 单仓直接签发，多仓首步只返回 `needWarehouse=true` 和仓库列表，不签发正式 JWT；选仓后签发带 `employeeId/warehouseId/appType=SALES_APP` 的 token。
- 签发成功响应同时返回完整 `warehouses`，供「我的→切换仓库」重新验密、重新选仓签发；不是在原 token 内热切换。
- 新增 `SalesAppGuardInterceptor` 并接入 `WebConfig`；`/sales/app/**` 拒绝 ERP/WMS_PDA/DRIVER/匿名 token，登录端点除外。
- `CurrentUser` 增加 SALES_APP 识别；RBAC、菜单元数据及 PC 角色/菜单管理支持业务员端。
- `SalesAppContext.requireIdentity()` 只从 JWT/CurrentUser 取当前员工与当前仓，并回查在职人员和 NORMAL 仓库，同时取得仓名；请求体不可覆盖业务员编号、姓名或仓库。

### 2. 统一幂等地基（V134）

- 新增 `V134__sales_app_idempotency.sql` 和 `sys_idempotency`。
- 唯一键：`app_type + employee_id + biz_type + client_request_id`。
- `IdempotencyService` 保存请求摘要、处理状态和首次响应；同键同载荷重放首次结果，同键不同载荷拒绝，业务失败允许重试，并发只执行一次。
- PROCESSING 占位、业务动作、COMPLETED 响应使用独立事务边界，避免长事务和提交前重放。
- 当前完成的是通用执行器；订单、收款、交账、退货四类写接口仍须逐一接入，不能仅凭建表认定交易幂等已完成。

### 3. 人员编号、历史回填和数据范围（V135）

- 新增 `V135__salesman_code_and_backfill.sql`：为客户、订单、出库、发货、退货申请/入库、应收、收款、客户账户、拒收入库等现行表增加 `salesman_code`，部分表补展示姓名和索引。
- 历史归属只在全量人员档案（含离职）中唯一匹配时回填；重名和缺档不猜测，写入 `sales_ownership_backfill_exception`，异常 ID 使用 32 位 UUID。
- 修复全新库迁移引用旧 `sales_return` 表的问题：该表已在 V30 删除，现行退货财务链使用 `sales_return_inbound`；V135 已移除旧表 ALTER/UPDATE 并改用现行表索引。
- `DataScopeService` 的 SALESMAN 维度改为“编号优先，只有空编号历史行回退姓名”，避免同姓名但不同编号串单。
- SALES_APP 当前仓强制进入数据范围，且加入报表范围签名，避免不同登录仓共用报表缓存。
- 订单创建、出库创建、发货生成已保存/透传业务员编号和展示姓名；新订单按有效人员档案唯一匹配，重名或缺档抛中文业务异常。
- 客户主档/导入、快速开单、退货、应收期初、拒收入库、收款结算与实际核销的来源归属已补齐并通过 H2 行为测试；剩余 DWS/报表归属核对及历史归属异常的人工核对入口尚未完成。

### 4. 配送/自提链（V136）

- 新增 `V136__sales_app_delivery_type.sql`：`sales_order/sales_outbound/sales_receipt` 增加 `delivery_type`，默认 `DELIVERY`；发货单补 `salesman`，并从确定来源回填历史数据。
- 只接受 `DELIVERY` 或 `SELF_PICKUP`。PC 编辑订单未携带配送方式时保留原值，避免把自提单静默重置为配送单。
- 出库以来源订单为配送方式唯一事实源，请求体不能把自提单改回配送；发货单从出库快照继续透传。
- TMS 双保险：派单池只查询 `DELIVERY`；直接创建派单时若提交自提发货单号，服务端抛“客户自提，不能加入 TMS 派单”。不将配送方式混入 `dispatch_status` 状态机。

### 5. 独立 Flutter 工程与登录修复

- 新建 `sales_app/`，applicationId `com.erp.sales.sales_app`，独立主题、路由、存储 key 和会话，不复用司机/PDA 启动壳。
- 已有 Dio、go_router、SharedPreferences 基础层，登录/选仓/五 Tab 壳、原型浅色主题及基础组件。
- 修复多仓首步仓库列表只存在局部响应、选仓页读取不到的问题：增加内存 `_pendingWarehouses`，签发后优先使用服务端完整仓库列表，其次保留首步待选仓列表。
- 登录签发与冷启动统一校验 JWT：必须为 SALES_APP，`exp` 必须是数字且未过期；缺 `exp`、异端和过期 token 均拒绝建立会话。
- 登出同时清理 pending 凭据、pending 仓库、会话和本地 token。
- 新增真实 Dio adapter 回归，经过 ApiService 响应解包，覆盖“多仓首步→二次选仓签发→完整仓库列表保留”和“签发响应携带异端 token 不建立会话”。
- 工作台与客户列表已接真实读取接口；开单、业绩、我的等仍有静态骨架，不能据此认定完整业务页面已完成。

### 6. 工作台本月实时聚合

- 新增 `GET /sales/app/dashboard/today` 与 `SalesAppDashboardService`，按 JWT 当前人员、当前仓和数据范围实时聚合，不信任请求体人员或仓库。
- 订单只统计已审核订单业务日含税金额；签收销售额按实际签收时间统计已签收/部分拒收，全部拒收不计；退货只统计已审核且 `stock_updated=TRUE` 的实际退货入库，申请、待审和未更新库存不扣；净销售 = 本期签收 − 本期实际退货，允许为负。
- 回款按客户应收核销事实及核销日期统计；应收、待回款客户经来源发货单确定仓库。人员归属均为编号优先，只有空编号历史行按姓名回退，不把同名他人单据并入。
- 返回订单、签收、退货、净销售、回款、应收、待处理单、待回款客及期间/仓库字段；金额经字段权限脱敏。拜访与交账模块尚未建立，字段保持 `null`，APP 显示「—」而非伪造为 0。
- Flutter `HomeDashboard` 已同步新字段，首页继续调用真实接口；今日拜访、最近单据和未开放交易入口仍保留明确边界。

### 7. 客户列表真实接口与 Flutter 页面

- 新增 `POST /sales/app/customer/page`：数据库内完成本人/NORMAL 客户、数据范围、名称/编码/手机/联系人搜索、今日已/未下单快捷筛选、片区/渠道/等级条件、最近下单或 Haversine 距离排序及 `LIMIT/OFFSET` 分页。
- 本月订单额只统计已审核订单；最近下单和今日下单限定本人当前仓；应收/逾期经来源发货单确定客户和当前仓，避免按客户现归属重算历史应收。金额字段经脱敏，显式 RowMapper 返回驼峰 JSON。
- 拜访筛选 `NV/V` 在模块未建时明确拒绝；距离排序缺少当前定位时明确提示，不伪造距离或拜访结果。
- 新增 `CustomerService`、类型化客户/分页/汇总模型；客户 Tab 已替换“二期接入接口”静态空态，具备真实首屏、350ms 搜索防抖、今日下单筛选、最近下单排序、下拉刷新、加载/空/错/重试及触底/按钮加载更多。
- 应收和月订单额被脱敏为 `null` 时显示「—」，不误当 0 或“无欠款”。真实定位、高级筛选弹层、地图、拨号、加入拜访、客户 360 和真实后端 + APP 联调尚未完成。

### 8. 生产单据来源归属补齐

- 统一来源规则：出库沿来源订单，拒收入库沿出库/发货快照，退货及负向应收沿来源销售出库单，签收应收沿发货单，收款沿本次实际结算/核销来源；不使用客户当前档案重写历史业务归属。
- 新增 `SalesOwnershipResolver`：已编号来源优先，空编号历史行只在能唯一归一时回退；多来源解析为不同业务员时在写单前拒绝。任一来源姓名和编号均为空时，整单保持空归属，避免把未知部分算给已识别人员。
- 客户主档、两类导入、快速开单、普通/WMS 出库、发货、拒收入库、退货申请/换来源/入库及应收期初均同步维护展示姓名和人员编号；清空客户归属时显式清空两列，避免 MyBatis-Plus 跳过 null。
- 应收结算、客户对账结算、后台手工收款实际核销、司机交账定向核销、溢收转预收及 TMS 门店结算均沿真实来源保存/补齐收款归属。后台手工收款创建时尚无核销来源，保持空归属是刻意边界。
- 应收列表改用历史 AR 自身归属，不再由客户当前归属覆盖。以上属于归属生产链修复，不代表批二收款登记、现金交账或业务员端退货页面已经交付；V138 仅结算锁地基见第 17 节。

### 9. 客户账户、DWD/DWS 与报表归属（V137）

- 新增 `V137__report_salesman_ownership.sql`：客户账户同步客户当前负责人姓名和编号，保留应收/预收余额；销售行粒度与头粒度 DWS 增加 `salesman_code`，行粒度主键改为按人员编号区分，避免同名人员汇总冲突。
- 历史空编号只在全量人员档案（含离职）中同名恰好一人时恢复，重名和缺档继续保持空归属；该规则同时用于 DWS 补码和报表来源视图，不在重名人员中任取一人。
- 新增签收、实际退货和应收来源归属视图：签收沿发货→出库→订单，退货沿退货入库→申请→原出库→原订单，应收复用签收/退货完整来源链。发货头订单号为空时仍可通过出库单找到订单；AR 与发货/申请本表均无归属时也不中途停止追溯。
- 重建销售与应收 DWD，删除客户当前负责人和 `rpt_dim_partner.default_owner` 对历史归属的兜底。客户账户是当前快照，客户换负责人不会改写历史 AR、签收或退货。
- 两张销售 DWS 及销售汇总按 `salesman_code` 分组，姓名仅用于展示；业务员汇总的部门/上级、实际核销回款和应收余额均按编号连接。应收账龄、客户应收汇总显式使用姓名+编号双列数据范围，修复受限业务员查询缺列和历史 AR 越权/漏数。
- 客户账户 `ensureAccount/repair/refreshSnapshot` 同步当前姓名和编号；账户修复按真值重建流水与余额，不因同步快照清零既有余额。
- PC「报表运维」已接销售 DWS 分区重算与自动对账：单次最长 31 天，含封单日期由后端硬拒；用于受控逐段处理未封单历史分区，不提供绕过封单的全量覆盖按钮。

### 10. 历史归属异常人工核对入口

- 新增 `SalesOwnershipExceptionService/Controller`，复用报表运维权限，提供异常分页、员工搜索和人工确认接口；仅允许 `base_customer/sales_order/sales_outbound/fin_ar` 四张 V135 异常来源表，表名和主键不取自请求体。
- 员工候选包含离职/停用档案，避免真实历史人员被在职过滤；确认时必须选择 `employee_code` 并填写核对依据，解决人取当前登录身份，不能由请求体冒充。
- 历史订单、出库和应收只补人员编号，保留原姓名快照；客户当前档案同步姓名与编号，并同步客户账户当前快照而不修改应收/预收余额。目标行已有编号或异常已处理时拒绝覆盖。
- PC「报表运维」新增筛选、分页、员工选择和核对依据弹窗；成功后重新读取真实列表，并写统一操作日志。

### 11. 业务员独立图片上传

- 新增 `POST /sales/app/upload/image`，通过 `SalesAppContext` 再校验当前 SALES_APP 人员与仓库，不能调用司机端专属上传白名单。
- 仅允许 `CUSTOMER/VISIT/RECEIPT/RETURN` 四类业务图片，沿用现有 `StorageService`、5MB 上限和图片 MIME/扩展名规则；对象路径包含可信业务员编号，人员信息不取自表单。
- 空文件、非图片、超限和司机业务类型均返回明确中文业务错误，不伪造上传成功。

### 12. 客户 360、移动选品与 PC/APP 共享真实开单

- `POST /sales/app/customer/detail` 按可信人员、当前仓及客户数据范围返回客户档案、地址、应收/预收/逾期、可用信用、最近 5 单和常购商品；客户当前归属不用于重写历史单据。
- 新增 `/sales/app/goods/page`、`/filters`、`/recent-prices`：只向已校验归属的客户开放移动选品，返回分类/品牌、可销售单位、当前仓基本单位可用库存和最近成交价。权威售价顺序为已审核客户专属单位价→启用客户价格组单位价→商品单位标准价，最近成交价仅作展示。
- 抽取 `SalesOrderCreateService` 供 PC 与 APP 共用创建、基本单位锁库和低价授权，不再复制一套移动库存规则；`SalesAppOrderService` 从服务端重建人员、仓库、客户、商品、单位、价格和金额，请求体伪造身份、价格、金额或商品快照无效。
- `POST /sales/app/order/create` 已接统一幂等：同键同载荷重放首次结果，同键不同载荷拒绝，业务失败删除 PROCESSING 占位并允许修正重试；授权账号/密码不参与摘要，密码只用于当次重放且不持久化。
- 服务端按 `baseQty=qty×convertQty` 锁基本单位库存，按原销售单位权威价计算含税金额；低价授权在创建/更新时触发，超信用仍在审核节点处理。当前 Flutter 使用 shared_preferences JSON 只保存草稿和幂等键，正式交易只在线提交；尚未引入 SQLite。

### 13. APP 我的单据与订单履约查询后端

- 新增 `POST /sales/app/order/page` 与 `/detail`，查询控制器和创建控制器分离；每次查询强制 JWT 本人及当前仓，编号优先、历史快照归属和七维数据范围均在服务端裁决。
- 列表支持单号/客户/日期/状态筛选和真实状态计数，派生 `PENDING/WAIT_SHIP/WAIT_SIGN/DELIVERING/SIGNED/PARTIAL_REJECT/REJECTED/CANCELLED`；自提待签收不会进入“待发货”，也不会生成 TMS 派单/出发节点。
- 详情真实聚合订单明细、地址、出库、发货、TMS、签收/拒收、按品退货、应收及核销，返回结构化时间线、当前进度和 `allowedActions`。目前只允许复制开单，改撤明确返回内勤处理原因，不提供假按钮。
- 按品退货申请头缺 `source_outbound_no` 时沿申请明细关联；申请金额和实际退货金额分别返回，实际业绩口径仍只认真实入库。`sales_outbound` 无审核时间列，出库审核节点使用其生成发货单链的时间，不把出库创建时间冒充审核时间。
- 商品分类/品牌受限时订单额只汇总可见商品明细；无法按商品拆分的整单履约/退货/回款金额置空并标记 `partialAmounts`。所有嵌套金额递归脱敏，时间线文案不再拼接金额，避免绕过字段权限。

### 14. 历史空编号归属的重名保护

- `SalesAppDashboardService.appendOwnership` 的空编号姓名回退新增全量人员档案排重：只有该姓名在全量人员中恰好一条时才允许回退；出现同名人员后，历史空编号行不再猜测归属。
- 该规则同时作用于工作台和 APP 订单查询；已有编号的历史单据继续按来源快照归属，客户改派不会转移历史订单。

### 15. 销售出库、WMS 与拒收回库多单位口径

- 人工出库预填、创建、待审编辑和审核统一按基本单位汇总订单需求、已出库量、剩余量、批次锁和库存扣减；同商品多行依次消耗已出库基本单位池，编辑排除当前单据，超量提示明确显示基本单位。
- `qty` 保留原销售单位数量，`small_unit_qty` 保存基本单位数量；销售金额=销售单位数量×销售单位价，成本=基本单位数量×基本单位成本。旧订单优先使用订单明细换算率快照，商品档案后续把 1 箱 24 瓶改成 12 瓶也不会改变旧单锁/扣数量。
- WMS 下放需求、批次分配/锁、库位锁、拣货任务和实拣量均改为基本单位，波次显示商品基本单位；自动出库把实拣基本单位折算回原销售单位保存，不再二次乘换算率，也不再用箱数计算成本。
- 签收拒收自动生成的拒收入库单在生成、编辑、审核和反审核时同样按原出库数量快照（历史缺列回退原订单换算率）计算基本单位；回库、扣回、批次可用量校验和成本均使用基本单位，单据传数量和销售金额仍保留原单位。

### 16. APP 应收选择只读后端

- 新增 `POST /sales/app/ar/page`，权限点为 `sales_app.receipt.view`；必须指定当前本人客户，先复用 `requireOwnedCustomer` 校验客户主档归属与数据范围，避免以应收单号探测其他客户。
- 只返回当前登录仓、客户编码与客户名称同时匹配、`unreceived_amount > 0` 且未核销/未作废的正向应收；人员归属按 AR 来源快照编号优先，空编号仅允许全量人员档案同名恰好一条时回退，客户改派不会重写历史应收。
- 经 `fin_ar.source_bill → sales_receipt → sales_outbound` 关联真实业务日期，优先出库日期、回退发货日期；返回应收/已收/未收、账期、实时逾期天数、分页及未收/逾期汇总，支持单号关键字与仅逾期筛选。
- 金额使用 `VIEW_AR_BALANCE` 字段权限脱敏；商品分类/品牌范围受限时整单金额置空并返回 `partialAmounts=true`、`selectable=false`，不把不可拆分的整单应收伪造成 0 或开放选择。
- 本轮仅为批一应收查询，不创建收款单、不改变 AR 状态。修复了数据范围目标漏声明仓库列导致默认拒绝的问题，当前仓限制由 SQL 与数据范围双重执行；独立结算锁地基见下节，SETTLING 状态展示与 Flutter 屏 15 见第 19 节，收款提交仍未实现。

### 17. 应收 SETTLING 结算锁地基（V138）

- 新增 `V138__sales_app_ar_settling_lock.sql`：`fin_ar` 增加独立 `settle_status`（默认 NORMAL）与 `settling_receipt_no`，不改写由未收金额派生的 `status`，并补锁状态/占用收款单索引。
- 新增 `ArSettlementLockService`：APP 登记后续通过带 NORMAL、未核销/未作废和正向余额条件的 UPDATE 原子占用；冲突返回真实占用收款单号。只允许按来源收款单定向解锁和反查，不会误解锁其他收款单。
- 已在 `arSettle/receiveReconcile/reconcileReceipt/reconcilePayment/csSettle` 与预收核销 `doAudit` 加事务内行锁守卫；另堵住普通收款审核经共享 `doReconcileAr` 自动 FIFO 核销锁定 AR 的旁路。以上覆盖方案五处及实际发现的两个额外入口，不等于交账、巡检和强制解锁已完成。
- 受控 `auditReceiptForSettle` 改为“NORMAL 或本收款单持有”校验：本收款单可完成确认，其他收款单持有的 AR 仍拒绝，避免合法通道自锁或跨单双结算。APP 的严格定向确认及解锁将在收款/交账切片接入，当前没有把该既有驱动交账通道当作 APP 交付。
- 新增真实 H2 测试 5 项：默认状态、重复/跨收款单锁定、已核销/作废/零余额/不存在拒绝、来源解锁与定向反查、双线程并发只有一个锁主；七个后台入口均无 AR/收款/核销/资金副作用，以及受控确认自持有锁放行、他人锁拒绝。`FinanceReceiptOwnershipTest` 既有 NORMAL 链路同步回归通过。

### 18. Flutter 我的单据、订单详情与真实复制开单

- 新增屏 13 `orders_page.dart` 和屏 14 `order_detail_page.dart`，通过 `OrderService.page/detail` 接入真实 `/sales/app/order/page`、`/detail`，没有静态订单或 Toast 冒充查询结果。
- 列表实现全部/待审核/待发货/配送中/已签收/已取消状态筛选，待发货与已签收计数按后端状态组合；支持客户名称/订单号、有效日期范围筛选、下拉刷新、加载/空/错/重试及第二页追加。金额被脱敏为 `null` 时显示「¥—」。
- 详情使用服务端状态说明、结构化时间线和 `allowedActions`，自提不拼接 TMS 节点；展示订单信息、地址、商品明细及空金额。改撤尚无 APP 真实流程时保持禁用并说明由内勤处理，分享图标只执行真实复制订单号。
- 成功页、客户 360 最近订单、工作台待处理单和「我的→我的单据」均已接通订单查询路由。复制开单生成全新幂等键和新草稿，只保留商品/单位/数量，进入选品后重新取价、验单位和库存；部分商品权限或空明细禁止不完整复制。
- 修复幂等“请求内容不一致”被误报为“此前已提交成功”并清草稿的问题：现在保留草稿、不跳成功页，明确该冲突不代表订单成功，并引导先在我的单据核对。
- 本轮主线程独立执行全量 `flutter analyze` 与 `flutter test`：analyze 无问题，135 项测试全部通过。测试覆盖模型、真实请求参数、筛选/分页、时间线、金额脱敏、路由、复制开单及幂等冲突；真实后端 + APP + PC 联调、真机溢出与逐屏视觉仍未完成。

### 19. APP 应收 SETTLING 展示与 Flutter 屏 15

- `POST /sales/app/ar/page` 现在返回真实 `settleStatus/settlingReceiptNo/settling/selectable/disabledReason`。SETTLING 应收仍计入未收余额和逾期汇总，但不可被再次选择；禁用原因包含实际占用收款单号，商品数据范围受限的应收同样不可选。
- 新增 `ReceivableService` 及类型化应收、汇总、分页模型；金额和嵌套集合均空值安全，金额脱敏为 `null` 时显示「¥—」，绝不按 0 参与合计。
- 新增屏 15 `receivables_page.dart`：按客户展示真实应收合计、应收单号/来源发货单号搜索、仅逾期、下拉刷新、加载/空/错/重试、分页追加、正常应收勾选、全选已加载和已选金额联动。筛选或刷新会清空旧选择，避免沿用已变化的余额和锁状态。
- 当前勾选只是 Flutter 本地预选，不写 AR；未来收款提交仍须由服务端原子锁最终裁决。屏 15“下一步”保持禁用，页面明确提示“收款登记尚未开放”，没有伪收款单或 Toast 成功。
- 客户 360 的“收款”已接入 `/receivables/:customerCode` 真实路由；客户归属、当前仓和数据范围仍由后端复核，路由参数不构成授权。
- 新增应收 Flutter 自动化 8 项，覆盖锁状态与空金额解析、真实请求体、筛选/分页/重试、锁单置灰、正常选择与合计、全选排除锁单及空金额不伪算。`SalesAppReceivableServiceTest` 增至 4 项，新增 SETTLING 占用单号、不可重复选择及汇总余额保留测试。
- 本轮主线程全量验证：`flutter analyze` 无问题，**143 项 Flutter 测试全部通过**；后端全量 **30 个测试类、91 项测试全部通过**，0 失败、0 错误、0 跳过。真实后端 + APP + PC 联调、MySQL、真机溢出和逐屏视觉仍未完成。

### 20. V139 收款登记、账户配置与 Flutter 屏 15～18

- 屏 15 的“下一步”已接入真实 `ReceiptDraft`：创建或恢复稳定 `clientRequestId`，不同本地草稿须确认替换，进入 `/receipt/register`；返回后重新读取服务端应收锁状态。本地预选仍不直接修改 AR。
- 新增 `SalesAppReceiptService` 与 V139：收款账户只取当前 JWT 业务员的有效绑定；创建保存 PENDING 财务收款单、独立 `sales_app_status`、账户/二维码/户名/账号/说明快照、凭证附件以及 per-AR 分配和登记时未收快照。现金进入 `PENDING_HANDOVER`，非现金进入 `PENDING_CONFIRM`；两类都以条件 UPDATE 原子占用 SETTLING，并返回真实占用收款单号冲突。
- 收款创建接入统一 `client_request_id` 幂等；同键同请求重放首次结果，同键不同载荷拒绝。Flutter 金额与分配均用整数分，支持总额按顺序分配、逐笔调整和双向联动；只有创建成功才精确清理同键草稿，失败或冲突不跳成功页。
- **登记只生成待处理收款单并锁定应收，不入资金账、不审核、不核销**。二维码和凭证截图不代表实际到账；屏 17 的现金“去交账”目前只显示未开放说明，不生成交账单。财务确认、现金交账、严格定向核销和差异处理仍是后续工作。
- 新增屏 16 `receipt_form_page.dart`、屏 17 `receipt_success_page.dart`、屏 18 `receipts_page.dart` 及路由。记录支持真实状态计数、收款单号/客户/应收单号筛选、分页、刷新、重试、账户/分配/未收/凭证快照详情；当前页 AR 单号和凭证数量批量装配，避免 N+1。修改、作废、解锁没有伪造按钮或成功结果。
- PC `BaseInfoDrawer.vue` 与 `/base/master/save` 同事务保存 APP 开放、支付方式、排序、业务员 `employee_id` 绑定、户名/账号/说明和凭证必传；启用时校验有效方式及至少一名正常业务员，绑定去重并限制 200 人。`/base/master/fund-account/qr` 使用独立权限、图片/5MB 校验和真实 `StorageService`，对象路径由服务端生成。
- 凭证采集未新增 Flutter 第三方包，改为 Android `MethodChannel` + 系统相机/相册 + 私有 FileProvider；实现相机权限、并发调起保护、后台复制压缩、1920 最大边、JPEG 85、EXIF 旋转及私有缓存清理。Kotlin/Manifest/FileProvider 已随 debug APK 编译，真实相机、相册和权限拒绝尚未在模拟器验收。
- 修复收款记录筛选弹层在退出动画结束前释放 `TextEditingController` 的真实缺陷：控制器改由弹层 Stateful State 持有并在弹层销毁时释放。Widget 测试中的临时文件改为同步夹具，表单测试使用服务替身，避免 `FakeAsync` 中真实异步文件 I/O 挂起；真实 Multipart、文件大小/类型及对象元数据仍由独立服务测试覆盖。
- 新增/扩展后端收款服务 5 项、账户配置 3 项和 Flutter 收款 13 项测试。最新全量结果：后端 **32 个测试类、99 项**通过；Flutter analyze 无问题、**156 项**通过；PC 生产构建通过；最新 `app-debug.apk` 编译成功，并已安装到雷电 `emulator-5554`、成功启动和截取登录页。该次仅开发冒烟，未完成 MySQL、真实后端 + APP + PC、逐屏视觉、相机或实机业务验收。

### 21. V140 现金交账、严格定向确认与 Flutter 屏 19～21

- 新增 `V140__sales_app_handover_and_confirmation.sql`：独立 `sales_handover`、`sales_handover_receipt`、`sales_handover_history`，并在 `fin_receipt_bill` 保存交账占用单号；不复用司机 TMS 交账表、菜单或权限。
- `SalesHandoverService` 已接 APP 候选/创建/分页/详情和 PC 财务分页/详情/确认/驳回。创建只接收收款单 ID、实缴金额、备注和稳定 `clientRequestId`，本人、当前仓、现金、待交账状态由服务端复核；锁单后重算应交，条件 UPDATE 原子占用，整单接入统一幂等。
- 交账金额口径为所选现金收款单合计，差异=实缴−应交。无差异确认在同一事务逐收款单审核、按 V139 per-AR 分配快照严格定向核销，写资金账户流水、更新账户余额、客户账户与旧往来并解除应收锁；禁止 FIFO 兜底。任意一笔校验或入账失败整单回滚，重复确认不重复入账。
- 差异交账保持待处理，不能自动确认核销；驳回只释放收款单的交账占用并退回待交账，**不解除应收 SETTLING 锁**。差异授权处理、收款作废、悬挂锁巡检与授权强制解锁仍未完成。
- 非现金由 `/finance/sales-handover/receipt/confirm` 走独立到账确认服务，现金被该入口拒绝；普通 `FinanceController` 手工审核守卫未放宽。财务确认当前完成的是收款、资金、客户账户及核销闭环，不宣称 SALES_APP 总账事件规则已经扩展。
- 新增 Flutter 交账模型/服务/草稿及屏 19～21：候选现金多选、动态应交/全额/正负差异、备注、真实提交、状态计数与筛选、分页、详情、AR 分配和 SUBMIT/CONFIRM/REJECT 时间线。金额统一整数分，非法精度或脱敏空值不猜成 0。
- 交账草稿保存稳定幂等键、收款选择和实缴整数分；失败保留同键和选择，成功才精确清理同键草稿。恢复草稿含失效收款时禁止沿用原键换载荷重提，必须显式核对记录并重建草稿；网络恢复不自动重放金融交易。
- 收款结果“去交账”、首页待交账卡/快捷交账及“我的→交账记录”均已接真实路由；首页快捷收款进入客户列表，由客户 360 选择真实应收，不再用 Toast 冒充业务。
- 工作台 `pendingHandoverAmount` 改为与候选接口完全一致的本人、当前仓、现金、待交账、未占用聚合；不再返回 `null`，也不套用缺少对应仓库列的数据范围映射。
- PC 新增独立「业务员现金交账」页与 `fin.sales_handover` 菜单/权限：关键字、状态、业务员筛选、逐收款单/AR 分配/账户/历史详情，只有无差异待确认单可确认，驳回原因必填；确认/驳回均 await 真实接口后刷新。
- 当前专项验证：后端收款/交账服务 9 项、工作台 3 项通过；Flutter 交账/收款/草稿联合 21 项通过，覆盖模型、真实请求、屏 19～21、同键冲突、失效草稿和真实路由。全量回归、PC 最新工作区构建和真实跨端业务验收另按第二节最新结果记录，不以专项替代整体验收。

### 22. PC 非现金到账确认与独立菜单权限

- 新增「销售收款到账确认」菜单、路由和 `fin.sales_receipt.view/confirm` 权限，复用现有收款列表/详情的真实数据与刷新能力；确认调用 `POST /finance/sales-handover/receipt/confirm`，body 只传 `receiptNo`。
- 收款列表后端补充 `salesAppStatus/paymentMethod`，按钮仅对 SALES_APP、SETTLE、CUSTOMER、财务 PENDING、`PENDING_CONFIRM` 且非现金的记录显示。点击后再查询详情复核，确认接口仍在服务端最终校验；现金只能走交账。
- SALES_APP 行不再显示必然被后端拒绝的后台编辑、审核、删除、核销或取消审核按钮，只保留查看及合法确认入口；未放宽 `FinanceController` 的手工业务守卫。
- 新增 `/finance/sales-app-receipt/page|detail`，由 `fin.sales_receipt.view` 独立授权；分页在服务端强制 `businessSource=SALES_APP`，详情拒绝其他来源，解决只分配新菜单却因旧 `fin.receipt.view` 缺失而 403，以及借新权限读取其他收款单的问题。数据范围和字段脱敏继续沿用原收款查询。
- 确认弹窗明确不可撤销及实际后果：按登记分配审核核销、写资金/客户账户流水并解除应收锁；成功后等待真实接口和列表刷新，不把凭证或按钮点击当成到账成功。
- Flutter 最新全量静态检查无问题、164 项测试通过；PC 最新生产构建 965 个模块通过。后端新增权限/来源隔离专项与最终全量结果以第二节为准，仍未做浏览器 + APP + 真实后端跨端验收。

### 23. 批二退货与财务收尾实施登记（开发中）

- 退货只读摸排确认：屏 22 是选择来源发货单，屏 23/24 是按单申请与详情，屏 37/38 是按品选品与确认；屏 25/26 属拜访，不能纳入退货五屏。屏 23 原型没有照片控件，按品“改价”在原型里仅提示，正式实现须按 V2.1 补真实输入与原因模型。
- 现有 `sales_return_apply` 及 WMS/实际入库/负向应收链作为复用底座，但 APP 不直接调用 PC 创建接口。实施中必须补本人当前仓与客户归属、来源行完整性、并发可退占额、统一幂等、权威当前售价、改价/行原因、异常审批和独立退货草稿。
- 摸排发现的多单位快照、整行未收/全不合格回库、部分入库金额及税额口径问题纳入本切片阻断项；未修复并通过测试前，不把退货接口包装完成当作账实闭环。
- V141 登记给按单/按品退货扩展，V142 登记给收款撤销与悬挂锁巡检/授权解锁；均以实际迁移文件和最终测试结果为准。差异单继续禁止自动核销，不引入未经拍板的短款费用、长款收入或 FIFO 调整。

### 24. 批三客户申请、轻拜访与业绩消息摸排（开发中）

- 纠正原型追踪：屏 7/8 是客户档案纠错及变更申请进度；拓店是首页 `dlg-custnew` 新增客户弹层和 PC 屏 36 审核，二者分别建申请、进度和审核契约，不再混用。
- 客户正式创建/受控更新需要抽取共用事务命令服务。现有 Controller 私有 Map 合并、地址空列表语义和无事务实现不能直接作为审核建档底座；档案申请只允许多地址、联系人、电话、定位和门店照片，审核期间正式客户始终可交易。
- 轻拜访按 V2.1 不做项执行：只主动签到时单次定位，不做轨迹、围栏状态、异常清单、五档处置或主管复核。计划项补 `planned_at/time` 以兑现 PC 屏 35 的计划时间和逾期计算；有效拜访只认签到、离店和至少一项真实结果。
- V143 登记档案变更，V144 登记计划/拜访及结果关联，V145 登记拓店申请；后端实施中，Flutter/PC 页面和真实 SALES 通知尚不能据此标记完成。
- 业绩页不能直接套 PC 报表权限：订单趋势/Top5 需从已审核订单独立聚合，签收/退货/净销售继续按履约事实，人员、当前仓和金额脱敏与首页一致；原型榜单按 Top5。消息需独立 SALES_APP 接收人、已读、设备 Token 和白名单业务深链，不能伪装 DRIVER。屏 31 复用现有员工账户绑定，只读展示，不新建员工自助绑定。

## 二、已执行验证

### 1. 后端专项联合回归

命令（在 `backend/` 下执行）：

```bash
/c/Soft/apache-maven-3.9.16/bin/mvn -o \
  -Dtest=SalesAppAuthServiceTest,SalesAppGuardInterceptorTest,IdempotencyServiceTest,SalesAppMigrationTest,DataScopeSalesmanCodeTest,SalesDeliveryTypeFlowTest test
```

结果：**Tests run: 20, Failures: 0, Errors: 0, Skipped: 0；BUILD SUCCESS**。

覆盖：

- 认证与选仓 5 项：多仓不签 token、单仓服务端身份、完整仓库列表、越仓拒绝、异端角色/缺人员绑定拒绝。
- 端隔离 5 项。
- 幂等 5 项。
- 编号数据范围 3 项：编号命中、同名不串单、空编号历史回退、当前仓隔离、范围签名。
- V133→V136 历史升级 1 项：唯一/离职唯一回填、重名/缺档异常、下游透传、历史默认配送方式。
- 自提真实 H2 行为链 1 项：实际执行全新库 134 个迁移到 V136；自提与配送对照订单→出库→发货；派单池只出现配送单；直接提交自提单号被拒绝且不生成调度单、不改派单状态。

### 2. Flutter

```bash
D:/sdk/flutter/bin/flutter analyze
D:/sdk/flutter/bin/flutter test
D:/sdk/flutter/bin/flutter build apk --debug
```

最新结果（2026-10-31，覆盖 V139 收款、V140 交账和屏 19～21 当前工作树）：

- 在 `sales_app/` 目录执行 `flutter analyze`：No issues found。
- 执行 `flutter test`：**164 项全部通过**，含既有模型、JWT、会话、客户/商品/订单、屏 15～18 以及新增交账草稿、模型、服务、屏 19～21 和真实路由测试；覆盖整数分、稳定幂等键、冲突保留草稿、失效草稿、动态差异、筛选分页和确认详情。
- 前一次 `flutter build apk --debug --no-pub` 已构建并安装登录页开发冒烟；本轮交账代码尚未重新构建最终 APK，也未在模拟器验收真实相机、交账或其他业务页面，不能把 164 项测试当作实机验收。

### 3. PC 前端

```bash
npm --prefix frontend run build
```

结果：2026-10-31 最新工作区构建成功，Vite **965 个模块**转换完成，`✓ built in 6.11s`；包含 SALES_APP 角色/菜单、资金账户配置、独立现金交账页和非现金到账确认页。只有既有大 chunk 警告；尚未做浏览器真实配置、交账确认、非现金到账和跨端业务验收。

### 4. 后端全量回归

在 `backend/` 下执行本地 Maven 全量测试：

最新结果（2026-10-31，V140 交账、非现金到账确认及独立来源查询加入后）：**32 个测试类、104 项测试，Failures: 0, Errors: 0, Skipped: 0；BUILD SUCCESS**。其中 `SalesAppReceiptServiceTest` 9 项、`SalesAppFundAccountConfigTest` 3 项、`FinanceSettlementLockGuardTest` 4 项均通过；全部使用隔离 H2。历史 99 项结果保留在第 20 节，不作为当前结果。

V137 前新增/扩展的归属行为测试均使用独立内存 H2，从空库执行全量迁移至 V136：

- `SalesDeliveryTypeFlowTest`：标准销售链、自提 TMS 双拦截、WMS 自动出库及真实拒收入库归属，1 项通过。
- `ArInitOwnershipTest`：应收期初唯一人员解析、空归属保持、重名拒绝且不生成 AR，2 项通过。
- `FlyOrderOwnershipFlowTest`：快速开单审核后销售订单、出库、发货和应收均保存 `业务员一/S001`，1 项通过。
- `FinanceReceiptOwnershipTest`：应收/对账结算、跨人员拒绝、已知与未知来源混合时整单空归属、后台手工实际核销、司机交账定向核销和溢收预收继承，1 项通过（新增混合未知断言后已单独复测）。
- `TmsStoreSettleOwnershipTest`：真实门店结算生成沿发货/应收来源归属的 DRIVER_SETTLE 收款单，1 项通过。

V137 本轮新增 6 项专项测试，均已计入上述 63 项全量结果：

- `ReportSalesmanMigrationTest` 1 项：先真实迁移至 V136 植入历史数据，再升级至 V137；验证唯一姓名补码、重名保持空编号、同名不同编号 DWS 行共存，以及客户账户快照更新后应收 88、预收 22 不变。
- `ReportSalesmanOwnershipTest` 5 项：在真实全量迁移后的独立内存 H2 上执行定义生成的 SQL，不 mock 归属视图。覆盖 AR 沿发货→出库→订单追溯及受限应收报表、客户换负责人不改历史归属、销售 DWD 与默认窗口结果一致、DWS/汇总按编号隔离同名人员、唯一姓名恢复与重名保护、客户账户 `ensureAccount/repair` 同步快照且余额保留。
- `SalesOwnershipExceptionServiceTest` 2 项：历史订单只补编号并保留姓名、解决人/时间/依据留痕、离职员工可候选、重复核对拒绝；客户当前档案与账户同步且余额不变、已有编号不覆盖且异常保持待核对。上述 2 项已计入最新 65 项全量结果。
- `SalesAppUploadControllerTest` 2 项单独通过：可信人员对象路径、独立白名单、空文件/非图片/超限/司机类型拒绝；该测试晚于最近一次 65 项全量回归，须计入下一轮全量结果。

此前新增 `SalesAppDashboardCustomerTest` 2 项，同样在独立内存 H2 从空库执行全量迁移至 V136，覆盖：

- 工作台：编号优先/同名不串、当前仓隔离、已审核订单、实际签收日、部分/全部拒收、跨期退货、未审核/未更新库存不扣、净销售为负、回款/应收/待回款客户及无金额权限置空。
- 客户：本人/NORMAL 客户、他仓与他人单据排除、联系人搜索、今日已/未下单筛选、汇总、最近下单排序、第二页、距离计算、无定位报错和金额脱敏。
- 首次执行发现 H2 不接受 `ORDER BY CASE` 内引用 SELECT 距离别名，已改为直接按经纬度空值决定未定位客户顺序后复测通过；没有跳过距离分支。

### 5. 隔离与未验证边界

- 后端行为/迁移测试均使用独立内存 H2，未删除、清理或直改真实业务库，未运行按单号前缀清真实单据的旧 smoke。
- V137 只对既有 DWS 空编号按唯一姓名补码，正常调度只刷新当天或近期未封单分区；本轮未执行历史 DWS 全量重建。后续必须按受控分区方案处理，不能覆盖已封单定版分区，也不能把迁移或近几天调度表述成历史全量修复。
- 尚未完成 MySQL 行为验证、真实后端与 APP/PC 的联调、PC 浏览器页面验收、逐屏视觉对照、相机/定位/推送和弱网实机验证。最新后端 104 项、Flutter 164 项、analyze、PC 构建及此前 debug APK 雷电登录页开发冒烟是当前工作树/历史冒烟结果，不替代真实业务、视觉和实机验收。
- 初次自提测试因 `TmsNotifyService` 测试导入包名写错而编译失败，改为实际的 `com.erp.tms.service.TmsNotifyService` 后通过；该失败不是业务测试失败。

### 6. 订单、多单位与销售 APP 联合回归（2026-10-31）

在 `backend/` 下执行：

```bash
/c/Soft/apache-maven-3.9.16/bin/mvn -o \
  -Dtest=SalesMultiUnitOutboundFlowTest,SalesDeliveryTypeFlowTest,SalesAppOrderCreateTest,SalesAppOrderQueryTest,SalesAppDashboardCustomerTest,SalesAppGoodsServiceTest,SalesAppReceivableServiceTest test
```

结果：**20 项通过，0 失败、0 错误，maven_exit=0**。

- `SalesMultiUnitOutboundFlowTest` 4 项：人工预填/创建/编辑/审核、WMS 下放/实拣/自动出库、旧订单换算率快照，以及拒收 1 箱成本 120、编辑 0.5 箱后回库/扣回 12 瓶。
- `SalesAppOrderQueryTest` 3 项：本人当前仓归属/筛选/状态计数、历史改派与重名保护、配送/自提时间线、按品退货与回款聚合、递归金额脱敏。
- `SalesAppOrderCreateTest` 4 项、`SalesAppDashboardCustomerTest` 3 项、`SalesAppGoodsServiceTest` 2 项、`SalesDeliveryTypeFlowTest` 1 项均通过。
- `SalesAppReceivableServiceTest` 4 项：本人当前仓和客户双匹配、未收/逾期/出库日期、筛选分页、越权与异常 AR 排除、金额权限及历史空编号重名保护，以及 SETTLING 占用单号、不可重复选择和汇总余额保留。首次执行因数据范围目标漏声明仓库列而默认拒绝，补仓库维度后复测通过。
- 测试均使用独立内存 H2 和全量 Flyway，未触碰真实业务库。
- V138 结算锁专项及既有收款归属回归共 6 项先行通过；屏 15 应收锁状态加入后执行 `/c/Soft/apache-maven-3.9.16/bin/mvn -o -q test` 并核对 Surefire 报告：**30 个测试类、91 项测试全部通过，0 失败、0 错误、0 跳过，maven_exit=0**。该结果覆盖订单、多单位、应收选择及当前结算锁工作树。

## 三、下一步（按当前纵向切片）

1. 完成工作台、客户、开单、订单查询的真实后端 + APP + PC 联调；继续真实定位、拨号/导航、高级筛选和客户地图。历史 DWS 受控分区重建和历史异常核对入口仍需真实环境验证。
2. 批二已在 V139/V140 落地收款、独立现金交账、PC 非现金到账确认、严格定向核销及资金/客户账户流水；下一步完成差异授权处理、收款作废、悬挂锁巡检/授权强制解锁和按单/按品退货，退货写接口接统一幂等。不得把 TMS FIFO 兜底当作 APP 定向确认，也不得把交账驳回误解为解除应收锁。
3. 批三拓店、档案变更、轻量拜访、四口径业绩、消息和个人中心。
4. 每个切片同步更新追踪矩阵、本记录和必要的 PRD 流程说明；未通过真实业务和视觉验收的项目不得标“已完成”。

---

## 四、客户动作、拜访计划与真实单次定位补齐（2026-11-01）

### 1. 客户 360 与计划编辑

- 客户 360 的电话、系统地图导航、档案纠错、签到、拜访记录、变更/拓店申请及常购再买均接真实目标；无电话或有效坐标时明确提示，不再展示无业务结果的禁用动作。
- 常购再买只恢复商品、本次可售单位和合理初始数量；进入选品后重新取价、验单位与库存，不把近 90 天累计数量或历史均价带入新订单。
- 拜访计划编辑只提交 PENDING 明细，已签到/已完成明细由服务端保留；后台 ADMIN 代建计划在 APP 只读。按日期持久化稳定幂等键，顺序保存，失败保留草稿，成功才清理。
- 首页并行加载工作台、最近订单、今日计划及未读数后，路由集成夹具同步补齐响应，避免顺序响应错位掩盖真实页面问题。

### 2. 签到/离店真实定位与弱网同键回放

- Android 原生定位适配器透传真实经纬度、精度及原生 timestamp；timestamp 缺失时明确失败，不用 `DateTime.now()` 伪造采集时间。只在用户主动签到、离店或维护坐标时单次定位，不采集轨迹。
- 签到与离店均在首次定位后立即把定位快照与 `client_request_id` 一并写入草稿。服务失败或结果不明后的用户重试复用同一份坐标/精度/采集时间，不重新定位造成“同键不同载荷”；成功后才清同键草稿，旧草稿缺少采集时间时重新定位。
- 新增 `V149__sales_visit_checkout_location.sql`，独立保存 `leave_longitude/leave_latitude/leave_accuracy/leave_reference_time`，不覆盖签到定位。
- `SalesVisitRecordService.checkout` 要求完整离店经纬度和采集时间，校验坐标范围，拒绝半坐标、脱离坐标的精度、(0,0) 及空/超长采集时间；保存四个 leave 字段。既有本人归属、VISITING/COMPLETED 重放、结果/真实单号、照片参数与计划联动不变。
- 拜访记录后端输出统一驼峰键，Flutter 模型保留蛇形回退以兼容旧响应。

### 3. 本轮回归修复

- 财务：批量强制解锁先整批只读预检，再逐笔解锁和写日志，避免部分回滚后残留误导日志；修正撤销/越仓/幂等测试夹具。
- 退货：商品查询改显式 RowMapper，退货 AR 从申请明细 JOIN 行税率；WMS 收货将 `qualified_qty=NULL`，恢复“未复检按实收”语义。未放宽超退、单位或权限校验。
- 消息/业绩/个人中心：修复账户金额千分位、Top5 订单额货币符号、改密校验文案；测试修复时间桶、懒加载视口、异步路由与剪贴板宿主，不删除业务断言。
- 拜访：修复参数列 `param_key`、H2 日期/字符串转换、计划归属检查顺序及源单快照归属。

### 4. 准确验证记录

- 后端专项：财务 12/12；退货 12/12；拜访最新 `SalesVisitRecordTest` 6/6 与计划 6/6；客户后端最终结果另待合并全量确认。
- Flutter 专项：客户 360 + 订单会话 28/28；退货 29/29；消息/资料/业绩/我的 32/32；订单页面 19/19；签到/离店定位、原生定位与计划编辑合计 11/11。
- 2026-11-01 最新 Flutter 全量：**321/321 通过**，`flutter analyze` 无问题。该数字含 1 个遗留调试测试，调试文件已删除；删除后的正式全量数须在下一次回归重新确认，不直接把 321 写成最终交付数。
- 最新 PC `npm run build` 通过，972 个模块完成构建。
- 上述专项和全量结果不替代最新后端全量、MySQL、真实跨端业务、逐屏视觉和实机验收。订单改撤仍在补齐，APK 最终构建与雷电业务验收尚未完成。

## 五、应收客户码、客户后端与定位草稿修复（2026-11-01）

### 1. 应收客户码真实定位

- 屏 15 原“扫客户码”禁用占位已改为可用入口，复用 `BarcodeInputController`，支持 USB/蓝牙 HID 扫码枪和手工客户编码；页面明确当前版本不调用相机，不伪装相机扫码能力。
- 输入编码后调用真实 `POST /sales/app/ar/page`，由服务端校验本人、当前仓、客户归属和数据范围；成功后重新定位客户应收，失败保留弹层并显示真实错误，不用本地客户名匹配代替权限校验。
- 应收页面与扫码输入联合 **23/23** 通过，覆盖真实请求过滤条件、成功定位、归属失败和 HID 缓冲边界。

### 2. 客户后端修复

- 修复测试替身对 MyBatis-Plus `MPGENVALn` 参数键误按列名取值的问题，未放宽生产校验；修正夹具中缺照片 objectKey、客户种子数和跨归属申请人身份。
- 新增 `V148__base_customer_change_apply_store_photo.sql`，补齐档案变更申请头表 `store_photo_url`；不改历史 V143。
- 数据范围 SQL 使用 H2/MySQL 均支持的 `CAST(? AS CHAR)`；客户档案变更审核后的 `after_json` 改为回写后重新读取的真实快照，不再保存回写前快照。
- 客户相关后端 **18/18** 通过；子任务当次全量 **189/189** 通过。并行修改仍在继续，最新后端全量以稳定后的主线程回归为准。

### 3. 档案变更定位与草稿语义

- 拓店/档案变更生产路由均已显式注入 `NativeVisitLocationGateway`，只在用户主动获取/重采坐标时单次定位；旧 `UnavailableVisitLocationGateway` 只保留为无能力测试/降级边界。
- `CustomerChangeDraft` 新增 `locationTouched`，区分“未修改定位”和真实定位变更。修复原档案与当前都无定位时 NaN 比较造成的恒变更、只改联系人冷恢复后丢失原定位，以及只填说明被当成可提交变更的问题。
- 拓店和档案变更重新定位失败不再清空已保存/原档案坐标，并独立展示权限或服务关闭等真实错误；失败不等于用户要求清除定位。
- 新增客户定位草稿 **4/4** 通过，与应收联合 **14/14** 通过，`flutter analyze` 无问题。本轮前 Flutter 全量 **322/322** 通过；新增修复和并行订单改动后的最终全量仍须重跑，不沿用旧数字宣称完成。

## 六、真实跨端联调、订单改撤与消息生产链收尾（2026-11-01）

### 1. 启动权限元数据与登录真实契约

- 客户申请审核权限统一为 `sales.customer_apply.view/audit/reject`，拜访计划管理统一为 `sales.visit_plan.view/edit`，与 `MenuConfig` 的菜单归属一致；PC 页面和 API 同步修改。此前错误前缀会使 `PermissionRegistry.syncOnStartup()` 强校验失败并阻断整个后端启动。
- 修复编译产物时间戳看似最新、class 常量仍为旧权限码的问题：强制重编译后用 `javap` 核实，再以真实启动日志确认权限同步完成，未仅凭源码判断运行产物。
- `SalesAppAuthService` 改为读取 `AuthSupport.warehouses()` 的真实驼峰键 `warehouseId/warehouseCode/warehouseName/isPrimary`；专项测试 helper 同步修正，不再用错误蛇形键模拟契约。多仓先选仓、两仓分别签发 token 和越仓隔离已在真实跨端脚本验证。

### 2. 订单改撤与共享行为变化

- 抽取 `SalesOrderUpdateService`，APP 改单/撤单与 PC 共用状态机、权威重取价、库存锁调整和幂等；详情 `allowedActions` 使用 `{code, enabled, reason}`，动作包含 `COPY/EDIT/CANCEL/CHANGE_OR_CANCEL`。
- **共享行为收紧**：已有出库单或发货单时，PC 与 APP 均拒绝关闭订单，不再沿用旧 PC 的较宽松关闭行为；最终 PC 回归必须覆盖这一变化。
- 跨端脚本已验证 PENDING 改单为 3 箱、金额由 68 变 102、PC 同单一致、撤单释放库存，以及 APPROVED 后禁止编辑；脚本断言读取真实 `enabled` 字段，不再因读取不存在的 `allowed` 产生负向假通过。

### 3. 消息生产事件与失败真实性

- 拓店和档案变更审核通过/驳回、PC 拜访计划催办、交账确认/驳回、非现金到账确认、退货实际入库及财务审核均接入真实 SALES_APP 站内消息；业务关联使用真实 ID，重复终态不重复通知。
- 事务内统一使用 `notifyAfterCommit()`：主业务回滚不留消息、不提前推送；通知或推送失败不回滚已提交主业务。PC 催办不属于可静默失败的附带事件，消息未落库时明确报「站内消息发送失败」，不再返回 `notified=true` 假成功。
- 修复 SELF 数据范围误伤：H2 MySQL 模式把裸 `CHAR` 解析为 `CHAR(1)`，会将 `S001` 截成 `S`；改为 `CAST(? AS CHAR(32))`，业务员维度使用编码匹配与空编码唯一姓名回退。本人/范围内计划可催办，越权仍拒绝。第五节历史记录中的裸 `CHAR` 写法以本节修正为准。
- 设备 Token、推送状态及第三方推送服务接口不等于推送 SDK 已完成实机验收；无真实第三方推送配置时不得宣称线上推送已到达。

### 4. 退货负向应收的移动余额口径

- 实际退货财务审核写入的负向 `fin_ar.source_bill` 是退货申请单号，不是销售发货单号。原业绩查询只经 `sales_receipt` 推导仓库，导致负向 AR 被当前仓条件漏掉。
- `SalesAppPerformanceService.arBalance()`、`SalesAppDashboardService.arTotals()` 同步增加 `sales_return_apply` 回退，以 `COALESCE(r.warehouse, ra.warehouse)` 做硬仓库条件和数据范围；工作台待收客户编码同步回退。
- `SalesAppCustomerService` 客户列表 AR 子查询改为发货单/退货申请双 LEFT JOIN，以退货申请客户编码和仓库补齐归属；逾期金额仍只统计 `unreceived_amount > 0` 的正向逾期应收，不让负向退货冲小逾期口径。
- 收款前可选应收仍只取正向销售发货 AR，不把负向退货 AR 加入收款选择或放开 `requireOpenForRegistration()`。
- 新增专项覆盖：当前仓退货负向 AR 冲减首页、业绩和客户余额，其他仓退货不计入，首页与业绩一致。主线程专项联合 **22/22** 通过（含登录、首页/客户和业绩）。

### 5. 专用隔离夹具与真实跨端结果

- 新增 `development/06-testing/scripts/sales-app-e2e-fixtures.sql` 和 `sales-app-e2e.mjs`。脚本必须显式设置 `SALES_APP_E2E_ISOLATED=YES`，拒绝 8080；使用全新绝对路径 H2、独立端口和专用人员/仓库/客户/商品/账户夹具，不删除或清理任何真实业务单据。
- 运行期使用 RunScript 写文件库时，隔离后端和 RunScript 均带 `AUTO_SERVER=TRUE`；H2 工具字符集参数采用 `-options CHARSET 'UTF-8'`。后端以直接 Java 进程运行，避免 Maven 外壳停止后遗留子进程。
- 首轮真实执行发现 3 个失败：两个脚本契约/时点问题及上述负向 AR 查询缺陷；未放宽生产规则或修改正确期望值来掩盖失败。
- 修复后在 **全新 f 隔离库、18083 端口**完整复跑：**84 通过，0 失败**。订单 `XSDD202611010002`、应收 `AR202611010001`、退货 `XTSQ202611010002`；真实覆盖选仓、越权、权威价格/身份/仓库、开单改撤幂等、出库签收、现金交账、非现金到账、定向核销、消息、轻拜访、业绩、按品撤回、按单退货、实际入库及负向应收。最终余额严格验证为 `68−20−10−34=4`。
- 退货审核守卫分别验证：PENDING 阶段先被「仅已确认」拦截；CONFIRMED 但未实际入库时必须被「尚未入库」拦截，不能用在错误阶段得到的拒绝代替未入库守卫。

### 6. Android 联调边界与后续门槛

- Android 联调清单已允许局域网 HTTP 明文，生产必须改 HTTPS 并收紧策略；当前主机 WLAN IPv4 为 `192.168.3.16`。APK 应注入准确 `API_BASE`，release 仍使用 debug signing，只能称测试安装包。
- 跨端 84/0 不替代 MySQL 实库、38 屏/12 弹层视觉、定位/相机/HID/弱网/权限和第三方推送实机验收。稳定三端全量、最终 APK 安装及其实机结果另行记录，未完成前不宣称整体上线或生产交付。

### 7. 合并后稳定回归（主线程）

- 后端 `mvn -o test`：**216 项，0 失败、0 错误、0 跳过，BUILD SUCCESS**；包含新增负向 AR 2 项和消息生产/事务语义测试，不沿用子任务 214 项的旧时点数字。
- Flutter `flutter test`：**336/336 通过**；随后 `flutter analyze`：**No issues found**。
- PC `npm run build`：成功，Vite 完成 **972 个模块**转换。
- `git diff --check` 无空白错误；`git grep` 对 `backend/frontend/sales_app/docs/development` 检查未发现 `<<<<<<<` 或 `>>>>>>>` 冲突标记。
- 上述为当前未提交工作树的稳定自动化结果，不包含 MySQL、视觉、实机和生产签名结论。

## 七、退货进度、收款入口与按品选品真实页面契约修复（2026-11-01）

### 1. 实机发现的问题与源码修复

- 在隔离 g 库、18084 后端和雷电模拟器上完成按单退货真实申请与撤回：生成 `XTSQ202611010003`（联调客户一、联调饮用水 1 箱、¥34、原因破损），随后由 PENDING 撤回为 CANCELLED；实收数量/金额始终为 0，未伪装实际入库，也未扣减业绩。截图与操作证据保存在该隔离运行目录 `screenshots/`。
- 退货进度实机出现「全部 0 / 系统繁忙」，后端日志明确为请求不存在的 `/sales/app/return/records`。修复为进度与我的退货统一调用真实 `/sales/app/return/page`，状态计数改读真实 `PageResult.summary.statusCounts`，不再从顶层读取。
- 待审核申请创建时后端 `return_qty/return_amount` 等于应退申请值，不是实际入库值；详情标签由「已退数量/已退金额」改为「应退数量/应退金额」，实收继续只读 `inboundQty/inboundAmount`。
- 工作台快捷「收款」不再进入普通客户地图，改为「选择收款客户 → 该客户应收」；复用真实客户选择器并新增 `/receipt/customer` 路由，客户编码做 URI 编码。
- 修复退货「进度」及收款/交账「记录」按钮因默认内边距产生竖向换行；收款账户同名时不再显示「微信·微信/现金·现金」；收款记录摘要移除误导性的「提交」后缀，详情登记时间改为秒级普通日期时间。
- 按品退货实机出现「客户与分类已加载，但共 0 个商品并提示请先选择客户」。根因是 Flutter `goodsPage()` 把 `customerCode/keyword/categoryNames/brandNames/inStock` 放在请求顶层，而后端 `PageRequest` 只从 `filters` 读取；分类接口使用独立 Map 因而正常。现所有商品分页条件统一放入 `filters`，后端业务规则不变。
- 本轮同步修正曾把错误 URL、错误 JSON 层级和错误请求体固定为正确答案的 mocked tests；真实 E2E 补充退货进度 page 与 `summary.statusCounts` 两项断言。原脚本已有按品商品页真实 `filters` 请求，证明后端契约无需新增兼容别名。

### 2. 本轮自动化结果与尚待复验项

- 退货服务与页面专项：**47/47 通过**。新增/加强断言覆盖真实进度端点、summary 计数、应退语义、商品分页 `filters.customerCode`，以及草稿恢复后商品正常返回且不再显示「请先选择客户」。
- 首页、收款、退货组合回归：**48/48 通过**；覆盖快捷收款选客路由、账户文案、记录按钮单行和记录时间。
- 上述第一轮修复随后已完成 analyze、release APK 构建安装，并在新 APK 看到按品商品、退货进度和快捷收款真实页面；改价原因漏接及第二轮复验结果见第八节。未看到的其他页面不以旧截图或 mock 通过代替实机验收。
- 本轮没有修改后端源码，也没有更改实际退货、财务核销或业绩规则；未在 g 库重跑固定幂等键 E2E，未清理任何业务数据。

## 八、按品退货改价原因回读与实机契约复验（2026-11-01）

### 1. 服务端已有字段的 Flutter 漏接修复

- 实机提交 `XTSQ202611010004` 后，确认页已显示调整原因，但详情不显示。核查后端创建 SQL 和详情查询，`price_adjust_reason` 均已持久化并以 `priceAdjustReason` 返回，因此不需要改库或重启后端。
- Flutter `ReturnDetailItem` 补充 `priceAdjustReason` 解析，退货详情在「行原因」后增加「改价原因」；模型、Widget 和真实 E2E 均补充字段断言。E2E 的按品申请使用改价 ¥33 和原因「联调按品改价」，服务端详情必须回读同一原因。
- 同步修正退货分页模型测试仍把 `statusCounts` 放顶层的旧 fixture，改回真实 `summary.statusCounts` 结构；修正后模型、服务、页面组合专项 **61/61 通过**，`flutter analyze` 为 **No issues found**。

### 2. 最新 APK 与实机证据

- 使用 `API_BASE=http://192.168.3.16:18084/api` 构建 release APK（55.0MB），通过 ADB push + `pm install -r` 安装；雷电 `emulator-5554` 的 `lastUpdateTime=2026-11-01 09:25:19`。该包是联调测试包，不是正式签名生产包。
- 退货进度实机显示「全部 4 / 待审核 1 / 审核通过 1 / 已确认 0 / 已驳回 0」，四条真实申请均可见且显示「已加载全部 4 条」，不再请求不存在的 `/records`。
- `XTSQ202611010004` 详情实机确认：PENDING、按品退货、2 箱、申请/应退金额均 ¥66、实收数量/金额均 0；明细单价 ¥33，展示「行原因：破损」「改价原因：E2E_PRICE_ADJUST」和秒级提交时间 `2026-11-01 09:09:42`。该单仍待审核，未实际入库、未扣业绩；截图 `30-return-progress-fixed.png`、`31-return-price-adjust-reason.png`。
- 工作台「收款」实机进入「选择收款客户」，选择联调客户一后进入该客户应收；页面显示正向应收合计 ¥38，唯一应收 `AR202611010001` 已被 `SK202611010003` 占用为「结算中」，不可重复收款。此次只读核验未提交新收款；截图 `32-home-receipt-customer-ar.png`。
- 36 个手机业务屏、其余弹层、原生设备能力、两个 PC 后台页和全新库最终 E2E 仍未全部完成，不能据此宣称整体验收或生产交付。

## 九、全新库端到端、退货组合筛选与切仓导航修复（2026-11-01）

### 1. 全量自动化与全新隔离库真实 E2E

- Flutter 在第八节修复后完成 **381/381** 全量测试；本轮新增 2 条真实 GoRouter 切仓导航回归后达到 **383/383**，`flutter analyze` 为 **No issues found**。
- PC 前端 Vite 构建 **972 modules transformed**，7.90 秒完成；后端全量 Maven 测试首次 **224 项，0 失败、0 错误、0 跳过**，随后退货 SQL 修复后的全量任务同样以 **BUILD SUCCESS / exit 0** 结束。
- 使用全新隔离 i 库、18085 后端执行 `SALES_APP_E2E_ISOLATED=YES` 的真实 E2E，结果 **107 通过、0 失败**。最终订单 `XSDD202611010002`、应收 `AR202611010001`、退货 `XTSQ202611010002`，应收余额严格校验为 ¥4。h 库因已有固定幂等键数据且中途暴露 SQL 缺陷，没有复库重跑；i 库同样不复用于下一轮固定键完整 E2E。
- 上述均不涉及真实 8080 库，不清理真实单据，也不代表 MySQL、第三方推送、正式签名或全部实机视觉已经验收。

### 2. 退货组合筛选 SQL 缺陷与回归

- 全新 h 库 E2E 在 `/sales/app/return/page` 的 `filters={status:APPROVED, returnMode:BY_BILL}` 请求上报 H2 `Parameter "#7" is not set`。根因是列表在 `baseWhere()` 返回的同一个 `StringBuilder` 上追加状态条件，而状态计数复用的参数列表没有对应参数。
- `SalesAppReturnService.page()` 现复制 base SQL 后再追加列表状态，计数仍使用未污染的 base SQL/参数；`SalesAppReturnFlowTest` 增加状态 + 方式组合筛选、记录和 `summary.statusCounts` 回归。专项 **13 项，0 失败、0 错误**，修复后的 jar 已重新打包并用于 g/i 隔离后端。
- 修复后的 g 库 APP 实机依次点击「审核通过」和「按单退货」，只显示 `XTSQ202611010002`、金额 ¥34、「已加载全部 1 条」；类型内计数为全部 2、审核通过 1，无「系统繁忙」或参数错误。截图 `39-return-progress-before-filter.png`、`40-return-progress-combined-filter.png`。

### 3. 默认地址、收款交账与业绩实机证据

- 确认订单只添加 1 瓶、未提交，真实默认地址显示「上海市上海市黄浦区联调路 1 号」，当前仓联调一号仓、人员编号 E2ES001；随后清空未提交购物车。截图 `33-order-confirm-default-address.png`。
- 交账记录真实显示 `JZ202611010002` 待确认、`JZ202611010001` 已确认；收款记录共 3 条。`SK202611010003` 详情显示现金账户且不重复，登记时间为秒级 `2026-11-01 07:52:39`。截图 `34-receipt-detail-time-account.png`。
- 业绩页净销售 ¥34 = 签收销售 ¥68 − 实际退货 ¥34；订单额 68、回款 30、应收 4，客户 Top5 与商品 Top5 均有真实数据。个人资料显示工号 E2ES001、手机号、部门、职位、仓库和角色；改密表单可打开但未提交；指纹区域如实提示「设备没有指纹硬件」，收款账户显示现金和微信配置但未伪造到账结果。截图 `35-performance-summary.png`。

### 4. 切仓 GoRouter 空栈修复与最新 APK

- 实机从「我的」通过整栈 `go('/warehouse')` 进入切仓页，服务端成功切到联调二号仓后却报 `GoError: There is nothing to pop`。原因是成功和顶部返回仍调用 `pop()`，但整栈进入没有可 pop 的上一页。
- `warehouse_page.dart` 现切仓成功明确 `go('/home')`，切仓模式顶部返回明确 `go('/mine')`；新增 `warehouse_navigation_test.dart`，分别覆盖根路由进入时返回和模拟真实登录响应后的成功切仓，断言落点及无异常。
- 重新构建并安装 55.0MB release 联调包后，实机从联调二号仓验密切回联调一号仓，正常进入工作台，净销售恢复 ¥34；再次进入切仓页并点顶部返回，正常回「我的」，两处均未再出现 GoError。截图 `36-after-warehouse-fix-install.png`、`37-warehouse-switch-success-home.png`、`38-warehouse-back-to-mine.png`。
- 当前 APP 会话已恢复联调一号仓。以上截图统一位于 `development/06-testing/runtime/sales-app-e2e-20261101-g/screenshots/`；继续完成剩余手机屏/弹层、原生能力和 PC 页面验收，不能提前记为整体完成。

## 十、未来签到、消息返回与客户真实页面复验（2026-11-01）

### 1. 自动化与最新联调包

- 新增未来日期签到限制及 2 条消息 GoRouter 返回回归后，消息/拜访专项 **25 项通过**；Flutter 全量实测 **386/386**，`flutter analyze` 为 **No issues found**。
- 重新构建 55.0MB release 联调包，注入 `API_BASE=http://192.168.3.16:18084/api`，已通过 ADB 覆盖安装到 `emulator-5554`。该包使用测试签名并连接 g 隔离库，不是生产发布包。

### 2. 未来日期不再提供当天签到

- 实机发现未来日期的 PENDING 明细也显示「签到」。后端 `checkin()` 始终关联当天计划，无计划会自动补当天 SELF 明细，因此未来按钮会写错业务日期，不是单纯视觉问题。
- `visit_plan_page.dart` 现在仅 `_selectedDay == 0` 时给待拜访明细提供签到入口；`visit_plan_page_test.dart` 新增明日计划无签到按钮回归。
- 最新 APK 中明日联调客户二仍为「待拜访」且无「签到」，截图 `48-visit-plan-tomorrow-no-checkin.png`。随后从真实客户列表把客户二加入今天，今日计划变为 2 家、已完成 1、待拜访 1、完成率 50%，当天明细仍显示「签到」，截图 `58-visit-plan-today-checkin-retained.png`。
- 明日备注 `E2E%20tomorrow%20visit%20plan` 是此前 `adb shell input text` 把 `%20` 作为字面文本输入的隔离夹具内容，不是 APP 或后端 URL 解码缺陷。

### 3. 消息中心与详情返回修复

- 从退货消息进入真实退货详情再返回后，消息详情没有顶部返回箭头；消息中心从首页 push 进入时同样缺少显式返回。已分别为详情和列表增加返回：有上一页时正常 pop；推送深链把详情作为根页面时回 `/messages`，消息中心根页面回 `/home`，不对空栈 pop。
- `message_test.dart` 新增根深链逐层回消息中心/工作台，以及「消息列表 → 消息详情 → 关联订单 → 消息详情 → 消息列表」真实 GoRouter 回归。
- g 库实机打开退货审核消息，详情显示已读和「查看关联单据（退货）」；进入 `XTSQ202611010002` 后可依次返回消息详情、消息中心，再返回工作台。截图 `49-message-center-back-visible.png`、`50-message-detail-back-visible.png`、`51-message-detail-returned-to-center.png`。

### 4. 客户列表、地图、360 与系统能力实机证据

- 客户列表真实显示 2 家客户：客户一欠款 ¥4、本月 ¥68、已定位；客户二无欠款、本月未下单、已定位。编码搜索 `E2EC001` 只返回客户一并联动计数，「未拜访」筛选只返回客户二。客户二通过列表「加入今日拜访」真实保存并收到服务端成功结果。截图 `52-customer-list-real.png`。
- 地图显示 2 家门店，客户一为已下单红色图钉、客户二为未拜访蓝色图钉；点击客户二图钉显示真实联系人、电话、最近下单和欠款浮卡，并可进入客户 360。截图 `53-customer-map-real-pins.png`、`54-customer-map-real-card.png`。
- 客户二 360 回读 E2EC002、联调业务员、手机号、应收/逾期/信用/预收、常购与最近往来空态。截图 `55-customer-360-real.png`。
- 电话按钮通过 Android `ACTION_DIAL` 打开系统电话组件并带入 `13900000102`，未直接呼叫；雷电当前由联系人组件展示号码，不能据此宣称真实电话呼叫已验收。截图 `56-customer-system-dialer.png`。
- 导航传入真实坐标后，模拟器因没有地图应用显示「设备没有可用的地图应用，无法导航」，未伪造打开成功。截图 `57-customer-navigation-no-map-handler.png`。安装地图应用后的外部导航、其余高级筛选/弹层和更多客户 360 数据仍待继续验收。

## 十一、客户高级筛选与真实单次定位距离排序（2026-11-01）

- 高级筛选弹层已实机验证：选择「本月已下单」后预览从「查看结果（2）」变为「查看结果（1）」；应用后列表和地图均只剩 1 家，重置恢复 2 家。截图 `59-customer-filter-sheet.png`。
- 实机发现「离我最近」只提交 `sort=DIST`，没有调用原生定位，后端因缺少经纬度返回「距离排序需要当前定位」。这不是权限本身的问题，单纯授予权限也无法修复。
- `customers_page.dart` 已改为仅在用户主动点击「离我最近」时调用一次 `NativeDeviceService.getCurrentLocation()`，校验原生采集时间后把真实经纬度放入筛选；定位拒绝、服务关闭或失败时保留原排序和原列表，不发缺少坐标的距离查询。搜索、快捷/高级筛选及地图沿用本次排序定位点；切回最近下单会清除定位点，再次选择距离排序才重新单次定位。
- `customer_test.dart` 新增「定位成功后提交真实坐标」与「定位拒绝时不发距离查询且保留原列表」两条 Widget 回归，客户专项 **12/12 通过**，修改文件 `flutter analyze` 无问题。55.0MB 联调 APK 已重新构建并覆盖安装到 `emulator-5554`，仍连接 g 隔离库、使用测试签名。
- 模拟器授权后，用雷电控制台设置两个已知系统定位点分别复验：定位点在客户一附近时顺序为客户一（0.0km）→客户二（0.1km）；移到客户二附近、切回最近下单再重新选择距离排序后，顺序变为客户二（0.0km）→客户一（0.1km）。截图 `60-customer-distance-sort-near-first.png`、`61-customer-distance-sort-near-second.png`。这是模拟器系统单次定位链验证，不等同于真实手机 GPS 硬件验收。
- 权限拒绝/永久拒绝、系统定位关闭、超时和真实手机定位精度仍需分别做设备边界验收；本轮未把这些未执行项记为通过。

## 十二、拓店跨端审核、鉴权照片与独立驳回闭环（2026-11-01）

### 1. PC 本地照片与审核详情刷新修复

- 拓店审核页发现本地 `/uploads/**` 照片不能直接交给普通 `<img>`：该资源经过 `JwtAuthFilter`，无 Bearer 会返回 401；旧数据还可能保存为 `/api/uploads/**`。
- 新增 `frontend/src/components/AuthenticatedAsset.vue` 并接入 `AdminCustAudit.vue`：本地 `/uploads/`、`/api/uploads/` 使用 ERP Bearer 经 `getBlob()` 读取后生成 ObjectURL，兼容已有 context-path 且不重复补 `/api`；外部 HTTP(S) 对象存储直链不发送 ERP 令牌。组件以 generation 防止旧请求覆盖新图，并在卸载时撤销 ObjectURL。该组件也已接入档案变更前后照片，跨端验收结果见第十三节。
- 修复驳回后详情抽屉仍可能保留待审核状态的问题：`refreshAfterApplyAction(applyId)` 现在接收本次实际操作 ID，通过、驳回各自传入，不再固定用通过弹层的 ID 判断。
- PC 构建实测 **974 modules transformed、✓ built in 7.72s、build_exit=0**，日志 `frontend-build-authenticated-asset.log`。本轮未改后端或 Flutter，未重打后端 jar 或 APK，也未重跑 Flutter 全量测试。

### 2. 审核通过与正式建档

- 独立 g 库（18084）、PC 5174 和雷电 `emulator-5554` 上真实完成 `CAPP202611010001`（applyId `CACCEACF81150E`，门店 `E2E New Store 1101`）的 APP 提交、PC 详情、鉴权照片、审核通过和 APP 回读。
- PC 照片请求返回 `200 image/jpeg`，Blob 图片真实显示，原始尺寸 887×1920；2026-11-01 13:46:54 审核通过后生成正式客户 **K000001**，APP 客户详情接口回读同一编码和名称。截图 `70-pc-customer-apply-list-pending.png`～`72-pc-customer-apply-approved.png`。
- APP 列表和详情显示已通过及 `K000001`；审核消息 `SNFD74DFCA0EF6` 的 `CUSTOMER_APPLICATION / CACCEACF81150E` 回链进入申请进度。截图 `74-app-customer-apply-approved-list.png`～`79-app-audit-message-business-link.png`。正式客户后续已在 PC 列表（截图 94）及 APP 客户列表/客户 360（截图 103、104）补验。

### 3. 独立驳回、原因必填与不建档

- 另用 APP 表单真实提交 `CAPP202611010002`（applyId `CA4EBA7313F0F3`，门店 `E2E Reject Store 1101`），不复用已通过申请充当驳回用例。
- PC 空原因点击确认驳回显示「请填写驳回原因」，申请仍为待审核；填写「门店资料不完整，请补充实际经营证明后重新提交」后成功驳回。列表和已刷新详情均显示完整原因，详情不再提供通过/驳回按钮。截图 `80-app-reject-application-submitted.png`～`83-pc-customer-rejected-detail.png`。
- APP 持久回读 `REJECTED`、完整原因和空客户编码；按门店搜索正式客户总数为 0。驳回消息 `SN0FE26EA34479` 打开后变已读，业务回链返回申请进度并显示该驳回记录。截图 `84-app-customer-apply-rejected-list.png`～`88-app-reject-message-business-link.png`。
- 两条 PC 浏览器验收脚本的浏览器异常数组均为空，结果分别保存为 `pc-customer-audit-result.json`、`pc-customer-reject-result.json`。

### 4. 验收边界

- 上传的「门店照片」实际是 APP 表单测试截图，不是实际门店摄影，不能据此宣称相机或真实门店拍摄已验收。
- APP 已打开的申请详情使用一次性详情数据，PC 审核期间不会实时刷新；本轮通过关闭详情、下拉刷新列表、重新打开取得新状态。待审核文案「结果出来后此处自动更新」不得解释为弹层内实时自动更新，后续需修正文案或补充真实刷新交互。
- Edge headless + CDP 的真实浏览器操作不等于所有 PC 分辨率和弹层均已视觉验收；真实相机、其余原生边界及最终全量回归仍未完成。档案变更跨端结果见下节。

## 十三、档案变更审核回写、独立撤回与跨端显示修复（2026-11-01）

### 1. PC before/after 与审核通过真实闭环

- 修复 PC 档案变更详情只显示「快照字段无差异」：`SalesVisitAdminService.changeDetail()` 现在只移除提交载荷 `payloadJson`，保留只读 `beforeJson/afterJson`；`summaryOf()` 补充经纬度比较，定位变化不再从列表摘要漏掉。
- 独立 g 库真实申请 `CAA860955B0160`（正式客户 `K000001`）在待审期间保持原联系人 `Owner 1101`、原定位 `121.475/31.2314` 和原地址 `E2E Address 1101`。PC 详情真实显示联系人、定位、地址前后值及两张本地鉴权照片，两次图片请求均为 `200 image/jpeg` 且 `naturalWidth > 0`；截图 `94-pc-new-customer-in-master-list.png`～`96-pc-customer-change-before-after-photos.png`。
- PC 点击「审核通过/确认通过」后，列表和详情均为已通过；APP 回读联系人 `Owner1101Changed`、定位 `121.48/31.24`、地址 `E2EAddress1101Changed`，客户名称、手机号、业务员归属和信用额度未随申请改变。APP 客户列表及客户 360 已显示回写后数据；截图 `97-pc-customer-change-approved.png`、`103-app-customer-list-approved.png`、`104-app-customer-360-approved.png`。
- 浏览器异常数组为空，结构化结果保存为 `pc-customer-change-result.json`。该用例只证明五类白名单字段回写，不允许名称、价格组、信用、账期或归属夹带修改。

### 2. 独立消息深链、原照片与 APP 布局

- 档案变更审核消息继续归类为 `notifyType=CUSTOMER_APPLICATION`，但使用独立 `linkType=CUSTOMER_CHANGE`，点击「查看关联单据（档案变更）」进入 `/customer-change/list`，不再误进拓店申请进度。消息列表和详情的图标也按该深链选择编辑图标，分类仍显示「客户申请」；截图 `99-app-approved-message-list.png`～`102-app-change-approved-detail.png`、`110-app-change-message-edit-icon.png`。
- 客户详情后端 RowMapper 和 Flutter `CustomerDetail` 补齐 `storePhotoUrl`；档案变更页优先使用详情返回的原门店照片，不再只依赖路由参数。拍照、相册、清除三按钮改为等宽弹性布局，解决窄屏横向溢出；截图 `105-app-change-original-photo-loaded.png`。
- 审核时间不再复用带「提交」后缀的默认格式。冷启动后重新打开 `CAA860955B0160`，提交时间保留「提交」，审核时间只显示「今天 15:40」；截图 `112-change-approved-time-final.png`。

### 3. 独立撤回、地址误报修复与持久化复核

- 另提交仅修改联系人的 `CAD6C6BE7A1745`，目标值为 `Owner1101Withdraw`，未重新定位、未改照片或地址。实机点击「撤回申请/确认撤回」后状态为已撤回、操作按钮消失；截图 `109-app-change-cancelled.png`。
- 该用例发现仅改联系人却误报「收货地址变更」。根因是 `SalesAppCustomerChangeService.sameAddresses()` 把逐字段比较条件写反；现仅在任一字段确实 `changed(...)` 时判定地址列表不同，同时修正 APP 摘要与字段级 diff。新增 `contactOnlyChangeDoesNotInventAddressDiff` 回归，断言 diff 只有「联系人」、列表摘要为「联系人变更」。
- 最新后端冷启动回读 `CAD6C6BE7A1745` 仍只显示「联系人变更」且保持「已撤回」，截图 `111-change-list-final.png`。独立脚本使用全新 APP/ERP 令牌复核：状态持久为 `CANCELLED`、`cancelledAt=2026-11-01 16:01:13`，正式联系人仍为 `Owner1101Changed`、正式地址仍为 `E2EAddress1101Changed`；PC 再审核已撤回申请返回 HTTP 400「该申请已驳回或撤回，无法审核」。结果保存为 `customer-change-cancel-result.json`。

### 4. PC 表格与本轮验证边界

- PC 长「变更摘要/变更说明」单元格改为允许换行并 `overflow-wrap:anywhere`。重新打开档案变更列表后，两条记录均在各自单元格内换行，DOM 检查所有长文本 `scrollWidth == clientWidth`，浏览器异常为空；截图 `113-pc-change-list-no-overlap.png`，结果保存为 `pc-customer-change-layout-result.json`。
- 后端 `SalesAppCustomerChangeTest`、`SalesAppDashboardCustomerTest`、`SalesAppNotificationServiceTest`、`SalesAppEventNotificationTest` 专项退出码 0；Flutter 消息与定位草稿专项 **23 项通过**，修改文件 analyze 无问题；PC `npm run build` 退出码 0。最新后端和 APK 已部署到 18084/g 隔离库与 `emulator-5554`。
- 本轮不是全量回归或整体交付：照片仍为上传的测试截图，未验收真实门店相机；档案变更驳回、更多视口、MySQL、第三方推送、真实手机 GPS 和其余追踪项仍需继续验证。

## 十四、选品组合筛选、最近价与独立低价授权实机验收（2026-11-01）

### 1. 服务端库存三档、品牌多选与主单位最近价

- 在 g 隔离库补充 `E2EG002`（零库存、品牌 B）与 `E2EG003`（有库存、品牌 C），通过 APP 真实切换筛选：有库存共 2 个（`E2EG001/E2EG003`），无库存共 1 个（`E2EG002`），全部共 3 个；品牌 B+C 多选后共 2 个，只保留 `E2EG002/E2EG003`。筛选在服务端 COUNT/LIMIT 前执行，当前页不再二次过滤。截图 `114-goods-has-stock.png`～`118-goods-two-brands.png` 已实际查看。
- 通过 APP 真实创建主单位订单 `XSDD202611010004`：`E2EG001 ¥2 × 1 瓶`，一号仓可用库存由 952 降为 951，成功页显示「已锁定库存，等待内勤审核」。随后最近价弹层按客户、当前仓、本人归属、商品和主单位返回该笔 `¥2/瓶`；截图 `119-bottle-order-success.png`、`120-bottle-recent-price.png`。只有箱单位历史时主单位空态是正确口径，未伪造历史单据填充弹层。

### 2. 商品最低价回退与敏感字段边界

- 实机发现选品及确认页没有最低价预警：接口此前只读取单位 JSON `minPrice`，而服务端 LOW_PRICE 红线使用 `base_goods.min_sale_price`，只配置商品最低价时客户端拿不到预警基准。
- `SalesAppGoodsService` 现查询商品最低价，单位独立 `minPrice` 优先，未配置时回退商品档案最低价；生成单位后删除内部 `unitConfig/minSalePrice`，顶层未脱敏价格不外泄，嵌套 `minPrice` 继续由 `FieldMasker` 按字段权限置空。
- 新增单位价优先、商品档案回退、顶层内部字段移除及无权限脱敏断言。`SalesAppGoodsServiceTest` 实际运行 **7 项，0 失败/0 错误**，后端 `mvn -o -DskipTests package` 成功并重启 18084；该命令不能记为订单测试也已执行。

### 3. 非超管业务员与独立授权人真实闭环

- 超管 `admin` 本人提交会被 `ApprovalService` 判为 SELF，不能用于验证授权弹层。隔离夹具新增非超管 `e2esales/E2ES001`，只授业务员菜单、功能和字段，不授 `global.low_price_approval`；独立授权人仍为 `admin`。按 PRD-28 新菜单默认停用规则，在隔离库显式启用 SALES_APP 菜单后，普通角色获得 1 个根菜单/11 个子项且仍无低价审批功能。
- `E2EG003` 最低售价设为 ¥12、权威成交价为 ¥9。冷启动恢复草稿并重新取真实商品后，选品页显示「低于最低价 ¥12」，确认页显示「成交价低于最低售价（¥12），提交需主管授权」；首次提交收到真实 `NEED_APPROVAL`，弹层服务端消息包含商品、9、12 和所需授权功能。截图 `125-low-price-goods-warning.png`～`127-low-price-approval-dialog.png`；`123/124` 是修复前留痕，不作为通过证据。
- 空账号密码点击授权提交，弹层保留并显示「账号与密码均必填」，截图 `128-low-price-approval-required.png`。随后用独立授权人完成当次重放，真实生成 `XSDD202611010005`，成功页为客户一、物流配送、联调一号仓、含税 ¥9.00，截图 `129-low-price-approval-result.png`。
- 结构化脚本 `verify-low-price-approval.mjs` 从隔离库取得原 `clientRequestId`，按 APP 原始数值编码重放同一业务载荷且**不再发送授权字段**，接口 HTTP 200 返回原订单和 ¥9。重放前后均为 1 笔订单、1 条明细、1 条 COMPLETED 幂等记录；明细 `E2EG003 × 1 件 @ ¥9`，归属 `E2EC001/E2ES001/DELIVERY`，实物库存 5、锁定 1、可用 4，CREATE+LOW_PRICE_APPROVAL 日志总数保持 2，未新增单、未重复锁库或重复写授权。结果保存为 `low-price-approval-result.json`，8 组断言全部通过。
- 授权日志的操作员为 `e2esales`，结构化 detail 的授权人为独立 `admin`，不是 SELF。数据库幂等响应、操作日志、后端日志及本轮结果文件均未发现授权明文密码；Flutter 仅把授权字段放在当次内存请求，成功后 `complete()` 清除开单草稿。当前安装的是 release 联调包，`run-as` 明确返回 package not debuggable，直接读取 SharedPreferences 文件的提权操作未获工具许可，因此**不宣称已直接检查设备首选项文件**；可用 debug 包或经用户授权的设备检查继续补这项物理证据。

### 4. 本轮验证边界

- 本轮只修改后端最低价聚合及测试，没有修改 Flutter 代码，因此未重打 APK，也未把商品服务 7 项测试扩大表述为 Flutter/后端全量回归。
- 普通角色菜单显式启用是隔离验收夹具步骤，不是通过超管绕过服务端权限。HID/手工商品条码、无权限手机号、超信用及其他授权类型、规格/数字键盘等剩余开单弹层和弱网设备场景仍需继续验收。

## 十五、商品单位条码手工查询与 HID 回车实机修复（2026-11-01）

### 1. 设备按钮抢焦导致查询被吞

- 商品条码弹层本身已真实显示「扫描商品条码」及「支持 USB/蓝牙扫码枪或手工输入；当前版本不调用相机」，截图 `130-goods-barcode-sheet.png`。旧包输入 `NO-SUCH-BARCODE` 后点击「查询」，弹层不关闭、服务端搜索不执行；补充抓取点击前 XML，确认文本已实际进入输入框，排除了单纯 ADB 未输入的误判。旧包失败留痕为 `131-goods-barcode-not-found.png`、`132-goods-barcode-not-found-verified.png` 及对应 XML，不作为通过证据。
- 根因是 Android 设备上按钮抢焦先于 `onPressed`：输入框失焦调用 `disarm()`，旧实现立即清空条码缓冲并使 `submit()` 在非 armed 状态直接返回，导致本次手工查询被吞。普通 Widget 点击默认焦点策略未复现该路径，因此新增“先失焦、再显式 submit”的回归用例；修复前该用例实际失败（期望 true、实际 false）。
- `BarcodeInputController.disarm()` 现在只停止 HID 累计，保留已经显示的条码；显式 `submit()` 在非空时仍可提交，并恢复扫码态和焦点以支持连续扫描或失败重试。未 arm 的普通输入仍不会进入缓冲，空输入重复回车仍不触发。该控制器同时供商品码和应收客户码弹层使用，服务端归属、库存与权限校验没有改变。
- `barcode_input_controller_test.dart` 实跑 **15/15** 通过，覆盖纯缓冲、HID 回车、重复回车、手工提交、设备抢焦、失焦、超长输入和真实弹层按钮返回原值。

### 2. 新 release 包与真实查询结果

- 使用 `API_BASE=http://192.168.3.16:18084/api` 构建 release APK，构建成功，大小约 **55.1MB**，SHA-256 为 `7db6799d2e8a96b01f14a01eb18895699d050666ca226570ff9cc9101dadadae`；已 `adb install -r` 覆盖安装到 `emulator-5554` 并真实启动。只连接 18084/g 隔离后端，未连接 8080 或真实业务库。
- 无效单位条码 `NO-SUCH-BARCODE` 点击查询后，弹层关闭、搜索框保留原编码，真实服务端结果显示「共 0 个商品」「没有符合条件的商品」。`barcode-fixed-query-submitted.xml` 和截图 `135-goods-barcode-not-found-passed.png` 已实际查看；`133/134` 是连续 ADB 操作时的过渡留痕，不作为通过证据。
- 有效单位条码 `E2EB003` 手工点击查询后只返回 `E2EG003 联调有库存商品`，共 1 个，库存 4 件、价格 ¥9 和最低价 ¥12 均真实显示；证据为 `barcode-e2eb003-result.xml`、截图 `136-goods-barcode-e2eb003-result.png`。
- 有效单位条码 `E2EB001` 通过 Android `KEYCODE_ENTER` 提交后只返回 `E2EG001 联调饮用水`，共 1 个，库存 951 瓶、主单位 ¥2；证据为 `barcode-e2eb001-enter-result.xml`、截图 `137-goods-barcode-e2eb001-enter-result.png`。

### 3. 验证边界

- 本轮 ADB 文本和 ENTER 只验证手工输入及键盘/HID 输入链，**不等于实体 USB/蓝牙扫码枪硬件验收**，也没有调用或宣称相机扫码。
- 本轮 Flutter 源码改动仅限条码输入控制器及测试，并重新打包安装；`flutter analyze` 实跑无问题，Flutter 全量 **397/397** 通过。没有修改后端业务代码或真实核销规则，本轮未因此重跑后端全量。无权限手机号、超信用及其他授权类型、规格/数字键盘、超库存和弱网场景继续验收，不能据此宣称整个 APP 已完成。

## 十六、规格数字键盘与多单位合计库存修复（2026-11-01）

### 1. 规格、单单位库存与实机发现的组合漏洞

- `E2EG001 联调饮用水` 的规格弹层真实显示两个可销售单位：瓶 ¥2、条码 `E2EB001`、库存 951；箱 ¥34、条码 `E2EB024`、换算库存 39.63。自定义数字键盘输入 1.5 后显示 1.50 瓶、金额 ¥3；输入 952 瓶时正确提示库存不足且未改变购物车。截图 `138-goods-spec-sheet.png`～`141-goods-qty-overstock-error.png` 及对应 XML 已实际查看。
- 继续组合输入时发现旧前端只比较当前单位自己的 `availableQty`：39 箱小于 39.63 箱、16 瓶小于 951 瓶，因而两行都被接受；但 `39 × 24 + 16 = 952` 基本单位，超过真实可用 951。截图 `142-goods-mixed-overstock-before-fix.png` 和 `goods-mixed-overstock-before-fix.xml` 是**缺陷证据，不是通过证据**。该非法购物车没有提交，没有因此生成超库订单。
- 服务端 `SalesOrderCreateService.needOfPayload()` 已按商品汇总所有明细的 `qty × convertQty` 后验库存，本次没有改变服务端权威规则；缺口是 APP 选品和草稿恢复时的即时校验。

### 2. 回归先行与统一修复

- 新增规格弹层组合回归，在当前旧逻辑上先真实失败：39 箱后输入 16 瓶，期望 `quantity-pad-error`，实际没有错误组件。另补旧草稿恢复回归，修复前 16 瓶对应 `CartLine` 被错误恢复；两条失败均保留在会话执行记录中。
- `OrderSession.maxQtyFor()` 现以商品 `baseAvailableQty` 为总量，扣除同商品**其他单位**已选的 `qty × convertQty`，再除以当前单位换算率；编辑当前单位不重复扣自身。结果抹平 9 位小数级的 double 尾数误差，负余量按 0 处理。`baseAvailableQty == null` 时保留原单位库存回退行为，库存脱敏不伪造成 0。
- 商品列表步进/数字键盘、规格弹层步进/数字键盘四个入口共用该上限；数字键盘库存文案统一使用 `formatQty`，整数不再显示 `951.0`。草稿重放也按同一上限逐行恢复，超库行不恢复，并明确提示「已下架、无定价或超库存」。
- 新增覆盖：39 箱 + 16 瓶拦截、39 箱 + 15 瓶放行、当前单位自身不重复扣减、边界步进不增加、旧草稿合计拦截、小数换算恰好边界及库存脱敏空值。订单页/会话套件先跑 **44/44**，随后 `flutter analyze` 无问题，Flutter 全量 **401/401** 通过。

### 3. 新 APK 与真实设备复验

- 使用 `API_BASE=http://192.168.3.16:18084/api` 构建 release APK 成功，大小约 **55.1MB**，SHA-256 为 `6a1b025b86498edee2c48f865e1382c6dded4781a01dfec945823e467dce3312`；已覆盖安装到 `emulator-5554` 并真实启动，仍只连接 18084/g 隔离后端。
- 冷启动继续旧草稿时，16 瓶先恢复，39 箱因再占 936 瓶会达到 952 而被跳过；页面只保留 16 瓶并显示未恢复提示，`stock-draft-restored.xml` 已核对。随后清空规格，重新设置 39 箱，再输入 16 瓶，数字键盘真实提示「库存不足，最多 15 瓶」，购物车仍为 39 箱；截图 `143-goods-mixed-overstock-fixed.png` 和 `goods-mixed-overstock-fixed.xml` 已实际查看。
- 改为 15 瓶后成功入车，规格弹层为瓶 15、箱 39、金额 ¥1,356，折合恰好 951 瓶；截图 `144-goods-mixed-stock-boundary.png`。在边界点击瓶单位「+」后仍为 15 瓶、39 箱，截图 `145-goods-mixed-step-boundary.png`；本次没有实际看到规格弹层中的步进 Toast，因此只认定数量未增加，不把该 Toast 文案列为实机通过项。数字键盘拦截文案则已在 143 中真实显示。
- 当前保留 39 箱 + 15 瓶的合法草稿，未点击结算或提交。本轮仅修改 Flutter 及测试，没有因此重跑后端全量或 PC 构建。无权限手机号、超信用及其他授权、实体扫码枪、弱网、原生能力和其余页面/PC 视觉仍未完成，不能据此宣称整个 APP 已完成。

## 十七、客户手机号字段权限真实脱敏验收（2026-11-01）

- 在 18084/g 隔离环境使用非超管 `e2esales`，先以 `verify-customer-mobile-mask.mjs baseline` 记录授权基线：客户列表 `mobile`、客户 360 `mobile` 和地址 `contactMobile` 都返回夹具号码，登录权限快照包含 `VIEW_CUSTOMER_MOBILE`。
- 只对 `E2E_ROLE_SALES + F_CUST_MOBILE` 删除 1 条 `sys_role_field_rel`，没有使用 admin 绕过、没有接触 8080 或真实业务库。撤销后重新登录并请求真实接口：三处手机号均为 `null`，完整列表/详情响应不再包含夹具号码，登录快照不再包含该字段权限；客户编码、名称、地址联系人和详细地址仍正常。机器断言见 `customer-mobile-masked-result.json`，六项均为 true。
- 雷电 release APP 重新打开客户列表，卡片不再显示手机号，其他客户资料及金额保持；客户 360 显示「电话 —」。点击电话后仍停留 APP，真实提示「该客户未维护联系电话或当前账号无权查看」，没有把旧号码交给系统拨号器。截图 `146-customer-mobile-masked-list.png`、`147-customer-mobile-masked-detail.png`、`148-customer-mobile-masked-dial.png` 及对应 XML 均已实际查看。
- 继续进入档案变更和收货地址编辑：主联系电话为空、地址收货电话为空，联系人和地址仍保留，未从页面快照重新带出号码；截图 `149-customer-mobile-masked-change.png`、`150-customer-mobile-masked-address.png`。本轮未保存修改、未提交档案变更。
- 验收后精确恢复同一隔离角色的 1 条字段授权，`restored` 模式再次确认三处接口和登录快照恢复；没有遗留权限变更。本轮只新增隔离验证脚本和证据，未修改生产代码，因此没有重跑 Flutter/后端全量。超信用、其他授权类型、弱网、原生能力和整体交付仍未完成。

## 十八、APP 创建与改单超信用授权闭环（2026-11-01）

### 1. 修复 APP 绕过信用红线的缺口

- 修复前信用检查只在 PC 审核和快速开单执行，APP 创建/改单直接走共享订单服务；新增创建、改单回归分别在旧代码上真实失败（`Expecting code to raise a throwable`），证明不是只补页面提示。
- `SalesOrderCreateService` 新增 `createForApp()`，只在 APP 创建时于低价校验之后、插单及锁库之前执行信用检查；普通 PC 保存仍在原审核时点检查，PC 审核和快速开单的最终防线保留。`SalesOrderUpdateService` 只对带受信业务员身份的 APP 改单在释放旧锁之前检查，PC 普通改单不新增保存时拦截。
- APP 与 PC 共用 `checkOverCredit()`：正数信用额度下，`客户当前 fin_ar.unreceived_amount 合计＋本单未收金额 > 信用额度` 才要求 `OVER_CREDIT`；额度为空或小于等于 0 不控制，恰好等于额度放行。授权原因明确列出当前未收、本单和合计。授权密码只当次内存传递，不进入草稿、请求摘要、成功幂等响应或日志。
- PC `OrderController` 改为调用共享公式，不再保留一份漂移风险较高的私有计算。新增历史 AR＋本单组合回归：32＋68＝100 恰好放行，33＋68＝101 拦截，且失败后不新增订单、成功幂等或库存锁。

### 2. 自动化与真实 HTTP 验证

- 修复后 `SalesAppOrderCreateTest` **7/7**、`SalesAppOrderUpdateTest` **11/11**、`SalesDeliveryTypeFlowTest` **1/1** 通过，覆盖创建/改单无授权和错误授权无业务副作用、正确独立授权、同键无凭据重放、信用边界、响应无密码及 PC 配送链构造器兼容。
- `verify-over-credit-approval.mjs` 在 18084/g 隔离库用全新固定键执行真实 HTTP：订单 `XSDD202611010006`（`SO90C92F73E4`）创建 1 瓶时无凭据返回 HTTP 400 `NEED_APPROVAL/OVER_CREDIT`，当前未收 4＋本单 2＝6＞额度 1；错误密码被拒绝且订单、幂等成功结果和库存均不变。独立 `admin` 正确授权后只创建 1 笔并锁 1 瓶，原无凭据请求同键重放返回首次结果。
- 同单改为 2 瓶时再次要求超信用授权，原因当前未收 4＋本单 4＝8＞1；失败不改单、不改锁库，正确授权后只改同一订单、只增加 1 瓶差量锁，原请求同键重放仍返回首次结果。库存由初始可用 951/锁定 25/实物 976，创建后 950/26/976，改单后 949/27/976。独立授权成功日志 2 条，密码日志和幂等记录均为 0，全部断言见 `over-credit-approval-result.json`，夹具信用额度已在 `finally` 恢复。

### 3. 雷电创建授权证据

- 新 release APP 使用非超管 `e2esales` 和独立授权人 `admin`，创建 39 箱、¥1,326 的订单时真实弹出超信用授权框：当前未收 4＋本单 1326＝1330＞额度 1。截图 `151-over-credit-create-dialog.png` 及 XML 已查看。
- 取消后停留确认页，错误密码滚动后真实显示「授权密码不正确，授权未通过」；两次失败之后订单总数仍为 6，可用 949/锁定 27/实物 976，没有新增订单或改变库存。截图 `152`～`154` 及对应 XML 已查看，不能把未滚动时未看到横幅误记为无错误提示。
- 正确授权后进入真实成功页，生成 `XSDD202611010007`（`SO90E9051857`），状态 PENDING、39 箱、锁 936 瓶，截图 `155-over-credit-create-success.png`；随后库存可用 13/锁定 963/实物 976。该订单继续用于第十九节的大额改单复验。

## 十九、大额改单原锁库恢复与超信用改单实机闭环（2026-11-01）

### 1. 设备发现的大额明细清空缺陷与修复

- 在上述 39 箱订单进入编辑时，商品接口只返回扣除本单占用后的当前可用 13 瓶；旧 Flutter 恢复逻辑漏加原单已锁 936 瓶，误判 39 箱超库存并显示「草稿部分商品已下架、无定价或超库存，未恢复」，购物车被清空。服务端原单当时未被修改，不能把这当作改单成功。
- 新增单元回归在旧逻辑上真实失败：期望恢复原 39 箱，实际可恢复上限只有 `0.541666667` 箱。`OrderDetailLine` 现保留详情本已返回的 `convertQty/baseQty`；`OrderSession.startEdit()` 按商品汇总原单基本单位占用，优先用 `baseQty`，缺失才以 `qty × convertQty` 回退。
- 编辑态 `maxQtyFor()` 统一为「当前可用＋原单已锁－其他单位已选」再除当前单位换算率，与服务端改单口径一致；新开、复制、草稿恢复和完成会话均清空这份原单占用，避免泄漏成新单库存。首次修复后的测试期望曾误写为 39 箱，实际数学上限是 `(13＋936)/24＝39.541666667` 箱；修正的是测试期望，关键业务断言仍是原 39 箱可完整恢复。
- 新增大额恢复单元及 Widget 回归后，订单会话 **16/16**、订单页面 **30/30** 通过；`flutter analyze` 无问题，Flutter 全量 **403/403** 通过。

### 2. 新 APK 与真实设备恢复、改单结果

- 使用 `API_BASE=http://192.168.3.16:18084/api` 构建并覆盖安装 release APK，大小 **57,742,444 字节**，SHA-256 为 `b97a81b5b060c14a6bb187ae2e62a4c57aed2c0eae4f1384cf772354d5bd7718`。旧截图 `156-over-credit-edit-restored.png` 和旧 XML 实际只显示订单详情，**不作为恢复通过证据**。
- 新 APK 分步进入 `XSDD202611010007` 的「申请改撤→修改订单」后，真实恢复 39 箱，底栏为「已选 1 种 · 共 39 件」、金额 ¥1,326，没有超库存跳过提示；截图 `157-over-credit-edit-restored.png` 和 `credit-edit-restored-157.xml` 已实际查看。
- 通过规格弹层减为 38 箱后提交，确认页为 ¥1,292，真实弹出 `OVER_CREDIT`：当前未收 4＋本单 1292＝1296＞临时额度 1，截图 `158`。取消后仍在确认页，数据库保持原单 39 箱/¥1,326/基本量 936，库存 13/963/976；截图 `159`。
- 错误独立授权滚动后真实显示「授权密码不正确，授权未通过」，截图 `160`；再次只读核对原单和库存完全不变。正确独立授权后回到同一订单号详情，状态仍 PENDING、38 箱、¥1,292，截图 `161-over-credit-edit-success.png` 和对应 XML 已查看。
- 最终数据库：订单号/orderId 不变，明细基本量 936→912，金额 1326→1292；库存可用 13→37、锁定 963→939、实物仍 976，订单总数仍为 7。该单创建＋改单独立授权成功日志共 2 条，密码日志/幂等记录均为 0。设备机器结果见 `over-credit-edit-device-result.json`；验收后 `E2EC001` 信用额度已恢复为 **0**。
- 后端生产代码变更后已执行完整 `mvn -o test`：**230 项，Failures 0、Errors 0、Skipped 0，BUILD SUCCESS**，总耗时 6 分 19 秒；日志为 `backend-full-test-20261101.log`。本轮未修改 PC 前端，因此不把 PC build 记作本轮新增验证。
- 本轮真实设备流程只连接 18084/g 隔离 H2，未接触 8080 或真实业务库。MySQL、实体硬件、真实手机原生能力、其余授权/弱网和逐屏视觉仍未因此完成，不能宣称整个 APP 已交付。

## 二十、规格弹层库存步进提示真实可见性修复（2026-11-01）

### 1. 修复前证据与层级回归

- 在同一 `XSDD202611010007` 编辑态从 38 箱加到 39 箱后，再次点击箱单位「+」，数量保持 39，但修复前截图 `162-spec-step-toast-before-fix.png` 没有显示库存提示，XML 也只有「已选 39 件 · ¥1,326」，不能仅凭数量未增加认定提示通过。
- 根因是规格弹层通过 `showModalBottomSheet` 位于独立模态路由，而原 `toast()` 向页面级 `ScaffoldMessenger` 挂 `SnackBar`，提示被模态路由遮罩。既有 Widget 测试只断言文本在控件树中存在，无法证明用户实际可见。
- 在原实现上补充「提示必须位于 `BottomSheet` 内」的回归后真实失败：文本能找到，但其 `BottomSheet` 祖先为 0。修复后继续断言数量不越界，并增加弹层不被撑全屏、提示中心在弹层范围内和 1.9 秒自动消失检查。

### 2. 最小布局修复与实机结果

- 曾试在弹层内嵌 `ScaffoldMessenger + Scaffold`，虽然提示进入弹层控件树，却把自适应底部弹层撑成全屏，即时截图也未实际看到 Toast；中间包及 `164-spec-step-toast-fixed.png` **不作为通过证据**。
- 最终撤掉嵌套 `Scaffold`，只在 `_SpecSheet` 自身 `Stack` 的非定位内容之上增加库存轻提示，使用与原 Toast 一致的深色浮条和 1.9 秒计时，关闭弹层或页面时取消 Timer；不改全局 `toast()`、库存上限或服务端逻辑。
- 最终 Flutter `analyze` 无问题，全量 **403/403** 通过。按 `API_BASE=http://192.168.3.16:18084/api` 重建并覆盖安装 release APK，大小 **57,742,444 字节**，SHA-256 为 `88fd5f683069665bfd2fa1f1af9b38c4514787ff72db689c95f84c4eef1b7516`。
- 新包仍恢复原单 38 箱，第一次步进到 39 箱，第二次被拦截且数量不变；`166-spec-step-toast-final.png` 已实际查看到「库存不足，最多 39.54 箱」叠在原底部规格弹层上，弹层高度和圆角保持。后续 dump 中提示已自动消失。由于抓图后再执行 UI dump 时 1.9 秒已到，`spec-step-toast-final-166.xml` 不含提示文本，视觉通过以即时截图为准。
- 未点击「去结算」或「提交修改」，退出编辑后原单详情仍为 PENDING、38 箱、¥1,292；隔离 H2 复核明细 `baseQty=912`，库存可用 37、锁定 939、实物 976，与验证前一致。完整机器结果见 `spec-step-toast-device-result.json`。
- 本轮仅修改 Flutter 弹层提示和测试，未改后端或 PC 前端，因此不把此前后端 230 项或 PC build 记作本轮新增验证；整体 APP 的其余页面、原生能力和异常场景验收仍未完成。

## 二十一、单次定位权限计时、缓存新鲜度与异常实机闭环（2026-11-02）

### 1. 权限等待不再误算为定位采集超时

- 修复前原生在请求权限前启动采集计时，Dart 又对包含系统权限弹窗等待的 MethodChannel 调用设置独立 deadline；用户阅读弹窗超过 15 秒时，真实拒绝可能被抢先误报为定位超时。
- 现由原生只在权限已授予、真正调用 `requestSingleUpdate` 后启动采集计时；Dart 不再叠加覆盖权限等待的固定 deadline。原生仍分别返回普通拒绝、永久拒绝、服务关闭、采集超时及其他失败，签到页持久展示错误且不调用签到接口。
- 最终 APK 实测权限弹窗保留 **102 秒**后拒绝，页面仍显示「定位权限被拒绝，请允许管理通使用定位」，没有变成超时；首次拒绝的系统 flags 为 `USER_SET`，勾选「不再询问」后永久拒绝为 `USER_FIXED`，分别显示对应的设置引导。截图为 `200-location-permission-denied-once.png`、`201-location-permission-denied-forever.png`、`202-location-permission-delayed-denied.png`，起止时间和 `dumpsys package` 已留档。

### 2. 雷电旧 wall-clock 缓存与双层新鲜度防护

- 异常验收最初发现 `VRFF97D4682BAE`、`VR320FDB85ED18` 的 `checkin_reference_time` 比签到早约九小时。雷电 HAL 可能在新的 GPS 回调中保留旧 `Location.time`，但 `elapsedRealtimeNanos` 是新的；不能用旧 wall-clock 冒充本次采集，也不能无条件改成当前时间掩盖过期缓存。
- 原生现优先按单调时钟计算定位年龄并换算采集 wall-clock，无单调时间才使用 `location.time`；超过 **2 分钟**或未来偏差超过 **1 分钟**的结果不接受。Dart 再做同样的过期/未来时间防御，成功时仍透传真实采集时间。临时诊断日志和冗余 ROM Settings 特判均已移除，只保留标准 `LocationManager` 总开关、provider 和新鲜度逻辑。
- 「九小时前缓存必须拒绝」回归在旧实现上真实失败，实际 emitted `VisitLocation`；修复后定位专项 **39/39**、Flutter 全量 **405/405** 通过，`flutter analyze` 无问题。本轮没有修改后端生产代码，因此未把此前后端 230 项记作本轮新增验证。

### 3. 无效 shell 关闭夹具的纠正

- 先前执行 `settings put secure location_mode 0` 后仍能签到，逐层诊断才确认：shell 值虽为 0，系统设置 UI 的「使用位置信息」一直为开启，应用进程也仍能取得新 GPS 回调。该 shell 写法本身没有建立真实关闭场景，不能据此继续叠加 ROM 特判。
- 因此旧截图 **183、184、187、191** 均是无效关闭夹具下的意外签到，**不作为定位关闭通过或失败的有效证据**；其中 `VRF747364D3A09`、`VRE21A950DB4F7` 只证明单调时钟换算已生效，不证明关闭场景。
- 改为在 `android.settings.LOCATION_SOURCE_SETTINGS` 点击真实系统开关后，设置 UI 为关闭、`mEnabled=false` 且 Last Known Locations 清空；客户列表切换到「离我最近」保持原排序并显示「系统定位服务未开启」。对应 `194-location-settings-off.png` 和 `196-location-real-off-nearest-triggered.png`。

### 4. 最终清理版 APK 五类异常与零写入

- 最终 release APK 继续使用 `API_BASE=http://192.168.3.16:18084/api`，大小 **57,742,444 字节**，SHA-256 为 `c06f0b6ccd0c06939771c6f1235f0af27886703f60331c14b1042dd41eb57559`，已覆盖安装到 `emulator-5554`。
- 真实系统关闭时，客户一全新签到页从「尚未获取定位」变为持久错误「系统定位服务未开启，请打开定位后重试」，没有成功页，截图 `198-location-final-c1-disabled.png`。普通拒绝、永久拒绝、延迟 102 秒拒绝也分别由截图 200～202 验证。
- 为覆盖真正采集超时，在系统定位开关与精定位权限均开启时停用 `vendor.gnss_service`；请求先进入真实采集加载态（截图 203），无可用 GNSS fix 后由原生 15 秒计时返回「定位超时，请到开阔地带或检查定位开关后重试」（截图 204）。这不是把权限拒绝或服务关闭改名成超时。
- 五类失败用例开始前隔离 H2 有 **5** 条 `sales_visit_record`，全部失败后仍为 **5** 条，见 `location-all-failures-db.txt`。所有操作只连接 18084/g 隔离环境，未接触 8080 或真实业务库。

### 5. 正常路径、环境恢复与边界

- 停用后的 GNSS HAL 留在僵尸/stopping 状态，已重启模拟器恢复；重启后 geo-fix 控制台端口不可用，正常路径不依赖该夹具，而是直接走真实 Android `LocationManager`/GNSS 回调。
- 恢复后成功签到 `VR4DD418CC31F0`，签到时间 **2026-11-02 01:11:34**，`checkin_reference_time=2026-11-02T01:11:35.934`，经纬度 `121.4800034/31.2399998`、精度 1 米，证明新鲜度修复没有误伤正常签到。记录数只在这次明确成功用例后由 5 变为 6，截图 `206-location-success-result.png` 和数据库结果已核对。
- 最终系统定位 UI 为开启、`location_mode=3`、GNSS `running`、精定位权限 `granted=true`，截图 `207-location-final-restored-settings.png`。完整机器结果见 `location-abnormal-device-result.json`。
- 本节只完成模拟器定位边界闭环，不代表整个 APP 已验收完成；真实手机 GPS、相机/相册、其余页面和弹层、PC 页面、弱网、MySQL、第三方推送等仍按追踪清单继续验收，未提交、未推送。

## 二十二、照片权限拒绝修复与系统相册真实上传（2026-11-02）

### 1. 三个页面统一照片采集异常边界

- 实机拒绝相机权限后，档案变更页没有可见错误，`logcat` 出现 `Unhandled Exception: FormatException` 并指向 `_CustomerChangePageState._pickPhoto`。同一缺陷也存在于拓店和拜访结果页：`_picker.pick()` 的等待在 `try` 外，页面只处理上传异常，无法处理权限、无相机或原生压缩失败。
- 先为三个页面增加权限拒绝回归并在旧实现上执行，三条均按预期失败：出现未处理 `FormatException`，找不到「相机权限被拒绝」提示，记录为 `camera-permission-regression-before.log`。第一轮因默认 800×600 测试视口未真正点击按钮而无效，改用 390×844 并确认 picker 调用后才保留为缺陷证据。
- 修复将 picker、上传和状态更新统一纳入 `try/catch/finally`，每次异步返回后检查 `mounted`，失败显示 `ApiService.friendlyError`，最后统一清理 `_uploading`。成功路径仍只更新各自照片和本地草稿，没有改变上传白名单、审核或离店规则；收款页原有完整异常边界保持不变。
- 修复后三个专项测试文件合计 **11/11**、Flutter 全量 **408/408** 通过，`flutter analyze` 为 `No issues found!`。新 release APK 继续使用 `API_BASE=http://192.168.3.16:18084/api`，大小 **57,742,444 字节**，SHA-256 `215dbd894833e0982201e437d1eed2064db08e75c078ce23df947e2dc9088837`，已覆盖安装到 `emulator-5554`。

### 2. 权限拒绝与系统相册均有设备证据

- 新包在档案变更页打开真实系统相机权限弹窗并拒绝后，页面实际显示红色错误提示「相机权限被拒绝，请到系统设置中允许管理通使用相机」；截图 `211-camera-fixed-permission-dialog.png`、`213-camera-fixed-permission-denied-toast.png` 与同一时刻 XML 相互印证，拒绝后的 `logcat` 没有未处理异常。截图 **212** 抓取过早、SnackBar 尚未出现，**不作为通过证据**。
- 点击相册后进入真实 Android `com.android.documentsui` 图片选择器，选择已有系统图片 `214-camera-system-ui.png`，返回 APP 后显示图片预览和「当前照片已就绪」；截图 `215-gallery-system-picker.png`、`216-gallery-upload-result.png` 已实际查看。
- 隔离后端实际写入对象 `SALES_APP/E2ES001/CUSTOMER/2026-11-02/76a92a3ec04d4853b0e964b71cd4f17c.jpg`。服务器文件为 **116,596 字节、887×1920 JPEG**，原图 1080×2338 已按最大边 1920 缩放，SHA-256 为 `c5da7e8e0413f54772158ec574c8ba98f0ef1ef2b9b43ce1d542be9b8dd177db`；上传 `logcat` 无异常，文件内容也已直接核对。
- 本次没有点击档案变更正式提交，只验证选择、压缩、上传、预览和草稿。结束后 H2 只有既有的 `CAA860955B0160/APPROVED`、`CAD6C6BE7A1745/CANCELLED`，正式客户 `E2EC001.store_photo_url=null`；不能把上传对象或本地预览称为正式档案变更。

### 3. 真实拍照仍受模拟器相机应用缺失阻塞

- 雷电设备声明两路虚拟相机且相机权限已授予，但 ROM 没有处理 `android.media.action.IMAGE_CAPTURE` 的 activity。授权后页面显示「设备没有可用相机，请改用相册上传付款截图」，截图 **214** 只证明该错误，**不是系统相机已经打开的证据**。
- 为继续设备验收，已从 Fossify 官方 GitHub `FossifyOrg/Camera` 1.5.0 release 下载 `camera-11-foss-release.apk`，本地 SHA-256 与官方 release digest 均为 `116004fd8743f9e47bf25eb9c6049eb77d3f19d59506c3f47513f584c6138435`。**该外部 APK 尚未安装**，安装需用户明确授权具名来源；真实相机启动、拍摄、返回、压缩和上传仍未完成。
- 完整机器结果和证据索引见 `camera-gallery-device-result.json`。本节只完成三页权限异常修复及档案变更页系统相册链路，不能据此宣称收款/拓店/拜访页各自相册、真实相机或整个 APP 已验收完成；未提交、未推送。

## 二十三、系统剪贴板与响应丢失同键重试实机验收（2026-11-02）

### 1. 当前安装包与真实系统剪贴板

- 构建并覆盖安装 debug APK，SHA-256 为 `a4947bde5e5009b0048203baf5e2c49b5d5f1df9a700e77876b1c5c48d094191`，安装结果为 `Success`，登录和选仓状态保留。APP 经 `http://192.168.1.3:18085/api` 响应丢弃代理访问 18084/g 隔离后端，未连接 8080 或真实业务库；构建、哈希和安装证据为 `apk-build-response-drop-debug.log`、`apk-response-drop-debug.sha256`、`apk-install-response-drop-debug.log`。
- 在 `XSDD202611010007` 详情点击复制后，使用 APP UID 下的原生探针直接调用 `ServiceManager` 和隐藏 `IClipboard` 接口，显式传入 `com.erp.sales.sales_app`，读到 `hasPrimaryClip=true`、`itemCount=1`、`text[0]=XSDD202611010007`。有效证据为 `265-debug-order-clipboard-direct-binder.txt`。此前错误 Binder/包名探针的结论全部作废，不据此修改原本正常的 Flutter 复制代码。
- 确认 `/dev/input/event2` 支持键盘后，以 Linux 键码左 Ctrl=29、V=47 注入真实组合键，输入框出现完整订单号；不是直接向输入框写文本。应用筛选后待审核计数为 1，列表只有 `XSDD202611010007`，并显示「已加载全部 1 笔订单」。证据为 `268-debug-order-ctrl-v.png/xml`、`269-debug-order-paste-filter-result.png/xml`。

### 2. 上游成功后丢响应、草稿与同键重试

- 使用只允许 18084/g 隔离上游的 `sales-app-response-drop-proxy.mjs`，对 `POST /api/sales/app/order/create` 武装一次响应丢弃。代理完整收到上游 HTTP 200 后销毁 APP socket，模拟后端已经处理、客户端没有收到响应；不伪造业务结果，也不丢请求。
- 提交前 SharedPreferences 草稿真实包含稳定 `clientRequestId=4ad04a75-050f-460f-9ab3-5132e25679b7`、客户 `E2EC001`、商品 `E2EG001 × 1 瓶`、物流配送。证据只保留目标草稿键，不包含会话令牌。
- 首次请求对应代理事件 37～39：APP 未进入成功页，仍停留确认订单；向下滚动后真实看到「无法连接服务器：The connection errored: Connection closed before full header was received」和「重试」按钮。草稿及同一幂等键仍存在。证据为 `278-response-dropped-app.png/xml`、`279-response-dropped-error-visible.png/xml`、`278-after-drop-draft-only.xml`。
- H2 基线为订单/明细/创建幂等记录 `7/7/7`、锁定基本量 939；首次响应丢失后变为 `8/8/8`、锁定 940。新增订单 `XSDD202611020001`（`SO2A146220D7`）、金额 ¥2、状态 PENDING，明细 1 行/基本量 1，幂等状态 COMPLETED，证明上游已真实处理。`279-after-drop-h2.txt` 的响应体中文受 Windows 控制台编码影响，不作为中文断言；计数、标识、数量和状态可正常核对。
- 恢复透传后点击重试，代理事件 40～42 显示与首次完全相同的 `clientRequestId` 和客户/商品载荷，HTTP 200 返回首次订单。APP 成功页显示订单已提交、已锁定库存、订单号 `XSDD202611020001` 和 ¥2.00；成功后目标草稿键已不存在。
- 重试后 H2 仍保持订单/明细/创建幂等 `8/8/8`、锁定 940；该订单、对应明细和该键幂等记录各只有 1 笔，没有第二次锁库。数据库证据为 `response-drop-baseline-h2.txt`、`279-after-drop-h2.txt`、`280-after-same-key-retry-h2.txt`，设备成功证据为 `280-same-key-retry-success.png/xml`、`280-after-success-draft-only.xml`。

### 3. 未完成项与验证边界

- 「我的收款账户」页已实机查看，但当前隔离配置的现金 `FA_SYS_01` 和微信 `FA_SYS_03` 的 `accountNo` 都为 null，页面没有完整账号可复制，因此完整资金账号复制仍未通过；未点击伪造成功，也未改真实库制造账号。
- 本轮只新增隔离测试探针、执行验证并沉淀证据，没有修改订单复制、账户复制或幂等业务实现，也没有重跑 Flutter 全量测试；不得把上一轮 408/408 记作本轮新增执行结果。
- 完整机器结果见 `clipboard-response-drop-device-result.json`。真实相机、外部地图导航、完整资金账号复制、其余 APP/PC 页面和弹层、MySQL、第三方推送、正式签名、真实地图 SDK、真实手机 GPS 和实体硬件仍未完成，不能据此宣称整个 APP 已交付；未提交、未推送。

## 二十四、完整资金账号复制受控隔离复验（2026-11-02）

- 第二十三节记录的阻塞原因是 g 隔离库现金和微信的 `sales_app_account_no` 都为 null，不是已证实的 APP 复制缺陷。本次只在同一隔离 H2 对微信 `FA_SYS_03` 更新 1 行受控夹具：户名 `E2E WeChat`、完整账号 `E2EWX202611020001`；更新前后查询见 `281-fund-account-fixture-h2.txt`。未连接 8080、未改真实业务库，也没有把测试账号写成真实收款账户。
- 重新从「我的→我的收款账户」进入真实页面，微信卡片显示户名 `E2E WeChat` 和脱敏账号 `E2EW **** **** 0001`，出现「复制」；现金仍显示「户名 — / —」且无复制目标。截图及 XML `283-accounts-fixture.png/xml` 已实际查看。
- 点击微信「复制」后页面真实显示「账号已复制」，证据为 `284-account-copy.png/xml`。随后在同一 APP UID 下用直接 Binder 探针读取系统剪贴板，得到 `hasPrimaryClip=true`、`itemCount=1`、`text[0]=E2EWX202611020001`，见 `285-account-clipboard-direct-binder.txt`。这验证复制内容是完整未脱敏账号，不是界面掩码，也不是上一轮订单号。
- 本轮未修改 Flutter/后端业务代码，因此没有重跑 Flutter 或后端全量。完整资金账号复制现已通过；真实改密、真实相机、外部地图、其余页面/弹层和整体交付仍未完成。机器结果已合并更新到 `clipboard-response-drop-device-result.json`，未提交、未推送。

## 二十五、本人消息推送设置与实机持久化验收（2026-11-02）

### 1. 红灯确认真实入口缺口

- 「我的→消息设置」原来绑定 `/messages`，实际打开的是消息中心；不能把列表页改名当作设置能力。先在 `mine_page_test.dart` 将入口期望改为独立「消息设置页」，旧实现真实失败并记录 `message-settings-route-before.log`。
- 新增 `/message-settings` 独立路由和 `message_settings_page.dart`，加载、错误重试、下拉刷新、保存中禁用、成功回读及失败恢复均接真实服务；不是本地开关或静态 Toast。

### 2. V150 与服务端个人偏好

- 新建 `sales_app_push_preference`，按员工主键保存总开关及订单、交账、收款、退货、客户申请、拜访、系统七类偏好；无记录默认全开，只读不插行。新增 `POST /sales/app/message/push-settings` 和 `/push-settings/update`，更新支持总开关或部分分类单独保存。
- 当前员工只取 SALES_APP JWT，请求体伪造 `employeeId` 不参与身份判定；更新只接受 JSON Boolean，拒绝字符串、数字、未知分类和空更新。H2/MySQL 共用原子 upsert，更新后返回数据库重读结果。
- `tryPush()` 先经过公司级开关，再检查本人总开关和分类；关闭后标记 SKIPPED，不调用个推，但原有站内业务消息仍正常写入。旧 V146 专项库没有 V150 表时保持原默认开启行为；V150 设置接口本身不使用伪默认值掩盖迁移缺失。
- `providerReady` 仅表示公司开关已开且个推凭据完整，不下发凭据，也不等于设备已有真实推送令牌。公司未配置时页面明确提示「设置会保存，但不会发送手机通知；站内消息不受影响」。

### 3. 自动化、构建与截图复核修复

- 新增 `SalesAppPushPreferenceTest` 5 项，与消息服务原有 17 项合计 22 项通过；覆盖默认不插行、部分保存、严格类型、JWT 员工隔离、伪造 ID 无效、总开关/分类关闭只跳过设备推送及公司级门控。
- Flutter 消息专项 25/25 通过，覆盖模型、真实请求不发送员工 ID、保存成功、保存失败回滚 optimistic 状态和加载失败重试。后端全量 **235/235**、Flutter 全量 **413/413** 通过，`flutter analyze` 无问题，PC **974** 模块构建及后端 package 成功；日志以 `message-settings-*` 留档。
- 第一版截图 `291-message-settings-loaded.png` 实际没有返回箭头，不能仅凭业务测试判定页面完成。补充 `context.canPop() ? pop : go('/mine')` 后，Widget 测试增加返回图标断言，再次执行 analyze 和 Flutter 413/413，并重建、覆盖安装 APK。
- 最终 debug APK SHA-256 为 `4c14739ab643e62833b4fb8ad12b63c299cf6280459d74ca7bbefbe533b18213`，构建日志为 `message-settings-apk-build-final.log`；最终页面证据为 `295-message-settings-persisted.png/xml`，标题、返回箭头、总开关、七类开关和公司未开通提示均真实可见。

### 4. 真实设备、H2 持久化与环境恢复

- 最终包覆盖安装后保留登录和选仓，经 18085 代理访问 18084/g 隔离后端，未连接 8080 或真实业务库。依次从工作台进入「我的→消息设置」，证据为 `288-message-settings-launch.xml`、`289-message-settings-mine.xml`、`290-message-settings-entry.xml`。
- 在真实页面关闭总开关和订单分类后分别显示「设置已保存」，其余分类仍开启，证据为 `292-message-settings-master-off.xml`、`293-message-settings-order-off.png/xml`。H2 同时只有 `E2E_EMP_1` 一行，`PUSH_ENABLED=FALSE`、`ORDER_ENABLED=FALSE`，其余六类 TRUE，最大 Flyway 版本为 150，见 `294-message-settings-h2.txt`。
- 再次覆盖安装返回箭头修复后的最终 APK并重新进入，两个开关仍为关闭，证明采用服务端持久化结果而非一次性本地状态，见 `295-message-settings-persisted.png/xml`。验收结束后恢复总开关和订单分类，`296-message-settings-restored.xml` 与 `297-message-settings-restored-h2.txt` 证明当前八项均为 TRUE。
- 机器结果已合并更新到 `clipboard-response-drop-device-result.json`。本节只完成消息设置切片，真实第三方推送 SDK/令牌/通知到达、真实改密、真实相机、外部地图、其余页面/弹层、MySQL、正式签名、真实手机 GPS 和整体 APP 验收仍未完成；未提交、未推送。

## 二十六、个人资料与修改密码真实设备及恢复验收（2026-11-03）

### 1. 返回导航缺口先红灯后修复

- 截图 `300-change-password-profile.png`、`301-change-password-page-before.png` 实际发现个人资料和修改密码页只有标题、没有返回箭头。两页根因相同：`AppNavBar` 未传 `onBack`，不是没有路由。
- 在 `profile_test.dart` 增加两条返回图标回归，修复前 `change-password-navigation-before.log` 真实出现两次 `Found 0 widgets`；随后为个人资料页补「优先 pop、根路由回 `/mine`」，为修改密码页补「优先 pop、根路由回 `/profile`」，不 pop 空栈。
- 修复后资料/账户/改密专项 **10/10**、后端 `SalesAppProfileServiceTest` **7/7**、Flutter 全量 **413/413** 通过，`flutter analyze` 无问题。最新 debug APK SHA-256 为 `d673c400101dfb0e1db266aba60eaa141ba4071c2aea25d1b4c92cb3f18a03e1`，构建和覆盖安装成功；截图 `306-change-password-profile-final.png`、`308-change-password-page-final.png` 已实际看到两处返回箭头。

### 2. 错误旧密码拒绝且无副作用

- 改密前在 18084/g 隔离环境验证原密码可登录，并保存该专用账号的密码字段和历史快照；基线结果 `307-change-password-baseline.json` 不含密码或令牌。
- 在 APP 输入错误旧密码后，页面真实显示「原密码不正确」，没有成功弹窗，截图/XML `309-change-password-wrong-old.png/xml`。随后逐项比对 H2 当前密码字段、首登标志、密码更新时间和历史快照完全相同，成功审计为 0、密码历史和明文审计命中均为 0，见 `310-change-password-rejected-unchanged.json`。
- 该服务端行为复用既有 `PasswordService`：BCrypt、8～50 位、四类字符至少三类、近三次历史防重用；当前身份来自 SALES_APP JWT，不能由请求体指定其他员工。

### 3. 真实改密、新密码登录与审计复核

- 改用正确旧密码提交后，APP 显示「修改成功」，三个敏感输入框已清空，截图/XML `311-change-password-success.png/xml` 已实际查看；不是以接口调用或 Toast 冒充成功。
- 独立登录验证确认旧密码被拒绝、新密码获得真实 token；H2 密码历史从 0 变为 1，成功敏感审计为 1，明文审计命中为 0，见 `312-change-password-new-login.json`。
- 辅助校验首次把成功用户 ID 错查到 `biz_no`，得到审计 0 并退出 1；按 `OperationLogService.logSensitive` 的实际写入改为 `biz_id` 后复核为 1。该次是验收脚本字段错误，不是改密审计缺失，也不把首次退出 1 记作通过。
- 过滤为 APP 进程后的 `313-change-password-logcat.txt` 未检出本次测试密码。ADB `input text` 命令本身会出现在模拟器系统日志中，因此不宣称整个系统日志无密码，也不把未过滤的全量 logcat 作为无泄漏证据；长期结果和文档均不记录新旧密码值。

### 4. 环境恢复与剩余边界

- 验收后仅在 g 隔离库恢复快照中的原密码字段、首登标志、更新时间和历史；随后独立验证原密码可登录、临时新密码被拒绝，历史恢复为 0，见 `314-change-password-restored.json`。敏感快照已由脚本删除，操作审计保留作为本次真实改密证据。
- 机器结果已合并更新到 `clipboard-response-drop-device-result.json`。本节只完成个人资料/改密切片；真实相机、外部地图、具备指纹硬件的设备、其余页面/弹层、MySQL、真实第三方推送、正式签名、真实手机 GPS 和整体 APP 验收仍未完成，未提交、未推送。

## 二十七、新建空拜访计划修复与签到离店设备闭环（2026-11-03）

### 1. 设备发现空计划假成功，前后端回归先红灯

- 在旧包新建拜访计划时未添加任何门店，点击保存却直接返回并提示「拜访计划已保存，共 0 家」，证据为 `320-visit-plan-empty-validation.png/xml`。这是真实设备发现的业务缺口，不把 Toast 当作计划有效。
- Flutter 在 `visit_plan_edit_page_test.dart` 增加「新建空计划不调用保存、不清草稿、不返回成功」回归，修复前 `visit-plan-empty-before-flutter.log` 退出 1，实际找不到「请至少添加一家拜访门店」。后端在 `SalesVisitPlanTest` 增加空新建拒绝及已有 SELF 计划清空 PENDING 的成对用例，修复前 `visit-plan-empty-before-backend.log` 退出 1，空保存没有抛出业务异常。
- 复验选择当时无计划的 11-04，避免把旧操作已产生的 11-03 零明细 SELF 计划误当成 `source=null` 新建场景；没有清理或修改真实业务库。

### 2. 双重拦截但保留已有计划清空契约

- Flutter `_submit()` 只在 `source == null && items.isEmpty` 时本地提示并返回，不调用保存服务、不清草稿、不 pop；已有 SELF 计划的删空行为不被客户端一刀切。
- 后端 `SalesVisitPlanService.savePlan()` 将计划创建/更新延后到明细规范化、客户归属校验、去重及空新建检查之后；新计划空明细抛「请至少添加一家拜访门店」，已有 SELF 计划仍按整次保存契约只清空 PENDING，VISITING/COMPLETED 保留规则不变。未新增迁移。
- 修复后 Flutter 计划编辑专项 **4/4**、后端计划专项 **7/7** 通过；Flutter 全量 **414/414**、`flutter analyze` 无问题，后端全量 **236/236**、BUILD SUCCESS。对应日志为 `visit-plan-empty-after-*`、`visit-plan-empty-flutter-full.log`、`visit-plan-empty-flutter-analyze.log`、`visit-plan-empty-backend-full.log`。

### 3. 重建并部署到同一隔离环境

- 首次后端 package 因运行中的 18084 旧进程占用 JAR、无法重命名为 `.original` 而退出 1；停止该隔离实例后重新 package 成功，再以相同 g 隔离 H2、18084 端口和上传目录重启，未启动第二个后端。最终日志为 `visit-plan-empty-backend-package.log`、`visit-plan-empty-backend-device.log`。
- 新 debug APK 使用原 `API_BASE=http://192.168.1.3:18085/api` 注入，构建及覆盖安装成功，SHA-256 为 `af272d5474881fc08355e888494bc3e1314b974eda87656352d450506e3343b7`，见 `visit-plan-empty-apk-build.log`、`visit-plan-empty-apk.sha256`。登录和选仓状态保留，仍经 18085 代理访问 18084，未连接 8080。

### 4. 空保存、真实计划与有效拜访逐层复核

- 在新包 11-04 编辑页不添加门店直接保存，UI XML 实际出现「请至少添加一家拜访门店」，仍停留在「安排拜访计划」且保存按钮保留，没有「共 0 家」成功提示，见 `324-empty-new-plan-rejected.xml`。当时只读 H2 仍只有此前 11-01、11-02 和 11-03 的计划，11-04 没有新增主表或明细。
- 随后从真实客户选择器添加 `E2EC001`，保存后页面显示「拜访计划已保存，共 1 家」及「明天 1家·1待」，H2 真实生成 `VPBE1D9792CB16`／`PID6BBD4ADE272`，状态 PENDING，证据为 `325-visit-customer-picker.xml`、`326-plan-with-customer.png/xml`、`327-plan-save-success.png/xml`。
- 为验证当天执行链，在此前 11-03 零明细 SELF 计划中添加同一隔离客户并保存，再进入签到。原生定位返回模拟器实际 GPS 后生成 `VRBD8797E87768`，页面显示签到成功、拜访中及真实签到时间；H2 保存经纬度、1m 精度、原生采集时间并关联当天计划 `VP186CA54CC781`／明细 `PI2B2408212EA1`，证据为 `331-today-plan-saved.xml`、`332-visit-checkin-form.png/xml`、`333-visit-checkin-success.png/xml`。
- 离店选择「仅沟通」，填写 `E2E visit communication 20261103`，按后台默认非必拍规则不添加照片，再主动获取一次原生定位并提交。页面显示「本次拜访已完成／服务端判定为有效拜访」及真实离店时间；H2 记录为 COMPLETED、COMMUNICATION、VALID_VISIT=1，计划明细同步 COMPLETED，见 `334-visit-result-form.xml`～`337-visit-checkout-result.png/xml`、`340-visit-plan-chain-h2.txt`。
- 返回计划后今日统计为已完成 1 家、待拜访 0 家、完成率 100%；从该明细进入详情，回读同一拜访编号、仅沟通结果、沟通文本和签到/离店位置，见 `338-plan-after-checkout.png/xml`、`339-visit-record-detail.png/xml`。机器结果已合并到 `clipboard-response-drop-device-result.json`。
- 本节只完成空计划修复和「计划→签到→沟通结果→离店→详情」模拟器切片；真实手机 GPS、真实相机、订单/收款/退货 refs 的逐类设备操作、外部地图、PC 视觉、其余页面/弹层、MySQL、第三方推送、正式签名和整体 APP 验收仍未完成，未提交、未推送。

## 二十八、PC 拜访计划真实浏览器代建与催办验收（2026-11-03）

### 1. 今日、明日计划从 PC 真实回读

- 复用独立 headless Edge＋CDP 模式，以 9225 端口和独立 profile 登录 5174，进入 `/sales/visit-plan`；实际链路为 5174 → 18084 → g 隔离 H2，没有使用 8080 或真实业务库。
- 通过 QueryBar 显式点击「查询」后，11-03 唯一计划 `VP186CA54CC781` 的列表显示 1 家、待拜访 0、已完成 1；详情回读业务员自建、有效拜访 1、`E2EC001`、沟通结果及 `2026-11-03 01:26:12` 签到、`2026-11-03 01:30:39` 离店，与上一节 APP/H2 链一致。截图 `342-pc-visit-today-list.png`、`343-pc-visit-today-detail.png` 已实际查看。
- 11-04 `VPBE1D9792CB16` 详情回读业务员自建、计划门店 1、已完成 0、有效拜访 0、待拜访和同一隔离客户；列表、基础字段和执行统计均来自真实 page/detail 接口。

### 2. 空客户拦截、后台代建与真实站内催办

- 在代建弹窗只填业务员、不填客户时点击保存，页面提示「请至少添加一个拜访客户」，Network 中没有 `/sales/admin/visit-plan/create` 请求；不是先写空计划再补提示。证据为 `344-pc-visit-create-empty-validation.png`。
- 随后填写 11-05、`E2ES001`、计划备注、`E2EC002`、09:30 和明细备注，真实创建 `VPA072D008623E`，成功反馈明确返回计划号和 1 家门店，见 `345-pc-visit-create-form.png`、`346-pc-visit-admin-created.png`。重新按日期筛选并打开详情，确认来源后台代建、PENDING、计划时刻和备注均正确。
- 点击「催办业务员」后返回 `SN52BA9DCED387`，页面显示接收业务员和该真实消息号，见 `348-pc-visit-remind.png`。H2 SELECT-only 复核：ADMIN 主计划及明细各 1 条，客户/日期/时刻/备注匹配；通知接收人为 `E2E_EMP_1`，类型和深链均为 VISIT，linkId 为上述计划且未读，匹配计数为 1，见 `349-pc-visit-admin-remind-h2.txt`。推送状态为 SKIPPED，本节只证明站内消息落库，不证明第三方推送已到达。

### 3. 验收脚本修正与结果边界

- 首轮脚本已完成今日/明日详情和真实代建，但误用 `innerText` 断言 readonly input 的来源、日期和备注，因这些值不属于 innerText 而退出 1；该次是验收脚本假失败，不是页面字段缺失。失败日志保留为 `pc-visit-plan-cdp-first-run.log`，首轮没有执行催办。
- 修正为读取 input.value 后，复用首轮已创建的 `VPA072D008623E` 完成详情和催办，没有重复代建。最终 `pc-visit-plan-cdp.log` 退出 0，浏览器 Runtime 异常为 0，page/detail/remind 等业务请求均 HTTP 200，结构化结果见 `pc-visit-plan-result.json`。
- H2 首次连接尝试把 `ACCESS_MODE_DATA=r` 与 `AUTO_SERVER=TRUE` 组合，H2 明确不支持而未连接；最终去掉该不兼容参数，仅执行 SELECT 查询成功，没有把首次连接失败记为业务失败或通过。
- 本轮只新增隔离验收脚本、截图、H2 证据和文档，没有修改 PC/APP/后端生产代码，因此没有重跑 Flutter、后端或 PC 全量构建。当前完成的是屏 35 主流程切片；逾期未访、无权限角色、更多视口、APP 对 ADMIN 计划的只读边界及完整视觉仍待验收，整体 APP 仍未完成，未提交、未推送。

## 二十九、APP 后台代建只读、根路由返回与催办深链闭环（2026-11-03）

### 1. ADMIN 只读与根计划页返回先完成设备核对

- 在雷电打开 PC 代建的 11-05 计划，页面显示「该日计划由后台代建，如需调整请联系后台」、备注 `E2E PC admin plan`、联调客户二、待拜访、计划 09:30 和 `E2E admin item`，见 `352-admin-plan-selected.xml/png`。点击「安排拜访计划」后仍只显示后台代建提示，没有客户编辑、添加或保存按钮，见 `353-admin-plan-readonly-editor.png`。服务端继续拒绝 ADMIN 整次保存和 quickAdd，不把 Flutter 隐藏控件当成权限边界。
- 离店成功页使用 `context.go('/visit/plan')` 时，计划页可能成为根路由，旧 `maybePop` 在该情况下静默无效。新增 Widget 回归先失败后，顶部返回改为 `context.canPop()` 时 pop、否则 `context.go('/home')`；当时 Flutter 全量 415/415、analyze 通过。安装对应包后，`357-root-plan-back-home.xml/png` 实际回到工作台，不再停留在无响应页面。

### 2. 真实消息暴露 VISIT 深链错误，回归先固定旧行为

- PC 催办消息 `SN52BA9DCED387` 在 APP 消息中心显示红点未读「拜访计划催办」，全部未读为 1，内容为 2026-11-05、1 家门店待拜访，见 `358-message-center-reminder.xml/png`。打开后详情显示「拜访 · 2026-11-03 01:52 · 已读」和「查看关联单据（拜访）」，见 `359-message-reminder-opened.xml/png`。
- 旧实现点击关联按钮实际进入「拜访记录」，展示本周历史、有效拜访和仅打卡统计，没有进入 11-05 的 `VPA072D008623E`，因此 `360-message-visit-deep-link.xml/png` 是失败证据，不计为通过。H2 SELECT-only 随后确认该消息 `notify_type/link_type=VISIT`、`link_id=VPA072D008623E`、`is_read=TRUE`、`read_at=2026-11-03 02:17:35.417434`，见 `361-message-reminder-read-h2.txt`；`push_status=SKIPPED`、`push_channel=INAPP`，只证明站内消息和已读回写。
- 新增 Flutter 路由断言修复前真实失败：期望 `/visit/plan?planId=VP1`，实际 `/visit/records`，见 `message-visit-deep-link-before-flutter.log`。后端七天计划测试新增 `planId=VP0` 断言也先失败，见 `message-visit-deep-link-before-backend.log`。两条红灯分别固定了错误路由和返回模型缺少计划主键的根因。

### 3. 按真实 planId 修复，不从消息文案猜日期

- `MessageDestination` 将 VISIT 映射为 `/visit/plan?planId=<真实 linkId>`；`SalesVisitPlanService.getPlans()` 对七天中的每天返回 `planId`（无计划日期为 null），`VisitPlanDay` 同步解析该字段，`/visit/plan` 路由传入 `initialPlanId`。
- 计划页只在首次成功加载时按 planId 选中一次对应日期；找不到时显示「未找到关联的拜访计划，可能已超出未来 7 天范围」，不静默展示今天。消息详情使用 push 打开计划页，因此计划页返回应回到原消息详情；普通根计划页仍保留上一节的 `/home` 回退。
- 新增「按 planId 选中后台代建日期」和「关联计划不在七天窗口时明确提示」两个 Widget 回归。修复后 Flutter/后端专项退出 0；全量结果为 Flutter analyze `No issues found`、Flutter 417/417、后端 236/236、BUILD SUCCESS，证据为 `message-visit-deep-link-after-*.log`、`message-visit-deep-link-flutter-analyze.log`、`message-visit-deep-link-flutter-full.log`、`message-visit-deep-link-backend-full.log`。未新增迁移。

### 4. 构建和安装异常如实记录，更新包完成同消息复验

- 后端第一次独立 package 在 spring-boot repackage 阶段失败：Windows 上运行中的旧 18084 后端占用 JAR，无法将 `erp-wms-tms-backend-0.1.0-SNAPSHOT.jar` 重命名为 `.jar.original`，见 `message-visit-deep-link-backend-package.log`。这不是全量测试失败；236 项测试已在之前独立通过。停止旧进程后重试 package 成功，见 `message-visit-deep-link-backend-package-retry.log`，随后使用同一 g 隔离 H2 在 18084 启动更新后端。
- 新 debug APK 构建成功，SHA-256 为 `0b58db311338874a6473348d556d61f92aca86e9a47d1a87222a071b43d3ca98`，见 `message-visit-deep-link-apk-build.log` 和 `.sha256`。第一次 `adb install -r` streamed install 长时间无输出，不能记为成功；停止该安装任务后改用 `adb install --no-streaming -r`，日志明确 `Performing Push Install`、文件推送完成和 `Success`，见 `message-visit-deep-link-apk-install-nonstreaming.log`。安装后回到桌面（362），重新启动 APP 会话和仓库仍保留（363）。
- 从消息中心重新打开同一已读消息（364~365），点击关联按钮后实际进入「拜访计划」而非「拜访记录」，11月5日日期按钮为 selected，页面完整显示后台代建提示、`E2E PC admin plan`、联调客户二、待拜访、计划 09:30 和 `E2E admin item`，没有「未找到关联」提示，见 `366-message-visit-deep-link-fixed.xml/png`。点击返回后回到同一「消息详情」，见 `367-deep-link-back-to-message.xml/png`，push 返回栈正确。
- 最终 H2 365 SELECT-only 复核：`VPA072D008623E` 为 2026-11-05、ADMIN、业务员 `E2ES001`，明细 `E2EC002`、09:30、PENDING；`SN52BA9DCED387` 的 linkId 精确对应该计划、已读且 read_at 非空，匹配消息数为 1。第三方推送仍未验证。

### 5. 保留边界

- 本节只完成 APP 后台代建只读、根路由返回和 PC 催办→站内消息→已读→VISIT 对应计划→返回的设备切片。PC 逾期未访、无权限角色、更多视口和完整视觉仍待验收；代码摸排尚未看到后台代建 today+6 上限（服务仅拒绝过去日期、日期输入只有 min），后续须先补回归再决定修复，不在本节记为已完成。
- 真实相机、外部地图、订单/收款/退货 refs 的逐类设备操作、MySQL、第三方推送、正式签名、真实手机 GPS、其余页面/弹层和整体 APP 验收仍未完成；当前包仍为 debug 验收包，未提交、未推送、未合 main、未上线。

## 三十、PC 后台代建计划七天日期窗口闭环（2026-11-03）

### 1. 红灯固定旧服务缺口，前后端使用同一窗口

- V2.1 §4A-A3 明确 APP 按日规划未来 7 天；PC 条款没有另设不同窗口。若后台允许代建到窗口外，APP 七天列表将无法看到该计划，因此本次把 PC/APP 统一为 `today~today+6`，不新增迁移。
- `SalesVisitPlanTest.pcCreateRejectsDateOutsideSevenDayWindowButAllowsLastDay` 同时固定 today+7 拒绝和 today+6 允许。旧实现执行该用例真实失败：期望抛出异常但实际接受，且计划/明细计数断言尚未到达；证据为 `pc-visit-window-before-backend.log`。这是后端红灯证据，前端只做了修复后浏览器验收，不宣称有前端修复前红灯。
- `SalesVisitAdminService.planCreate` 复用同一个 `today`，先拒绝过去日期，再拒绝 `today+6` 之后的日期；校验位于人员、客户查询和 INSERT 之前。`AdminVisitPlan.vue` 使用本地日期偏移生成 `min/max`，并在保存前再次校验，避免手工修改 DOM 后绕过日期控件。

### 2. 自动化和构建结果

- 修复后 `SalesVisitPlanTest` 8/8 通过，见 `pc-visit-window-after-backend.log`；后端全量日志逐项汇总为 47 个测试类、237 项测试，Failures=0、Errors=0、Skipped=0，BUILD SUCCESS，见 `pc-visit-window-backend-full.log`。
- PC 前端 974 模块构建成功，见 `pc-visit-window-frontend-build.log`。停止占用 JAR 的旧 18084 后端后，`mvn -o -DskipTests package` 退出 0、BUILD SUCCESS，见 `pc-visit-window-package.log`；更新 JAR 继续使用同一 g 隔离 H2 和上传目录在 18084 启动，启动日志为 `pc-visit-window-backend-device.log`。未连接 8080 或真实业务库。

### 3. 真实浏览器、直接接口和 H2 三层复核

- 复用 5174→18084→g 隔离 H2 的真实 Edge/CDP 链路。日期输入实际为 min=`2026-11-03`、max=`2026-11-09`、默认值=`2026-11-03`；随后用原生 input setter 手工注入窗口外 `2026-11-10`、业务员 `E2ES001` 和客户 `E2EC002` 并点击保存。
- 页面显示「只能代建今天起未来 7 天内的拜访计划」，弹窗保持打开，UI 的 create 请求为 0，浏览器 Runtime 异常为 0；截图 `368-pc-visit-window-rejected.png` 已实际查看，结构化结果见 `pc-visit-window-result.json`。
- 同一浏览器随后绕过 UI 校验直接 POST `/api/sales/admin/visit-plan/create`，更新后服务返回 HTTP 400、code=400、同一中文错误，`accepted=false`。脚本在服务端直调前已保存 UI 请求快照并完成零请求断言，避免直接 API 请求污染 UI 结论。
- 最后对 g 隔离 H2 仅执行 SELECT：`2026-11-10`、`E2ES001` 的计划计数和关联明细计数均为 0，见 `369-pc-visit-window-h2.sql/txt`。因此本地拦截、服务端兜底和数据库零写入均有独立证据。

### 4. 保留边界

- 本节只完成 PC 后台代建七天日期窗口；未修改 Flutter/APP，无需为此重新构建或安装 APK，最新 debug APK 仍为 SHA-256 `0b58db31…ca98`。PC 逾期未访、无权限角色、更多视口和完整视觉仍待验收。
- 真实相机、外部地图、订单/收款/退货 refs 的逐类设备操作、MySQL、第三方推送、正式签名、真实手机 GPS、其余页面/弹层和整体 APP 验收仍未完成；未提交、未推送、未合 main、未上线。

## 三十一、PC 过去日期待拜访逾期口径闭环（2026-11-03）

### 1. 后端和真实浏览器均先复现旧行为

- 原 `planDetail` 只在计划日为当天且 planned_at 早于当前时间 2 小时时计算逾期，过去日期仍为 PENDING 的明细反而永远不逾期，与「计划时间与签到记录计算逾期未访」不符。
- 新增 `pcDetailMarksPastPendingItemsOverdueWithoutMarkingCompletedItems`：昨天 PENDING 明细必须为 overdue=true，COMPLETED 必须为 false，统计只计 1 条。旧实现真实失败，实际 overdue=false，见 `pc-visit-overdue-before-backend.log`。
- 在 g 隔离库准备 `VPE2EOVERDUE01`（2026-10-31、SELF）及 `PIE2EOVERDUE001`（E2EC002、09:00、PENDING、无拜访记录）专用夹具，见 `371-pc-visit-overdue-fixture.sql/txt`；没有修改真实业务库。同一 CDP 脚本先在旧 18084 后端上真实失败：页面「逾期未访」为 0，明细无 overdue class，见 `pc-visit-overdue-before-cdp.log`。

### 2. 修复口径与自动化

- 服务端把计划日解析为 LocalDate：过去日期的 PENDING 明细直接计逾期；当天仍保留计划时刻早于当前 2 小时的规则；未来、VISITING 和 COMPLETED 不计。过去日期即使没有 planned_at，也不能再因缺少当天时刻而漏掉逾期。
- PC 页头、统计卡说明和警告文案同步为「过去日期仍待拜访，或当天计划时刻超 2 小时未签到」，逾期值与标志仍完全使用后端结果，不在前端另算一套。
- 修复后 `SalesVisitPlanTest` 9/9 通过，见 `pc-visit-overdue-after-backend.log`；后端全量逐项汇总为 47 个测试类、238 项，Failures=0、Errors=0、Skipped=0，见 `pc-visit-overdue-backend-full.log`。PC 974 模块构建通过，见 `pc-visit-overdue-frontend-build.log`。停止旧后端后 package 成功，更新 JAR 继续使用同一 g 隔离 H2 在 18084 启动，见 `pc-visit-overdue-package.log` 和 `pc-visit-overdue-backend-device.log`。

### 3. 更新后真实 PC/API 验收

- 同一浏览器脚本复验过去计划：详情标题为 `VPE2EOVERDUE01`，逾期卡值为 1 且带 diff 样式，E2EC002 明细显示 09:00、逾期未访、待拜访并带 overdue class，警告说明完整；真实 detail API 返回 HTTP 200、`overdueCount=1`、`items[0].overdue=true`。截图 `372-pc-visit-past-overdue.png` 已实际查看。
- 非逾期对照使用原有未来计划 `VPA072D008623E`（2026-11-05、09:30、PENDING）：页面逾期卡为 0、无逾期行或警告，API 的 overdueCount=0、明细 overdue=false。截图 `373-pc-visit-future-not-overdue.png` 已实际查看。
- 最终 `pc-visit-overdue-cdp.mjs` 退出 0，浏览器 Runtime 异常为 0，结构化结果见 `pc-visit-overdue-result.json`。修复前后使用同一页面、同一夹具和同一断言，避免把断言变化当成修复。

### 4. 保留边界

- 本节只完成 PC 过去日期待拜访逾期口径；没有修改 Flutter/APP，无需重建或重装 APK，最新 debug APK 仍为 `0b58db31…ca98`。PC 无权限角色、更多视口和完整视觉仍待验收。
- 真实相机、外部地图、订单/收款/退货 refs 的逐类设备操作、MySQL、第三方推送、正式签名、真实手机 GPS、其余页面/弹层和整体 APP 验收仍未完成；未提交、未推送、未合 main、未上线。

## 三十二、PC 拜访计划无权限/只读权限与人员数据范围闭环（2026-11-03）

### 1. 后端和真实浏览器均先复现只读空列表

- 新增 `pcPageUsesSalesmanCodeForExplicitEmployeeScope`：显式 `SALESMAN=E1` 数据范围内只应返回 S001 的 `VP-SCOPE`，范围外 S002 的 `VP-OTHER` 不得出现在列表，直接查看其详情仍须拒绝。旧 `planPage` 使用单列 `.salesman("p.salesman_code")`，把员工档案 ID 解析成姓名后又与编号列比较，导致合法计划全部被过滤；回归真实红灯为 expected=1、actual=0，见 `pc-visit-permission-before-backend.log`。
- 真实 RBAC 只读账号使用 `SALESMAN=E2E_EMP_1`（员工编号 E2ES001）进入同一 PC 页面，按钮权限已经生效但列表为「暂无数据、共 0 条」，脚本等待专用计划超时，见 `pc-visit-permission-before-cdp.log`。因此本次不是只验证按钮隐藏，而是同时修复了合法只读数据不可见的问题。

### 2. 两列人员匹配修复与自动化

- `SalesVisitAdminService.planPage` 改为 `.salesman("p.salesman_name", "p.salesman_code")`：显式员工范围正确匹配编号列，空编号历史数据继续沿用唯一姓名回退，范围外人员仍被过滤；没有改用 ALL、超管或删除数据范围制造通过，也没有新增迁移。
- 修复后 `SalesVisitPlanTest` 10/10 通过，见 `pc-visit-permission-after-backend.log`；后端全量逐项汇总为 47 个测试类、239 项，Failures=0、Errors=0、Skipped=0，见 `pc-visit-permission-backend-full.log`。停止旧后端后 package 成功，更新 JAR 继续连接同一 g 隔离 H2 并在 18084 运行，见 `pc-visit-permission-package.log`、`pc-visit-permission-backend-device.log`。

### 3. 真实 RBAC、PC 路由、按钮、接口和 H2 复核

- `pc-visit-permission-cdp.mjs` 通过真实 RBAC API 创建无权限角色和只读角色及用户；只读角色只授予 `sales`、`sales.visit_plan` 菜单路径和 `sales.visit_plan.view`，没有 edit。临时密码运行时随机生成，只用于当次登录，不写入脚本日志、结果或长期文档；演练在 5174→18084→g 隔离库完成。
- 无权限账号直接访问 `/sales/visit-plan` 回到 `/dashboard`，计划页和代建按钮均不可用；page/detail/create/remind 分别返回 HTTP 403、code=403，权限点分别为 view/view/edit/edit。截图 `374-pc-visit-no-permission.png` 已实际查看。
- 只读账号真实进入计划页并看到 6 条范围内计划及 `E2E overdue browser fixture`，代建按钮隐藏；详情可见 `VPE2EOVERDUE01` 和逾期未访，催办按钮隐藏。page/detail 均 HTTP 200、code=0，create/remind 均 HTTP 403、code=403；截图 `375-pc-visit-view-only-list.png`、`376-pc-visit-view-only-detail.png` 已实际查看，浏览器 Runtime 异常为 0，结构化结果见 `pc-visit-permission-result.json`。
- 最终 CDP 脚本退出 0。随后只读查询 g 隔离 H2：被拒绝 create 的计划、关联明细和被拒绝 remind 的消息均为 0；历次演练共 6 个临时账号全部为 DISABLED，无权限角色 menu/func 授权均为 0，只读角色没有 edit，见 `377-pc-visit-permission-h2.sql/txt`。临时角色和停用账号保留审计关系，未强行删除。

### 4. 保留边界

- 本节只完成 PC 拜访计划权限边界和对应数据范围修复；未修改 Flutter/APP，无需重建或重装 APK，最新 debug APK 仍为 `0b58db31…ca98`。PC 更多视口和完整视觉仍待验收。
- 真实相机、外部地图、订单/收款/退货 refs 的逐类设备操作、MySQL、第三方推送、正式签名、真实手机 GPS、其余页面/弹层和整体 APP 验收仍未完成；未提交、未推送、未合 main、未上线。

## 三十三、离店三类真实单据关联与重复拜访计划指针修复（2026-11-03）

### 1. 三类 refs 首轮设备闭环成功，但计划详情暴露真实红灯

- 在 g 隔离库先只读筛选三张均属于 `E2EC001` / `E2ES001` 的源单：订单 `XSDD202611020001`、收款 `XSFH202611010001`、退货 `XTSQ202611010004`，见 `379-visit-refs-candidates.sql/txt`。没有为通过验收改源单归属或状态。
- 雷电真实签到生成 `VR8D94F516BEEF`，随后同时选择 ORDER/RECEIPT/RETURN 并逐字段填写上述单号，完成原生单次定位离店。页面显示服务端判定有效拜访及离店时间 `2026-11-03 06:38:43.0`，返回计划后为已完成 1 家、完成率 100%，证据 383~391。
- 从计划进入详情却打开旧 `VRBD8797E87768`，不是刚完成的 `VR8D94F516BEEF`，截图/XML 392 是失败证据而非通过证据。H2 393 进一步证明新记录已正确保存三类结果和 refs，但 `PI2B2408212EA1` 仍为 COMPLETED 且 `visit_record_id` 指向旧记录；因此不是离店写入失败，而是重复拜访后的计划关联错误。

### 2. 自动化先复现旧行为，再做最小修复

- 新增 `SalesVisitRecordTest.secondCheckinAfterCompletedRewiresPlanItemToLatestRecord`：第一次签到/离店后再次签到，应生成第二条拜访记录但不新增同客户计划明细，明细应重新 VISITING 并指向第二次记录，第二次离店后再 COMPLETED，第一次历史记录仍可独立查看。
- 旧实现真实红灯：`expected: "VISITING" but was: "COMPLETED"`，见 `394-visit-repeat-checkin-before.log`。根因是 `ensureItem` 会复用已有 COMPLETED 明细，而签到只更新 PENDING 明细，导致新记录虽写入 `plan_item_id`，计划明细却保留旧指针。
- `SalesVisitRecordService.checkin` 最小改为允许 `PENDING/COMPLETED → VISITING`，同时更新 `visit_record_id`；离店原有 `VISITING → COMPLETED` 不变。没有新增迁移，没有直接 UPDATE 隔离库制造通过，也没有删除历史拜访。

### 3. 回归、构建和修复后设备/H2 三方复验

- 修复后 `SalesVisitRecordTest` 8/8 通过，后端全量逐项汇总为 **240 项，Failures=0、Errors=0、Skipped=0**，见 `395-visit-repeat-checkin-after.log`、`396-visit-repeat-checkin-backend-full.log`。
- 首次 package 因运行中的旧 18084 后端占用 JAR 而无法 rename；停止旧任务后原样重试成功，见 `397-visit-repeat-checkin-package.log`。更新 JAR 继续连接同一 g 隔离 H2 在 18084 启动，日志为 `398-visit-repeat-checkin-backend-device.log`，未触碰 8080 或真实业务库。
- 修复后真实设备再次签到生成 `VR18E0FC0FEA13`，再次选择三类结果、填写同一组真实单号并有效离店，见 404~407。计划详情现在打开最新记录，显示三类结果、三张单号及签到/离店定位，截图/XML 409 已实际查看。
- 最终 H2 410：`VR18E0FC0FEA13` 为 COMPLETED、ORDER/RECEIPT/RETURN、valid=1；refs 含订单金额 2.00 和客户 E2EC001 快照。`PI2B2408212EA1` 为 COMPLETED 且指向最新记录，同客户计划明细计数为 1；旧 `VRBD8797E87768`、`VR8D94F516BEEF` 均保留。订单仍 PENDING/2.00，收款仍 APPROVED/68.00，退货仍 PENDING/66.00/inbound=0，拜访引用未篡改源单业务状态。

### 4. 验收分工与保留边界

- 按用户 2026-11-03 决定，**真实相机、外部地图、第三方推送转人工验收**：不宣称这些能力已由本次自动化或模拟器验收通过，也不再让它们阻塞其余自动化、模拟器和浏览器工作。既有无地图应用提示、站内消息和 `pushStatus=SKIPPED` 证据仍只代表各自范围。
- 本节只完成后端最小修复及三类 refs/重复拜访计划详情的设备闭环；未修改 Flutter，无需重建或重装 APK，当前 debug APK SHA-256 仍为 `0b58db31…ca98`。其余页面/弹层、更多视口、完整视觉、MySQL、正式签名、真实手机 GPS、实体硬件和整体 APP 验收仍未完成；未提交、未推送、未合 main、未上线。

## 三十四、客户档案变更驳回闭环与审核状态说明修复（2026-11-03）

### 1. 联系人单字段申请与 PC 真实驳回

- 在 g 隔离库经真实 APP 对 `K000001` 仅修改联系人并提交 `CAE0623DB29C24`。提交前/后快照证明 PENDING 时正式客户仍为 `Owner1101Changed`，定位 121.48/31.24、手机号、门店照片及地址均保持原值；请求载荷只有联系人，不含 mobile、longitude、latitude、addresses 或 storePhoto 键，证据 415~421。
- 5174 的真实 `AdminCustAudit.vue` 经 18084 后端完成 PC 验收：空驳回原因本地提示且 reject 请求数为 0；填写原因后只发送 1 次 reject，HTTP 200。详情只有联系人一行 before/after 变更，定位未变；列表和详情均回读 REJECTED、完整原因和审核时间，截图 422~425，结构化结果见 `pc-customer-change-reject-result.json`。
- 服务端沿用 `UPDATE ... WHERE status='PENDING'` 原子抢占和事务提交后通知；本切片没有修改后端生产代码，也没有直接 UPDATE 隔离库制造业务状态。

### 2. APP 驳回状态、独立重提和消息深链

- APP 列表及详情显示旧申请已驳回、完整原因及联系人 `Owner1101Changed → Owner1101Reject1103`（426~427）；正式客户与地址未被驳回改写。
- 从旧 REJECTED 行点击「重新提交」进入该客户的新变更表单，表单按正式档案重新加载，而不是沿用已拒绝值；独立提交生成 `CA378DA61D6637` / PENDING，旧 REJECTED 历史仍保留，证据 429~430。
- 驳回消息 `SN86574699AD2B` 在 APP 消息中心可见，打开详情后真实标记已读；点击「查看关联单据（档案变更）」进入档案变更进度，同时看到新 PENDING 和旧 REJECTED，证据 433~435。H2 436 复核 `notifyType=CUSTOMER_APPLICATION`、`linkType=CUSTOMER_CHANGE`、`linkId=CAE0623DB29C24`、`is_read=TRUE`，驳回消息计数为 1；`pushStatus=SKIPPED`、`pushChannel=INAPP`，只证明站内消息，不证明第三方推送。

### 3. 详情说明错误按红灯回归最小修复

- 设备证据 427 同时暴露旧说明把「已通过/已撤回」一并描述为不修改档案，与审核通过实际按快照回写正式档案的规则相反。新增 Widget 回归后，旧实现真实失败，见 437；仅在 `customer_change_list_page.dart` 改为一行准确说明：「审核通过后按变更内容回写，已驳回/已撤回不会修改正式档案」。
- 修复后专项测试通过（438），Flutter analyze 无问题（439），全量 **418 项**测试通过（440）。debug APK 构建成功（441），SHA-256 为 `6bf5ce13fca5cc78df303e45d242951ecb2669ff7ff71b7913f220a4b6d650b1`（442），覆盖安装成功（443）；重装后登录态和选仓保留，并重新走消息已读/深链及驳回详情，设备 448 已实际显示修正文案。APK 重装和 UIAutomator 过渡期间曾出现 null root / dump 暂缺，等待页面实际导航后重试成功，没有据此宣称页面失败。

### 4. 保留边界

- 本节完成档案变更驳回、独立重提、站内消息已读与深链，以及说明文案修复；未重跑后端全量，最近已执行的后端全量仍为上节 240/240。真实相机、外部地图、第三方推送继续按人工验收分工处理。
- 其余页面/弹层、更多视口、完整视觉、MySQL、正式签名、真实手机 GPS、实体硬件和整体 APP 验收仍未完成；当前包仍是 debug 验收包，未提交、未推送、未合 main、未上线。

## 三十五、订单审核通知生产链与三类消息深链验收（2026-11-05）

### 1. 先证明 ORDER 消息缺少生产者，再做最小后端修复

- 原实现已有 ORDER 类型白名单、偏好和 APP 路由，但普通订单审核和快速开单内联审核都没有生成业务员消息；H2 449 的 9 条候选消息中 ORDER 为 0。
- 新增 `SalesAppEventNotificationTest.orderAuditNotifiesSalesmanAfterCommitWithoutDuplicates`，覆盖审核回滚不通知、正常提交后仅一条、请求体伪造 `employeeId=E2` 不影响真实收件人、订单号正文与 ORDER 深链、重复审核不通知，以及快速开单审核和后续普通审核不双发。旧实现真实失败为审核提交后消息 0 条，见 `459-order-notification-before.log`，不是编译失败或预设通过。
- `OrderController` 的普通审核和快速开单审核统一改为 `WHERE order_id=? AND status='PENDING'` 条件更新；只在审核成功后按订单真实 `salesman_code` 关联正常员工档案取得收件人，并调用 `notifyAfterCommit`。没有有效员工档案时跳过消息，不阻断订单审核；没有新增迁移或外部依赖，没有直接 UPDATE 隔离库制造消息。
- 修复后订单通知、改单和配送方式三个专项合计 **23/23** 通过（460）；后端全量 **241 项，Failures=0、Errors=0、Skipped=0**（461），package 成功（463），更新后的 JAR 继续连接同一 18084/g 隔离 H2。

### 2. PC 真实审核产生唯一消息，APP 完成已读与订单深链

- 在 5174 的真实 `/sales-order` 页面审核 `XSDD202611020001`：只发送 1 次 `/sales/order/audit`，HTTP 200，列表回读已审核，浏览器运行错误为 0；截图 464/465、脚本重试日志 468 和 `pc-order-audit-result.json` 已保留。首次驱动误用 `/sales/sales-order` 导致超时，未发送审核请求，修正为实际路由后复验成功。
- 审核后 H2 471 只读复核订单为 APPROVED，生成唯一 `SN293620566692`：`employeeId=E2E_EMP_1`、`notifyType/linkType=ORDER`、`linkId=SO2A146220D7`，当时未读；推送仍为 `SKIPPED/INAPP`。
- APP 重启后登录态失效，通过用户明确授权的正式用户管理接口仅重置 g 隔离库 `e2esales` 会话；临时密码只在进程内存使用，未写入脚本、日志、机器结果或长期文档。主机 IPv4 重启后变为 `192.168.1.2`，APP 服务器设置更新为 `http://192.168.1.2:18085/api`，仍经同一隔离代理访问 18084，没有连接 8080 或真实库。
- 真实工作台出现未读标记，消息中心及订单筛选均显示「订单审核通过 / 订单 XSDD202611020001 已审核通过」（476~478）；打开详情后显示已读，点击「查看关联单据（订单）」进入正确订单详情，回读待发货、内勤已审核、¥2.00、联调一号仓、客户、业务员和商品明细，随后返回原消息详情（479~481）。
- 最终 H2 482 复核消息已读、`read_at=2026-11-05 07:19:21.659917`、ORDER 消息总数仍为 1，订单仍为 APPROVED。H2 控制台中文为 GBK 乱码，不用于中文断言，中文只以真实 PC/APP 页面回读为准。

### 3. RECEIPT 与 HANDOVER 真实深链补齐

- 收款消息 `SN6E2CBE8A5E0B` 从消息列表进入详情，再进入真实收款记录，回读 `SK202611010002`、已核销 ¥10.00 和微信，返回消息详情正常，证据 450~454。
- 交账消息 `SNE32326B0D6CD` 进入真实交账详情 `JZ202611010001`，回读已确认、财务确认、实缴 ¥20.00、收款 `SK202611010001`、定向核销 `AR202611010001` 和差异 ¥0.00，返回仍显示交账消息已读及关联按钮，证据 455~458。
- 两类链接均使用已有真实消息和真实业务单，不通过 SQL 伪造已读、审核或财务状态。

### 4. 保留边界

- 本节未修改 Flutter 生产代码，无需因后端变化重建或重装 APK；当前 debug APK SHA-256 仍为 `6bf5ce13fca5cc78df303e45d242951ecb2669ff7ff71b7913f220a4b6d650b1`。
- 已完成的是订单审核站内消息生产链和 RECEIPT/HANDOVER/ORDER 的设备深链，不代表第三方推送到达。真实相机、外部地图、第三方推送继续人工验收；其余页面/弹层、更多视口、完整视觉、MySQL、正式签名、真实手机 GPS、实体硬件和整体 APP 验收仍未完成，未提交、未推送、未合 main、未上线。

## 三十六、PC 销售订单多视口与工具栏文字溢出修复（2026-11-05）

### 1. 真实浏览器多视口发现工具栏缺陷

- 新增只读 `pc-order-viewports-cdp.mjs`，复用 5174 真实销售订单页和已审核 `XSDD202611020001`，依次覆盖 **1440×1000、1280×800、1024×768、768×1024**。全程审核请求为 0，未改订单或数据库。
- 首轮四个视口均能看到目标已审核订单，表格超宽由 `.tablebox .scroll` 提供 `overflow:auto`，根节点没有横向溢出，浏览器运行错误为 0；截图 487~490 已实际查看。
- 768px 截图同时暴露顶部操作区把「新建销售订单」「反审核」等按钮压成逐字竖排。为把视觉发现变成可回归断言，脚本补充按钮 `clientHeight/scrollHeight` 检查后，旧 CSS 在 768px 真实失败：10 个按钮均出现内容高度大于 28px，其中「反审核」`scrollHeight=57`，见 `492-pc-order-viewport-toolbar-before.log`。此前仅有根溢出断言不能证明工具栏视觉通过。

### 2. 最小响应式 CSS 修复与四视口复验

- 仅修改公共 `frontend/src/styles/app.css` 的 `.page-ops`：允许工具栏换行，直接子项禁止 flex 压缩，按钮文字 `white-space:nowrap`。没有修改业务逻辑、接口或 Flutter，没有通过隐藏操作按钮规避问题。
- 修复后同一脚本四视口全部通过（493）：按钮文字不再横向或纵向溢出，768px 工具栏自然分成两行，目标订单仍已审核，操作按钮保留，表格横向滚动可用，根页面无横向溢出，浏览器错误和审核请求均为 0。四张修复后截图 487~490 已重新生成并实际查看，结果见 `pc-order-viewports-result.json`。
- PC 前端 **974 modules transformed、build 成功**（494）；既有 chunk size 提示保留，不作为构建失败。本切片未改 APP，无需重建或重装 APK，当前 debug APK 哈希仍为 `6bf5ce13…50b1`。

### 3. 保留边界

- 本节只证明 PC 销售订单列表的四个视口和公共顶部工具栏该场景，不代表所有 PC 页面或所有弹层已完整视觉验收。消息详情另在 APP 约 392.7dp、360dp、432dp 三档实机复核通过（483~486），验收后已恢复 440 density。
- 真实相机、外部地图、第三方推送继续人工验收；其余 APP/PC 页面与弹层、更多状态视觉、MySQL、正式签名、真实手机 GPS、实体硬件和整体 APP 验收仍未完成，未提交、未推送、未合 main、未上线。

## 三十七、内置资金账户 APP 配置白名单修复与暂停点（2026-11-05）

### 1. 真实 PC 验收发现的配置缺口

- 屏 16 系统相册凭证前置验收中，真实 PC 页面已成功驳回隔离交账 `JZ202611010002` 并撤销隔离收款 `SK202611010003`，Toast 明确释放 1 笔应收锁，证据 497~500；这两步不是 SQL 伪造。
- 随后发现内置微信等资金账户只有「系统默认」文字，通用资料抽屉和 `BaseMasterController.save()` 又统一拒绝系统记录编辑，导致后台无法配置 APP 收款方式、人员绑定和凭证必传，真实阻塞屏 16 必传链。

### 2. 受控开放而非放开财务档案

- `BaseMasterController` 仅对 `fundAccount` 的内置记录开放 `sales_app_*` 白名单列；编码、名称、父级、类型、余额、状态、总账科目、`is_system` 及删除/停用保护不变，既有账户校验和人员绑定同步仍执行。
- `GenericBusinessList` 为内置资金账户增加「APP配置」入口，`BaseInfoDrawer` 在该模式只显示 APP 配置字段，标题明确为「内置资金账户 APP 配置」；服务端白名单是最终保护，不能依赖前端隐藏。
- 新增 `systemFundAccountAllowsOnlySalesAppConfiguration` 回归：请求同时伪造名称、父级、类型、余额、状态、系统标记和总账科目，断言这些字段全部保持原值，仅 APP 配置与正常人员绑定更新。旧实现真实红灯见 505，修复后该测试类 **4/4 通过**（506）；PC 974 模块构建成功（507），后端打包成功（508）。

### 3. 用户关机暂停时的准确状态

- 18084 新隔离后端曾启动并对接口返回鉴权 401，证明进程可处理请求；PC 前置驱动已改为状态感知，已驳回/已作废时跳过，内置账户按钮改为「APP配置」，并增加核心字段隐藏断言。
- **修改后的驱动尚未成功执行**：命令安全分类器连续暂不可用，故本轮没有完成微信凭证必传保存，501~503 和最终 PC JSON 尚未生成；最后已知 `FA_SYS_03.sales_app_proof_required=FALSE`，不能记作已配置或已完成 APP 相册验收。
- 新增 SELECT-only `510-receipt-proof-post-pc.sql` 供下次回读，尚未执行。暂停时已停止本轮 18084 后端、5174 PC 前端和 18085/18086 代理，隔离 H2、截图和脚本均保留。
- 下次从真实 PC 完成 `FA_SYS_03` 凭证必传配置与重开持久化开始，再做 SELECT-only 回读和 emulator-5554 系统相册、失败保留草稿、冷启动稳定幂等键、响应丢失同键恢复及鉴权凭证详情。真实相机、外部地图、第三方推送仍人工验收；整体 APP 未完成，未提交、未推送、未合 main、未上线。

## 三十八、内置资金账户真实 PC 配置恢复与只读复核（2026-11-09）

### 1. 恢复后先定位真实保存失败，不绕过服务端校验

- 18084、5174、18085/18086 三个隔离服务恢复后，PC 驱动补上了旧登录态失效后的真实重登与目标路由二次导航。第一次账户保存超时没有被记为成功；诊断日志 509 明确显示 `POST /api/base/master/save` 返回 HTTP 400：「绑定的业务员不存在、已停用或不是业务员：E2E_EMP_1」。
- 510 SELECT-only 回读确认 `E2E_EMP_1 / E2ES001 / NORMAL / IS_SALESMAN=FALSE`，但 `sales_app_employee_fund_account` 已存在该员工绑定。这是历史隔离夹具不一致；没有直接 UPDATE 人员、删除绑定或关闭服务端校验。

### 2. 全部通过真实 PC 页面修正并保存

- 扩展 `pc-receipt-proof-precondition-cdp.mjs`：JZ2 已驳回、SK3 已作废时不重复操作；进入 `/employee` 编辑 `E2ES001`，勾选「是否业务员」，保存后重新打开确认；再进入内置微信「APP配置」，断言绑定下拉和选中项均包含 `E2E_EMP_1`，勾选「凭证必传」并保存、重开。
- 511 成功结果：两次 `/base/master/save` 均恰好一次且 HTTP 200，驳回/撤销接口本轮均为 0 次，浏览器 Runtime 异常和对话框异常均为空。初版 `pc-receipt-proof-precondition-result.json` 记录 `employeeSalesmanEnabledByThisRun=true`、`salesmanBindingRestored=true`、`proofRequiredConfiguredThroughPc=true`；后续驱动新增的 `proofRequiredConfiguredByThisRun` 字段只存在于之后执行的结果结构，不回填为初版证据字段。
- 真实截图 500a/500b 显示人员保存成功及重开后「是否业务员＝是」；501/503 显示内置账户只含 APP 配置、绑定业务员和「凭证必传＝是」，502 显示资金账户保存成功。另以 `SALES_APP_PC_VERIFY_ONLY=YES` 做第二次纯 PC 回读，513 和 `pc-receipt-proof-readback-result.json` 显示本轮保存接口为 0、重开仍为必传，证明不是只改了抽屉本地状态。

### 3. H2 仅 SELECT 独立复核

- 512 回读：`E2E_EMP_1.is_salesman=TRUE`；`JZ202611010002=REJECTED`；`SK202611010003=CANCELLED/VOID`；`AR202611010001` 未收 38.00、`settle_status=NORMAL`、`settling_receipt_no=null`。
- `FA_SYS_03.sales_app_proof_required=TRUE`，业务员绑定仍为 NORMAL；账户编码 03、余额 10.00、状态 NORMAL、`is_system=TRUE`、父级/类型/总账科目保持原值。H2 控制台中文仍为 GBK 乱码，中文结论只取真实 PC 截图和 XML，不取乱码文本。

### 4. 当前边界

- 本切片只完成 PC 配置闭环，**屏 16 系统相册、上传失败草稿、冷启动幂等恢复和真实收款尚未完成**。APP 冷启动会话过期；隔离账号恢复脚本首次被 PC 旧 401 挡住，随后虽完成授权密码重置但页面仍停登录页，已补充键盘处理和登录后页面断言，不能把旧的 `isolated_session_recovery_submitted=true` 当成会话恢复成功。再次执行暂时被本机命令权限分类器拦截。
- 本段未修改 Flutter 生产代码，无需重建 APK，当前 debug 包哈希仍为 `6bf5ce13…50b1`。真实相机、外部地图、第三方推送继续人工验收；其余页面、完整视觉、MySQL、正式签名、实体硬件和整体 APP 验收仍未完成，未提交、未推送、未合 main、未上线。

## 三十九、屏 16 系统相册、草稿与收款响应丢失同键恢复设备闭环（2026-11-10）

### 1. 通过 APP 自身设置恢复隔离会话

- 恢复后旧服务器地址 `192.168.1.2` 已过期，当前主机 WLAN 为 `192.168.1.3`。525 即时证据为 Connection refused，代理没有登录请求，不能把此前“已提交登录”记成恢复成功。
- 通过 APP 自己的「服务器地址」对话框改为 `http://192.168.1.3:18085/api`，真实登录、选择 `E2EWH1` 并进入加载真实数据的工作台，证据 526~527 和 `isolated-session-recovery-result.json`。本轮没有再次重置密码，没有连接 8080 或真实业务库。

### 2. 凭证必传、系统相册与失败草稿恢复

- `FA_SYS_03` 微信沿用上一节真实 PC 配置的「凭证必传」。APP 无凭证时提交禁用，创建接口请求为 0（531）；经 Android 系统 DocumentsUI 选择图片后上传成功并加入草稿（532~533）。
- 主动丢弃一次上传响应后，APP 没有将未确认对象加入草稿，原已上传凭证和收款草稿仍保留（534~535）；移除凭证后再次禁用提交（536），重新从系统相册选择并上传成功后才恢复提交（537）。
- 冷启动后恢复同一客户、`AR202611010001`、3800 分分配、最终 `8c0ce5eab5ce4e3bb090cae8a5f2e40e.jpg` 和稳定键 `ddf35393-a056-4161-9f31-d2d0fcd41e18`，没有自动重放财务交易（538~541）。

### 3. 创建响应丢失后人工同键恢复，不重复入账

- 第一次 `POST /sales/app/receipt/create` 由代理事件 43/44 记录：上游 HTTP 200、创建 `SK202611090001`，但响应在到达 APP 前被丢弃。APP 留在登记表单，稳定键、3800 分分配和最终凭证均保留，没有自动重试；542~544 保留表单、草稿和 XML 连接错误证据。错误文字位于备注之后，不声称即时首屏 PNG 已直接展示完整错误。
- 确认第一次请求结束后恢复代理直通，由真实用户手势以相同 `clientRequestId` 重试。代理事件 46/47 为第二次且仅第二次创建转发，上游 HTTP 200 返回同一 `SK53DDFFC9CBF946188A6DA27E0FB0AD / SK202611090001`、原创建时间和附件；545 结果页显示微信、38.00、`AR202611010001`、「已登记·待确认到账」及「当前尚未核销」。
- SELECT-only 546 独立复核：收款主表、per-AR 分配、附件和幂等记录均各 1 行；分配为 38.00，最终附件只有 `8c0…jpg`，幂等状态 COMPLETED。AR 总额 68.00、已收 30.00、未收仍为 38.00、审核 PENDING，只进入 `SETTLING/SK202611090001`；该收款来源资金流水为 0。登记、重试和锁均没有审核、核销或写资金账。

### 4. 真实记录、鉴权图片、文件格式和草稿清除

- 547 收款记录显示新单位于第一行，全部 4、待确认 1、已核销 2；548~549 详情回读单号、客户、38.00、微信、E2E WeChat 账户快照、AR 分配和 1 张真实凭证，图片已实际显示，底部明确本单仍未完成财务确认、审核和核销。
- APP 对最终 `/api/uploads/...8c0…jpg` 的鉴权 GET 上游 HTTP 200；匿名直接请求 18084 同一对象返回 HTTP 401（551），没有为验收把凭证改为公开资源。550 独立读取服务器文件，最终 JPEG 为 SOF0、887×1920、106113 字节、最大边 1920、SHA-256 `42851dcc…a9e8b1ec`；另两份移除/响应丢失文件也分别核验，数据库只引用最终重加对象。
- 成功响应后通过 `check-receipt-draft-cleared.mjs` 只读取目标草稿首选项项，552 确认目标 XML 项为空、草稿已清除。该 Android `run-as grep` 路径无匹配时进程退出码也可能为 0，初版只看退出码的判断无效，已改为以目标项是否存在判定；没有读取或持久化 token、密码等其他首选项，未生成或引用不存在的 `553` 证据。

### 5. 当前边界

- 本切片没有修改 Flutter 生产代码，无需重建或重装 APK，当前 debug 包 SHA-256 仍为 `6bf5ce13fca5cc78df303e45d242951ecb2669ff7ff71b7913f220a4b6d650b1`。没有直接 SQL 修改业务状态，所有交易变化来自真实 APP/PC 操作和受控响应丢失故障注入。
- 已完成的是屏 16 及本次非现金屏 17 结果、屏 18 记录/鉴权详情的真实设备切片，不是整个收款财务链、全部 38 屏或整体 APP 验收完成。`SK202611090001` 仍待财务确认；后续 PC 非现金确认、现金交账、差异授权、其余筛选/分页/视觉等继续验收。
- 真实相机、外部地图、第三方推送继续人工验收；MySQL、正式签名、真实手机 GPS、实体硬件和整体 APP 仍未完成，未提交、未推送、未合 main、未上线。

## 四十、非现金到账确认、账户真值修复、消息深链与弹层响应式闭环（2026-11-10）

### 1. 真实 PC 确认只执行一次，严格核销并入账

- 在 5174 真实「销售收款到账确认」页打开 `SK202611090001`，弹层复核客户一、38.00、微信和收款账户后仅提交 1 次 `/finance/sales-handover/receipt/confirm`，HTTP 200。列表回读财务状态「已审核」、核销金额 38、审核人系统管理员、审核时间 2026-11-10 00:27:20，操作只剩记录/查看；整页刷新保持，证据 554~557 及 `pc-noncash-receipt-confirm-first-submit.json`。
- 首次驱动在业务已成功之后误等 PC 财务列显示 APP 文案「已核销」而报超时，原始诊断保留；恢复执行识别已审核终态，仅做只读刷新，确认请求为 0。不能将该自动化后置误判解释为业务确认失败，也不能混用 PC「已审核」与 APP「已核销」两个展示口径。
- SELECT-only 558/570 复核：收款为 `APPROVED/RECONCILED`，金额和实收均 38.00；分配快照和 `fin_reconcile_record` 各 1 行，严格指向 `AR202611010001/XSFH202611010001`，未 FIFO 到其他应收。AR 已收 68.00、未收 0、VERIFIED、NORMAL、锁主为空；客户 `AR_SETTLE_CASH`、资金 IN、往来 IN 各 1 行且均 38.00，`FA_SYS_03` 余额 48.00，无重复入账。

### 2. 客户账户异常按真值诊断并走真实 PC 修复

- 确认后客户账户快照一度为 -68.00，未直接 UPDATE 或把它当作正常。559 诊断证明历史隔离夹具的正向 68 和退货 -34 两条 AR 真值都缺形成流水，已有三笔收款结算流水没有缺失；因此不是本次确认重复扣款。
- 通过真实 PC「客户账户→数据修复」及确认对话框执行一次修复，HTTP 200；页面反馈补形成流水 2 条、结算流水 0 条、重排余额链 2 条。修复后和整页刷新均为 -34.00（560~562），563/570 复核当前收款流水与账户快照一致。正确真值为正向应收未收 0 + 退货应收 -34 = -34，不能误修为 0。
- 整页刷新后 CDP 无法重读旧响应资源，`repairResponseBody.readError` 已如实保留；成功结论来自真实页面反馈、HTTP 200、刷新回读和 H2，不声称重新读取了响应 DTO。修复通过既有业务功能完成，没有直改业务数据库或删除流水。

### 3. APP 收款消息已读、深链和财务后状态回读

- 冷启动恢复隔离会话后，从工作台消息铃进入消息中心，按「收款」筛选并打开 `SNCD8B684B244C`。消息详情显示 `SK202611090001`、38 元和已读；点击「查看关联单据（收款）」进入真实收款记录，再打开同一单，记录及详情均显示「已核销」，底部保留 1 张鉴权凭证和「当前状态以服务端返回为准：已核销」。
- 564~569 六张截图均已逐张查看，和 XML/驱动断言一致。H2 570 最终回读 `IS_READ=TRUE`、`READ_AT=2026-11-10 00:52:19.664707`，目标通知、核销、客户、资金、往来记录仍各 1 行。`push_status=SKIPPED/push_channel=INAPP`，第三方推送仍属人工验收，不把站内消息记成第三方推送通过。

### 4. 480px 确认弹层局部响应式修复及真实视觉复验

- 真实 555 截图发现全局 `.grid4` 四列和输入框 `min-width:138px` 使收款账户字段挤出弹层。`GenericBusinessList.vue` 仅新增 `.receipt-confirm-grid`：常规两列、字段和输入框最小宽度 0，≤420px 单列，不修改其他全局四列表单。PC `vite build` 成功，974 个模块完成转换，日志 570。
- 当时已无待确认非现金单，未重开已确认单或伪造状态。通过 18084 的真实登录、开单、审核、出库、签收、图片上传和收款接口，为客户二建立独立链：`XSDD202611100001→XSCK202611100001→XSFH202611100001→AR202611100001→SK202611100001`；新收款 6.00、凭证 1 张，保持待确认，未使用直接 SQL 写业务状态。
- 真实 PC 在 1440×1000 和 390×844 打开新单弹层：两列/单列分别正确，四个输入框均在弹层内、弹层 body 无横溢，572/573 已实际查看。取消后仍显示待审核和确认入口，确认请求为 0；H2 575 为 `PENDING/PENDING_CONFIRM`、分配 6.00、附件 1、核销 0、资金流水 0。
- 390px 下根页面 `scrollWidth=396`，但打开弹层前底层页面即为同一值，弹层没有新增根级溢出。此项只关闭弹层字段挤出缺陷，不宣称 PC 整页窄屏视觉已完成，底层 6px 溢出继续追踪。

### 5. 结果归档与边界

- 总机器结果新增 `nonCashReceiptConfirmationAcceptance`，44 项证据路径均存在；追踪清单追加 V1.46，PRD-38 同步。Flutter 生产代码未改，无需重建或重装 APK，当前 debug SHA-256 仍为 `6bf5ce13…50b1`；本次 PC 生产代码仅为局部弹层 CSS，已完成构建和真实两视口复验。
- 本切片完成的是指定非现金收款从登记到确认、核销、资金/客户/往来入账及 APP 消息回读的闭环，不是全部收款财务场景、全部 38 屏或整体 APP 完成。现金交账及差异授权、结算锁巡检/强制解锁、其余状态/分页/视觉、MySQL、正式签名和实体硬件继续未完成；真实相机、外部地图、第三方推送继续人工验收，未提交、未推送、未合 main、未上线。

## 四十一、PC 收款页窄屏根溢出修复与四视口真实复验（2026-11-12）

### 1. 只读诊断定位根因，不把表格内部滚动误判为根溢出

- 在 5174→18084→g 隔离环境执行 `sales-app-receipt-narrow-layout-diagnostic.mjs`，不点击确认、撤销、新建或其他业务动作。修复前归档 586 为 390px 视口、`rootScrollWidth=396`，账户区右缘 396.28125px；主内容因 224px 桌面侧栏仅剩 166px，扣除内容边距后列表 146px，截图 586 已实际查看。恢复后的首次诊断曾测得 399px，未把两次差值臆断为新增回归，最终修复以全部视口无溢出为准。
- 初版 outside 列表被约 2125px 宽的表格单元格占满；这些元素位于 `.tablebox .scroll{overflow:auto}` 内，不是根溢出源。脚本过滤内部滚动区后，非表格视口外元素只剩 `.user-menu-wrap/.user`，同时测得顶栏页签被压到 0px、汉堡和导出按钮被压缩，根因明确为公共顶栏和侧栏响应式缺失。

### 2. 最小公共布局修复，不删除业务入口

- `AppShell.vue` 增加真实 `matchMedia('(max-width: 768px)')` 状态：窄屏默认收起导航，展开时为不挤压主内容的抽屉；遮罩或菜单导航后收起，回到桌面恢复展开。补充 `onUnmounted` 清理媒体监听和计数定时器。≤520px 仅隐藏品牌文字和账户姓名，保留品牌图标、页签、导出中心、账户头像/菜单等全部业务入口。
- `app.css` 固定顶栏功能项不压缩、按钮文字不换行， collapsed/窄屏网格改为单列；导航抽屉和遮罩只在窄屏生效。`ProTable.vue` 仅在 ≤520px 让工具栏/分页区自动增高换行，所有分页按钮保留，解决 587 截图中固定 38px 高度造成的文字裁切；表格继续在自身容器横向滚动，没有隐藏列或裁掉操作按钮。

### 3. 真实交互与四视口证据

- `sales-app-receipt-responsive-e2e.mjs` 在 390px 验证导航抽屉展开时主内容仍 390px、遮罩可收起、账户菜单完整且不越界；随后打开 `SK202611100001` 确认弹层，真实详情回读客户二、6.00、微信及账户，四字段为单列并全部在弹层内。只点击取消，网络监听证明到账确认和撤销请求均为 0。
- 390/768/1024/1440px 的 `rootScrollWidth` 分别严格等于视口宽，非表格视口外元素均为 0，顶栏控制均在视口内；390px 分页 `client/scroll` 高宽均一致。588~593 六张最终截图已逐张查看。首轮脚本因用 `innerText` 断言 input 金额而假失败，错误截图实际已显示 6.00；改为读取 input.value 后完整重跑通过，原始 `588-pc-receipt-responsive-error.*` 保留且不记作生产缺陷。
- `npm --prefix frontend run build` 退出码 0，974 个模块转换，`✓ built in 13.26s`，结果归档 594。机器结果新增 `pcResponsiveLayoutAcceptance`；追踪清单升级 V1.47，PRD-38 同步。

### 4. 边界与后续

- 本切片只关闭 PC 收款确认底层页根级溢出及所见的导航/分页响应式问题，不宣称所有 PC 页面、全部 38 屏或整体 APP 视觉完成。Flutter 生产代码未改，无需重建或安装 APK，当前 debug SHA-256 仍为 `6bf5ce13…50b1`。
- 结算锁真实 PC 权限/解锁脚本仍未执行：工具安全分类服务持续超时，未创建临时账号、未发送巡检或解锁请求。g 库 `AR202611010001` 的孤儿锁夹具和 `AR202611100001` 的有效锁均保持原状，不能记作验收通过。现金差异授权、其余页面状态/视觉、MySQL、正式签名和实体硬件继续未完成；真实相机、外部地图、第三方推送继续人工验收，未提交、未推送、未合 main、未上线。

## 四十二、结算锁真实 PC 权限/解锁验收与反馈、窄屏修复（2026-11-12）

### 1. 首轮真实执行发现的缺陷

- 第四十一节记录的是当时的阻塞状态；随后分类服务恢复，`sales-app-lock-inspection-pc-e2e.mjs` 已实际执行。首轮依次完成无权限、只读和可解锁角色登录：无权限 inspect/unlock 均 HTTP 403，只读 unlock 为 403，有效待处理锁主 `AR202611100001/SK202611100001` 强解为 HTTP 400。执行停在空原因步骤前，未对孤儿锁发起任何解锁请求，临时账号和菜单由 finally 收尾。
- 空原因点击后没有任何可见提示。只读代码与页面证实 `submitUnlock()` 已更新 `feedback`，但 `SalesLockInspection.vue` 模板没有渲染它，导致空原因、巡检失败、解锁成功和失败反馈全部不可见；这是实际 PC 生产缺陷，不是脚本等待条件写错。
- 首轮 580b 截图还显示窄屏页首说明被右对齐且不收缩的 flex 子项裁到视口外；四个统计值只是普通文本，`.amount-cards/.amount-card` 没有本页样式。全局 `.modal-lite textarea{min-width:360px}` 在 390px 下也可能挤出弹层，桌面断言不能覆盖该风险。

### 2. 页面级最小修复与验收脚本增强

- `SalesLockInspection.vue` 增加带 level 和 `role=status` 的 `toast-inline` 渲染，不改变业务接口、锁规则或权限判断。页首说明允许收缩和任意断行，窄屏独占一行；统计卡桌面四列、窄屏两列；警告区、Toast 和文本域增加最大宽度/换行约束，本页文本域最小宽度改为 0。
- 验收脚本新增 390px 根宽、`.content` 自身横向滚动、页首/说明左右边界、统计网格及强解弹层 body/textarea 断言，并新增 580c 窄屏弹层截图。成功后脚本的结果序列化曾把接口 `code='0'` 覆盖菜单编码，并保留请求前 `restored=false` 快照；该字段命名问题也已修正为 `menuCode/responseCode/restored=true`，最终菜单状态以 H2 只读回读为准，不拿原始序列化字段冒充恢复证据。

### 3. 完整重跑与真实业务结果

- 完整重跑通过：无权限路由回 `/dashboard`，不显示巡检页或解锁按钮，inspect/unlock 均 403；只读角色可见 `LOCK_RECEIPT_NOT_FOUND`、无可解锁按钮且 unlock 403；授权角色有解锁入口。有效锁主强解继续为 400，并明确提示先撤销收款或正常确认。
- 空原因出现「请填写解锁原因」，目标 orphan unlock 请求为 0。填写隔离核实原因后，通过真实 PC 页面对 `AR202611010001` 只发送 1 次强解请求并获得 HTTP 200；成功提示可见，列表刷新后异常消失。受控重复请求 HTTP 200，`unlockedCount=0/alreadyNormalCount=1`，没有再次改变锁或增加审计。
- 390px 下列表根宽/内容 client/scroll 均为 390，contentScrollLeft=0，页首说明位于 10~380px；表格 clientWidth=368、scrollWidth=1583，继续在自身容器横滚。强解弹层左右为 11.703125/378.296875，body client/scroll 均 367，文本域完整在弹层内。578、579、580、580b、580c、581、582、583 已逐张实际查看，浏览器 Runtime 异常为 0。

### 4. H2 终检、清理与构建

- SELECT-only 584 回读：`AR202611010001` 为 68.00/68.00/0.00、VERIFIED、NORMAL、锁主空，金额与审核状态未因异常夹具或解锁改变；目标强制解锁审计仅 1 条，前后为 SETTLING/孤儿单号→NORMAL/空，UNLOCK 操作日志仅 1 条 SUCCESS。
- 有效 `AR202611100001` 仍为 34.00/0.00/34.00、UNVERIFIED、SETTLING、`SK202611100001`；收款仍 PENDING/PENDING_CONFIRM、6.00/0.00，目标核销记录 0、有效锁审计 0。两轮创建的 6 个临时账号全部 DISABLED，临时启用的 `M_finance/M_fin_sales_lock` 均恢复 enabled=FALSE；临时密码只在运行时内存使用，未写入脚本、结果或日志。
- `npm --prefix frontend run build` 退出码 0，975 个模块转换，`✓ built in 7.24s`，完整日志 585。机器结果新增 `pcSalesLockInspectionAcceptance`，追踪清单升级 V1.48。此次只改 PC 页面和验收脚本，未改 Flutter 或后端，无需重建 APK。

### 5. 完成边界

- 本切片关闭的是锁巡检真实 PC 权限、有效锁主负向守卫、空原因、真实孤儿锁解锁、重复安全性、审计/日志和隔离清理，不扩展为现金交账差异授权、所有财务流程、全部 PC 页面或整体 APP 完成。差异口径仍不得擅自全额核销、记短款/长款或 FIFO；其余页面状态/视觉、MySQL、正式签名和实体硬件继续未完成，真实相机、外部地图、第三方推送继续人工验收，未提交、未推送、未合 main、未上线。

## 四十三、开单成功页三出口路由自动化补验（2026-11-12）

- 对照原型屏 12：查看订单进入订单详情、继续开单进入 `order-customer`、右上角关闭回首页。生产实现已有对应 `/orders/:orderKey`、`/order`、`/home` 路由，本轮只补测试，不修改 Flutter 生产页面。
- `order_query_pages_test.dart` 新增真实 GoRouter 回归，在同一成功页分别点击「继续开单」和 `order-done-close`，断言进入选客户及工作台首页；既有「查看订单」用例继续调用真实 OrderService 测试边界并进入同一订单详情。`flutter test test/order_query_pages_test.dart` 共 15 项全部通过，完整日志 595。
- 该结果只证明 Widget/路由自动化，真实设备三出口的逐次点击和视觉仍待模拟器复验；未重建或安装 APK，当前 debug SHA-256 仍为 `6bf5ce13…50b1`，整体 APP 验收仍未完成。

## 四十四、开单成功页三出口真实设备验收（2026-11-12）

### 1. 环境与真实订单

- 沿用当前 debug APK（SHA-256 `6bf5ce13…50b1`）和 emulator-5554（Android 9），APP 经 `http://192.168.1.3:18085/api` 响应代理访问隔离 18084 后端及 g 隔离 H2，未访问 8080 或真实业务库。本轮未武装响应丢弃规则，未修改 Flutter/后端生产代码，未重建或安装 APK。
- 真实登录、选择联调一号仓后，通过选客户、规格弹层、确认单和提交订单创建两笔真实订单：`XSDD202611120001`（联调客户一、1 瓶、¥2.00、PENDING）和 `XSDD202611120002`（联调客户二、1 瓶、¥2.00、PENDING）。第二笔是独立验收关闭出口的必要真实夹具，不以 Widget 结果替代。

### 2. 三出口逐次操作

- 第一笔成功页点「查看订单」进入同一 `XSDD202611120001` 详情，显示待审核、¥2.00、真实时间线、客户/仓库和商品明细；返回后仍是同一成功结果。随后点「继续开单」进入「开单·选客户」，联调客户一显示今日已下单（603~606）。
- 继续开单使用 `context.go('/order')`，选客户页按系统返回实测进入 Launcher，而不是回到成功页；本记录仅陈述实际路由栈行为，不将其描述为可返回成功页。重新进入 APP 后创建第二笔订单，点右上关闭真实进入工作台首页（611~612）。597~598、602~606、610~612 的 XML/PNG 已归档，关键截图 603~606、611~612 已实际查看。

### 3. H2 与机器结果终检

- SELECT-only 613 证明两笔订单各有 1 条主表、1 条明细，明细均为 E2EG001 联调饮用水 1 瓶、baseQty 1；两笔对应的 COMPLETED 幂等响应各 1，CREATE SUCCESS 操作日志各 1。
- 操作前 APP 可用库存为 12，两单后 H2 可用库存为 10（实物 952、锁定 942），符合每单各锁 1 瓶；两单 outboundStatus 均为空，未伪造审核或出库。
- 机器结果新增真实设备验收和上述 XML/PNG/SQL/TXT 证据，`realDeviceThreeExitVerified=true`、`assertions.orderSuccessThreeExitRealDeviceVerified=true`；`assertions.entireAppAcceptanceCompleted` 仍为 false。追踪清单升级 V1.49。
- 本次只关闭屏 12 三出口真实设备验收，不扩展为全部订单状态、全部 38 屏或整体 APP 完成。屏 13 及其他状态、分页、错误重试和完整视觉继续验收；差异授权、MySQL、正式签名、实体硬件仍未完成，真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 四十五、我的单据真实筛选分页与断连提示修复（2026-11-12）

### 1. 真实筛选与状态

- emulator-5554 从工作台「待处理单」进入屏 13，初始列表真实返回 11 笔，待审核 7、待发货 1、已签收 2、已取消 1。筛选弹层输入 2026-11-13～2026-11-12，提示「开始日期不能晚于结束日期」并停留弹层；输入 `XSDD202611120001` 和当天起止日期后只返回该单，状态计数同步为待审核 1。
- 清空筛选后点待审核 tab，真实返回 7 笔且可见行均为待审核。615、617、619、621、622 的 XML/PNG 已归档，615、617、621、622 已实际查看。

### 2. 真实分页夹具与第二页

- 新增 `sales-app-order-list-pagination-fixture.mjs`，只允许显式隔离、非 8080 的本机后端；使用固定幂等键调用真实 `/sales/app/order/create` 和 `/sales/app/order/close`，不删除、不直插业务表。生成 `XSDD202611120003~0012` 共 10 笔各 1 瓶、¥2.00 的订单并逐笔撤销，列表总数由 11 变为 21，已取消计数由 1 变为 11。
- SELECT-only 627 复核 10 个不同单号全部 CLOSED、outboundStatus 空，CREATE/CLOSE 的 COMPLETED 幂等记录和 SUCCESS 日志各 10，E2EG001 联调一号仓可用库存恢复为 10（实物 952、锁定 942）。
- 代理事件确认 pageNo=2、total=21、records=1 的上游 HTTP 200 响应被丢弃，后续滚动重新请求同一页成功；新 APK 再次从第一页滚到第二页，最后追加 `XSDD202611010001` 并显示「已加载全部 21 笔订单」。这里没有把滚动触发的重发描述为手工点击下一页重试。

### 3. 断连提示缺陷与修复

- 首次对 `/api/sales/app/order/page` 武装一次响应丢弃，旧 APK 首屏出现错误页且手动「重试」后恢复真实列表；但 623 实际显示整段 Dio 英文技术详情，不符合面向业务员的中文错误提示。
- 新增 `api_service_test.dart`，先用相同 connectionError 证实旧实现红灯（628），再将 `ApiService.friendlyError` 的 connectionError 统一为「无法连接服务器，请检查网络后重试」；目标测试通过（629），Flutter analyze 无问题、全量 421 项测试通过（630~631）。
- debug APK 构建、安装成功，当前 SHA-256 `265b33b2acd7b326e9e2922b2aed11e3fa4a43f884f9b99c32a5bffdaf883b1c`，编译 API_BASE 为隔离 18085。重启后保留隔离会话，再次真实丢弃首屏响应，635 仅显示简洁中文，636 手动重试恢复列表，637 第二页成功；上述截图均已实际查看。

### 4. 完成边界

- 屏 13 的真实单号/日期筛选、待审核状态、第二页和首屏错误重试已完成，机器结果新增 `orderListAcceptance`，追踪清单升级 V1.50；总完成标记仍为 false。本切片不证明拒收派生状态、屏 14 异常时间线、其他列表或整体 APP 验收完成。
- 屏 14 拒收/退货/异常时间线继续验收；差异授权、MySQL、正式签名和实体硬件仍未完成，真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 四十六、订单拒收/退货时间线实机验收与共享标题间距修复（2026-11-12）

### 1. 真实部分/全部拒收履约夹具

- 新增 `development/06-testing/scripts/sales-app-order-rejection-fixture.mjs`，必须显式 `SALES_APP_E2E_ISOLATED=YES`，拒绝 8080、空端口和非本机主机。夹具仅调用真实 APP 创建订单、PC 审核/出库/签收拒收及回读接口，不删除、不直插或直改业务表；固定 APP 幂等键，并按当前订单/出库/签收状态续跑。
- 因创建前可用库存只剩 10 瓶，夹具按真实基本单位开单而非虚构箱库存：部分拒收单 `XSDD202611120013` 为 2 瓶，经 `XSCK202611120001→XSFH202611120001` 签收 1、拒收 1，原因「屏14部分拒收：一瓶外包装破损」，生成 `JSRK202611120001` 和 `AR202611120001`；全部拒收单 `XSDD202611120014` 为 1 瓶，经 `XSCK202611120002→XSFH202611120002` 签收 0、拒收 1，原因「屏14全部拒收：客户取消本次自提」，生成 `JSRK202611120002`，不生成应收。
- 640 真实 API 回读部分拒收 `PARTIAL_REJECT/部分拒收`、进度「部分签收，部分拒收」、订单/签收/拒收金额 ¥4/¥2/¥2；全部拒收 `REJECTED/全部拒收`、进度「客户全部拒收」、金额 ¥2/¥0/¥2。两单时间线均为提交→审核→出库单生成→完成出库→部分/全部拒收，单号筛选各只返回对应一笔。

### 2. 屏 13/14 真实设备异常分支

- 最新 APK 在 emulator-5554 回读两笔自提拒收单：列表徽标、状态说明、时间线、客户/地址/仓库/业务员、备注、商品数量单价金额及改撤禁用原因均与真实业务一致；651~657 已逐张实际查看。屏 13 的部分/全部拒收派生状态边界随本轮关闭，完整视觉仍保留。
- 既有 `XSDD202611010002` 详情 639 已查看：签收 ¥68、三笔收款核销、`XTSQ202611010003` 取消、`XTSQ202611010002` 审核退货 ¥34，以及 `THRK202611010001` 实际退货入库均按真实时间线显示；实际入库节点明确「按此日期扣减净销售」，不是申请即扣业绩。
- 655 通过隔离代理仅丢弃一次 `/api/sales/app/order/detail` 响应，详情错误页只显示「无法连接服务器，请检查网络后重试」和「重试」，不再泄露 Dio 技术详情；656 手动重试恢复 `XSDD202611120014` 全部拒收详情。657 完成后代理恢复直通，没有保留有意丢弃规则。

### 3. H2 只读终检

- SELECT-only 658 回读部分拒收发货单为 APPROVED，deliver/sign/reject 金额 4/2/2，价内税拆分未税 1.77、税额 0.23，只有一笔 ¥2 应收且 NORMAL 未核销；全部拒收发货单保持 PENDING，deliver/sign/reject 金额 2/0/2，`ar_status=未生成` 且 AR 为 0 笔。
- 两张拒收入库单均为 PENDING、`stock_updated=false`、无审核人和审核时间；库存流水只有 `XSCK202611120001` 出库 2 瓶与 `XSCK202611120002` 出库 1 瓶，没有 JSRK 入库流水，未把待审核拒收提前回库。E2EG001 联调一号仓实物/锁定/可用为 949/942/7。两单 CREATE/AUDIT、出库 CREATE/AUDIT、发货 GENERATE/SIGN 成功日志和两条 COMPLETED 创建幂等记录均唯一。
- 首条汇总查询曾误用 V52 已改名的 `final_amount`，H2 报列不存在；没有将该输出当作通过结果。改为现行 `deliver_amount` 并补查 `untaxed_amount/tax_amount` 后整份重跑，最终 658 所有查询均无错误。该修正只涉及只读验证脚本，不涉及生产代码或业务数据。

### 4. 共享分区标题缺陷与完成边界

- 实机 643 发现「状态时间线」「订单信息」等标题贴左缘；原型 `.sec` 是 `margin:20px 2px 8px`，旧 `AppSectionTitle` 默认只有上下间距。新增 `app_section_title_test.dart`，644 在旧实现真实红灯，随后将默认 margin 修为左右各 2、上 20、下 8，并保留显式 margin 覆盖。
- 645 两项 Widget 回归通过，646 Flutter analyze 无问题，647 全量 423 项通过；648 debug APK 构建成功，649 覆盖安装成功，SHA-256 `a89db8c392070e1d47043cc1a5ce510441770852b60360fbf6a613b5bd2ef0ec`。650 重启保留隔离会话并进入工作台，652/653/656/657 在新包复验订单详情。该组件虽被 20 个文件、54 处调用，但本轮只声称工作台和订单详情实机复验，不声称所有使用页视觉完成。
- 机器结果新增 `orderDetailAcceptance`，追踪清单升级 V1.51，屏 14 记为真实签收/拒收/退货/核销时间线与详情错误重试通过；`assertions.entireAppAcceptanceCompleted` 仍为 false。拒收入库后续审核链、完整视觉和其他视口继续保留，差异授权、MySQL、正式签名和实体硬件仍未完成，真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 四十七、应收列表真实分页/筛选/全选与锁行设备验收（2026-11-12）

### 1. 二十笔真实履约分页夹具

- 新增 `development/06-testing/scripts/sales-app-receivable-pagination-fixture.mjs`，必须显式 `SALES_APP_E2E_ISOLATED=YES`，拒绝 8080、空端口和非本机主机；只调用真实 APP 创建、PC 审核/出库/签收及 APP 回读接口，不删除、不直插或直改业务表。固定 `E2E-AR-PAGE-01~20` 幂等键，支持按真实业务状态续跑，令牌只在进程内存中使用。
- 夹具以当前可用库存为约束，每笔真实开 0.1 瓶、价内税 ¥0.20 的自提订单，逐笔完成 APP 创建→PC 审核→PC 出库→发货全签收→生成应收。659 执行退出码 0，生成 `XSDD202611120015~0034`、`XSCK202611120003~0022`、`XSFH202611120003~0022` 和 `AR202611120002~0021` 各 20 笔。
- API 断言第一页 20 笔/¥5.80、第二页 1 笔/¥0.20，两页共 21 个唯一应收单号，合计 ¥6.00；应收单号与来源发货单号筛选各只有 `AR202611120001` 一笔，当前客户一真实逾期为 0。客户二 `AR202611100001` 保持 SETTLING，占用收款单为 `SK202611100001` 且不可选。没有为构造逾期而直改 `due_date` 或数据库日期。

### 2. 屏 15 真实设备操作

- 当前 debug APK 重启后保留隔离会话，工作台 660 回读应收余额 ¥6.00；经「收款→联调客户一」进入真实应收页。662 通过代理只丢弃一次 `/api/sales/app/ar/page` 上游响应，错误页只显示「无法连接服务器，请检查网络后重试」和「重试」，没有 Dio 技术详情；663 点击重试恢复 20/21 笔和应收合计 ¥6.00。
- 664 首屏「全选已加载」为 20 笔/¥5.80，665「取消全选」归零。真实滚动加载第二页后，666 可见最后追加的 `AR202611120021`、未收 ¥0.20；回到顶部后 667 显示 21/21，668 全选为 21 笔/¥6.00。未点击「下一步」，未把这 21 笔应收提交收款。
- 669 按 `AR202611120001` 查询只显示同一笔 1/1、¥2.00；670 改用来源发货单 `XSFH202611120001` 仍只返回该应收。清空关键词后开启「仅逾期」，671 显示 0/0 和「该客户没有符合条件的未收应收」；这是当前真实零逾期数据的空态，不扩展为正数逾期行已验收。
- 客户二 672 显示 `AR202611100001`、¥34.00、「结算中」、锁图标及「该应收正在由收款单 SK202611100001 结算，不能重复收款」。673 实际点击该行后仍已选 0 笔/¥0.00，「下一步」保持禁用。674 代理恢复直通，`dropNextPath` 为空。
- 首次关键词驱动在搜索提交后又发送系统返回键，页面退回工作台；该帧没有当作筛选通过证据，最终同名 669 已由正确结果覆盖。后续改为输入后先收起键盘、用 XML 核对页面和关键词，再点击页面「查询」；669/670 最终结果和截图均实际查看。这是设备操作时序问题，不是生产路由或筛选缺陷。

### 3. H2 只读终检与完成边界

- SELECT-only 675 逐笔回读 20 条完整履约链：订单、出库、发货均 APPROVED，发货全签收、拒收 0，每笔应收 ¥0.20、已收 0、未收 ¥0.20。聚合为 20 订单/20 出库/20 发货/20 应收，订单与签收金额均 ¥4.00；订单和发货明细各 20 行，实发/签收总数量均 2 瓶、拒收 0。
- 新建 20 笔应收全部 NORMAL、SETTLING=0、占用收款单均为空；连同 `AR202611120001`，客户一 21 笔总额/未收均 ¥6.00、已收 0，21 笔全部 NORMAL 且无锁，证明设备本地全选没有修改 AR。客户二原有 `AR202611100001=SETTLING/SK202611100001` 保持不变。
- 20 个 APP 创建幂等键均唯一且 COMPLETED，响应各匹配对应订单；订单 CREATE/AUDIT、出库 CREATE/AUDIT、发货 GENERATE/SIGN 六类成功日志各 20 条。库存流水为 20 笔各 0.1 瓶 OUT、合计 2 瓶，余额从 948.90 逐笔降至 947.00；最终 E2EG001 联调一号仓实物/锁定/可用为 947/942/5。675 全部查询无错误，全程未执行业务表写入。
- 机器结果新增 `receivableListAcceptance` 和三项通过断言，另将 `receivablePositiveOverdueRealDeviceVerified` 明确保留为 false；追踪清单升级 V1.52，屏 15 上述真实设备切片通过，`assertions.entireAppAcceptanceCompleted` 与本组 `entireAppAcceptanceCompleted` 仍为 false。
- 本切片未改 Flutter/后端生产代码，沿用已安装 SHA-256 `a89db8c392070e1d47043cc1a5ce510441770852b60360fbf6a613b5bd2ef0ec` 的 debug APK，未重复构建或把此前 423 项测试记为本轮新跑。正数逾期行、屏 17/18 其余状态、完整视觉、其他视口、MySQL、正式签名和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 四十八、收款结果/记录错误重试与受控撤销实机闭环（2026-11-12）

### 1. 现金结果、真实分页与状态筛选

- 屏 17 真实现金 `SK202611120021` 登记结果为 ¥2.00、锁定 `AR202611120001`、状态“已登记·待交账”，明确当前尚未自动审核、定向核销或更新客户账户。点击“去交账”只进入真实 `/handover` 表单，683/684 已实际查看现金结果和 6 笔候选、应交 ¥3.00；未点击交账提交。SELECT-only 729/764 证明该单仍 `PENDING/PENDING_HANDOVER`，交账 ID/单号、审核人/审核时间为空，交账明细 0，不把路由进入误记为已经交账。
- 新增 `sales-app-receipt-pagination-fixture.mjs`，要求显式隔离并拒绝 8080/非本机，固定幂等键调用真实 APP 创建、PC 非现金确认和受控撤销接口，不直写业务表。生成 `SK202611120001~0020`，与实机现金 `SK202611120021` 形成 21 笔、21 个唯一应收、总额 ¥6.00：待交账 6、待确认 5、已核销 5、已作废 5；已核销 5 笔各有严格定向核销及客户/资金/往来流水，待处理和作废单没有这些入账。
- 屏 18 设备 XML 692~702 覆盖全部/待交账/待确认/已核销/已作废及收款单号、应收单号关键词；705 已实际查看完整第二页，727 已查看已核销详情的真实账户、分配和鉴权凭证。中文客户名称因 ADB 不能可靠输入中文而未完成设备筛选，不把后端支持或 XML 中文展示冒充中文输入验收。

### 2. 首屏、详情和下一页失败恢复

- 707/708 已实际查看首屏响应丢弃后的简洁中文错误及手动重试恢复，709/710 已查看详情错误及恢复现金账户和分配；这些截图来自历史 APK，机器结果按切片保留对应包边界，不冒充最新包复验。
- 下一页首次受控响应丢弃后，设备很快又出现第二页；代理事件证明 dropped response 后约 60ms 自动发出同路径请求。根因是错误内容改变列表尺寸，再次触发 `_onScroll`，导致手动重试入口一闪而过；711/713~715 只保留为问题过程帧，不作为稳定错误页通过证据。
- 新增 Widget 回归先在旧实现红灯，再在 `_onScroll` 增加 `_loadMoreError != null` 守卫：存在下一页错误时滚动不再自动重发，但显式重试按钮仍直接调用 `_loadMore`。717 红灯、718 目标修复、719 analyze、720 测试及 721/722 新包构建安装均有记录；724~726 在 SHA-256 `70b438e2…f52a` 包上实际查看稳定错误、手动恢复和完整最旧 6 笔。

### 3. 真实撤销与重新登记实现

- 原“修改/作废”缺口落实为可追溯流程，不直接覆盖历史财务收款单：待交账或待确认单在详情中填原因撤销，服务端复核本人、当前仓、SALES_APP 来源、未审核、未入账、未核销和交账状态；已交账现金必须先由财务驳回。撤销与只释放本单持有的应收锁同事务，保存原因并记录 CANCEL 日志。
- Flutter 新增 `ReceiptCancellationResult`、`cancelReason/cancellable` 和真实 `/sales/app/receipt/cancel` 服务；使用稳定 UUID `SALES_RECEIPT_CANCEL` 键，空原因本地拦截，失败保留原因和同键，成功才清键并重新读取真实详情。`alreadyCancelled` 只显示回读原处理结果，不声称再次解锁。
- “重新登记收款”只从作废详情进入原客户真实应收页，由用户重新选择并显式提交，金额、分配、锁和权限仍由服务端重新校验；不会自动创建新单或改写原单。730 先证明旧页面无撤销入口，731/732 是测试驱动离屏点击未命中、并非业务通过，733 修正驱动后目标回归通过；734 收款专项 20 项、735 analyze 无问题、736 全量 429 项通过。737/738 最新 debug APK 构建和覆盖安装成功，SHA-256 `f22bf5477d25758d742adef5ece83b82229444d11c642ec19c961aa97d369839`。

### 4. 实机响应丢失、同键重试与 H2 终检

- 最新包从旧作废单 `SK202611120017` 查看原原因和分配后进入原客户应收，按 `AR202611120018` 筛出唯一 ¥0.20 应收并选择，经真实表单创建 `SK202611120022`，结果页明确现金待交账、未审核和未核销；744/750/753 已实际查看作废详情重新登记入口、新结果和待处理撤销入口。
- 空原因点击确认显示“请填写撤销原因”（755 XML，PNG 未列入实际查看清单）。随后输入 `E2E-RECREATE-CANCEL` 并武装一次撤销响应丢弃；第一次上游 HTTP 200，代理只丢弃该次响应，758 已查看详情仍显示待交账和简洁连接错误，没有伪报撤销成功。
- 759 重开对话框原因仍预填，使用同一稳定键手动重试；第二次正常 HTTP 200。760 已查看详情回读已作废、原因和“1 笔应收已解锁”，761 已查看列表已作废/已解锁、待交账数由 7 回到 6。762 保存代理事件摘要并恢复直通，最终 `dropNextPath=""`。
- SELECT-only 763 证明新收款只有 1 笔且为 `CANCELLED/VOID`，创建/撤销 COMPLETED 幂等各 1 条、CREATE/CANCEL 成功日志各 1 条；`AR202611120018=NORMAL`、无占用收款单、已收 0、未收 ¥0.20，核销、资金、客户账户、往来和交账明细均为 0。原 `SK202611120017` 保持原状态/原因，764 重跑 729 证明原 21 笔终态没有被新链污染。
- 机器结果新增 `receiptResultListAndCancellationAcceptance` 及对应断言，765 校验 75 个新增 evidence 路径全部存在、JSON 可解析，根 `entireAppAcceptanceCompleted=false`；追踪清单升级 V1.53。客户账户快照仍为 `E2EC001 / ar_balance=-35.00 / advance_balance=0.00 / version=0`，完整基线/增量核对未完成，未直改账户，也不把该值直接归因于本轮 21 笔或新撤销链。
- 本切片不证明全部 38 屏、完整视觉、其他视口或整体 APP 完成。中文客户名设备筛选、屏 19～21 差异/驳回、屏 15 正数逾期、拒收入库后续审核、差异授权、MySQL、正式签名和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 四十九、交账差异/确认、真实分页与下一页断流恢复（2026-11-12）

### 1. 真实差异交账、驳回重交与财务确认

- 屏 19～21 使用 emulator-5554 经 18085 响应代理访问 18084 隔离后端和 g 隔离 H2，完成真实提交→PC 处理→APP 同单回读，不连接 8080 或真实业务库。`JZ202611120001` 应交 ¥0.20、实缴 ¥0.19、差异 -¥0.01，非零差异确认被服务端拒绝，不自动核销；PC 以 `E2E-HANDOVER-DIFF-REJECT` 原因真实驳回后，APP 回读 REJECTED。收款退回 PENDING_HANDOVER、清空当次交账占用，但 AR 继续保持 SETTLING。
- 随后以 6 笔真实收款、应交/实缴各 ¥3.00 重交 `JZ202611120002`，经真实 PC 页面确认，APP 同单回读 APPROVED。SELECT-only H2 792 证明 6 笔收款自动审核、6 个 AR 严格定向核销并解锁，核销/资金/客户/往来流水各 6 条且各合计 ¥3.00；重复确认只返回原 APPROVED 结果，没有重复入账。778~793 证据已归档，783/787/793 APP 截图已实际查看。
- 差异授权仍保持原边界：没有擅自把差额记为短款费用或长款收入，没有 FIFO 分摊争议金额，也没有把差异单自动全额核销。当前只支持真实核对、驳回重交和无差异严格定向确认。

### 2. 列表/详情后续状态与三项先红后绿修复

- 屏 20 的全部/已确认/有差异/当时真实待确认空态及 `JZ202611120001`、`JZ202611120002` 同单详情路由已在设备通过，796~801、837/838 关键截图已实际查看。旧驳回详情现回读收款当前后续状态，不改写原驳回历史；列表底部独立说明差异处理和后续锁状态，工作台快捷交账与待交账两个入口返回后均重新请求 dashboard。
- 下一页错误自动重发、旧驳回后续状态、工作台返回刷新和列表后续说明均有旧实现红灯与修复后绿灯证据（766/767、802~804、812/813、827/828）。后端 compile 成功（805），package 首次因运行中 JAR 占用导致 rename 失败（808），重试 BUILD SUCCESS（810）。Flutter analyze 无问题，最终全量 433 项测试通过（830）。
- 中间一次流式 APK 安装挂起且 817 日志为空，未当作安装成功；后续以 push、设备载荷哈希、`pm install -r` 和设备内 base.apk 哈希复核恢复（818~820）。

### 3. 十七条真实业务链与 H2 只读终检

- 新增 `sales-app-handover-pagination-fixture.mjs`，只允许显式隔离、非 8080 的本机后端，固定三类幂等键，仅调用真实 APP/PC API，不删除、不直插或直改业务表。每条链为 0.1 瓶自提订单→PC 审核→PC 创建/审核出库→PC 全签收→生成 ¥0.20 AR→APP 登记 ¥0.20 现金→APP 单收款无差异交账。
- 第一次创建把 `receiptNo` 误传入 `receiptIds`，真实服务端返回「部分现金收款单不存在」，保留 845 initial-failure；改用真实 `receiptId` 主键、候选字段改用 `expectedAmount` 后按原稳定幂等键续跑成功，没有重复创建业务链。
- 最终生成 `XSDD202611120035~0051`、`XSCK202611120023~0039`、`XSFH202611120023~0039`、`AR202611120022~0038`、`SK202611120023~0039`、`JZ202611120003~0019` 各 17 笔。交账总计 21，第一页 20，第二页 1，两页单号唯一数 21，最旧第二页记录为 `JZ202611010001`；执行后待交账候选为 0 笔/¥0.00。
- SELECT-only H2 856 证明新 17 个交账均 PENDING_CONFIRM、每笔 1 个收款，应交/实缴合计各 ¥3.40、差异 0；17 笔收款均 PENDING/PENDING_HANDOVER_CONFIRM，17 个 AR 均 SETTLING 且锁主正确。订单/出库/发货/AR、定向分配各 17，三类创建幂等各 17 且全部 COMPLETED，交账 CREATE 成功日志 17，库存 OUT 流水 17 笔合计 1.70 瓶。新链核销/资金/客户/往来流水均为 0，历史驳回和已确认交账保持不变。

### 4. 屏 20 第二页响应丢弃与手动恢复

- 当前包实机首屏 867 显示全部 21、待确认 17、已确认 2、有差异 1。只对 `/api/sales/app/handover/page` 武装一次响应丢弃；下一页上游 HTTP 200 后响应被丢弃，869 保留第一页已有记录，底部显示「无法连接服务器，请检查网络后重试」和「重试加载下一页」，尚未追加第二页。
- 等待并继续上下滚动后，870 错误和手动重试入口仍稳定存在；从最后武装点切片的非敏感代理摘要证明手动重试前分页请求只有 1 次，没有自动重发。点击手动重试后只新增一次 HTTP 200 请求，871 真实追加 `JZ202611010001`，显示已确认、1 笔、实缴 ¥20.00、已自动核销，错误与重试按钮消失。867、869~871 PNG 均已实际查看，873 汇总为 2 次分页请求、1 次断流、1 次成功手动重试，不含 token 或响应体；代理最终恢复直通且 `dropNextPath=""`。

### 5. 重启后地址、构建安装与机器结果

- 重启后主机地址由旧 `192.168.1.3` 变为 `172.18.0.67`，APP 持久化运行时覆盖优先于编译参数。新 APK 在 `sales_app/` 工程目录以 `API_BASE=http://172.18.0.67:18085/api` 构建成功，并通过 APP 自身「服务器地址」弹层保存同一地址；859/860 记录地址修正，864/865 证明重新登录、选仓和工作台恢复。
- 第一次在错误目录构建报「No pubspec.yaml file found」，保留 initial-failure 后在正确工程目录重建成功。847~852 记录构建、push、设备载荷哈希、`pm install -r` Success 和设备内 base.apk 哈希复核；当前 debug APK SHA-256 为 `4e855f22b785c20369e73f7b29333edc2bb60cec70218e6cf4e9b0b310b2cc54`。
- 机器结果新增 `handoverAcceptance`，覆盖本组真实财务、列表/路由、缺陷回归、17 条分页链、H2 终检和第二页断流恢复。874 验证 115 条新增 evidence 路径全部存在、JSON 写入后可重新解析、APK 哈希格式正确；`handoverFullVisualAndOtherViewportsVerified=false`、`handoverDifferenceAccountingAuthorizationCompleted=false`、`entireAppAcceptanceCompleted=false`。

### 6. 完成边界

- 本切片关闭屏 19～21 的真实差异驳回/无差异重交/财务确认与严格定向核销，以及屏 20 状态/空态/同单路由、真实分页和下一页断流手动恢复，不扩展为屏 19～21 完整视觉、其他视口、全部 38 屏或整体 APP 验收完成。
- 追踪清单升级 V1.54，PRD-38 索引追加同批实施验收记录。屏 15 正数逾期、拒收入库后续审核、屏 28/33/34 其余状态、客户账户 -35 完整基线、差异授权、MySQL、正式签名、真实手机 GPS 和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 五十、业绩四期间、拜访三期间与计划编辑真实设备闭环（2026-11-12）

### 1. 屏 28 四期间、趋势与 Top5 对账

- 在 emulator-5554 沿用当前 debug APK，经 18085 代理访问 18084 隔离后端和 g 隔离 H2，完成本月/上月/本季/本年真实切换。本月、本季、本年均为订单 ¥117.40、签收 ¥111.40、退货 ¥34.00、净销售 ¥77.40、回款 ¥72.00、应收 ¥5.40；相同数值来自同一批业务数据落在不同期间，不记为三个独立数据集。
- 上月前五个期间指标均为 0，应收仍为当前快照 ¥5.40。六月趋势仅 2026-11 非零，月均 ¥19.57、最高 ¥117.40；本月客户 Top5 为联调客户一 ¥83.40/41 单、联调客户二 ¥34.00/1 单，商品为联调饮用水 ¥117.40/10.70，上月两类 Top5 为真实空态。SELECT-only H2 889 与设备一致，877~884 主要截图已实际查看。
- 口径说明弹层真实展示订单/签收/实际退货入库/跨期扣减规则。首屏 summary 上游 200 响应丢弃后显示简洁网络错误和重试，手动重试只新增一次成功请求并恢复本月指标；886~888 已查看，890 仅保留非敏感代理字段，代理恢复直通。金额脱敏实机、完整视觉和其他视口仍未完成。

### 2. 屏 33 三期间与同一拜访详情

- 本周在 2026-11-09～11-12 当前隔离数据下显示有效 0、仅打卡 0、计划完成率 — 和真实空态；上周显示有效 3、仅打卡 3、计划完成率 50%，六条记录区分有效与仅打卡；本月显示有效 4、仅打卡 5、计划完成率 44%。不能用本周空态推断历史无数据，也不能把 VISITING 计为有效拜访。
- 从本月第一条进入 `VR18E0FC0FEA13`，回读联调客户一、COMPLETED、ORDER/RECEIPT/RETURN、SELF 来源、三张真实关联单和签到/离店定位。SELECT-only H2 914 的三期间统计、详情状态和结果与设备一致，893~896 已归档并实际查看主要截图。

### 3. 屏 34 日期草稿、调序、移除与真实保存

- 在 11 月 14 日通过真实客户选择器依次加入 E2EC001、E2EC002、K000001，已加入项如实显示「已在计划中」；通过上下移调为 E2EC002→K000001→E2EC001，再移除首项 E2EC002。填写备注 `E2E-PLAN-1114-REORDER` 后切到 11 月 15 日显示该日独立空草稿，返回 11 月 14 日恢复两家、顺序和备注。
- 点击保存只产生一次 `/sales/app/visit-plan/save` 且上游 HTTP 200，成功 Toast 后返回并重新请求列表；913 回读 K000001→E2EC001 两个待拜访明细及相同备注，不把 Toast 单独当保存证据。
- SELECT-only H2 914 证明 `VPAB12EA00C54D` 只有一个 SELF 主表，最终明细为 seq=1 K000001、seq=2 E2EC001，均 PENDING，E2EC002 剩余数为 0；没有直接 SQL 业务写入。897~913 主要截图已实际查看，915 仅含请求序号/时间/动作/方法/路径/上游状态。

### 4. 机器结果与完成边界

- `performanceAcceptance` 校验 27 条新增 evidence 全部存在，四期间/Top5/趋势/断流/口径断言为真，完整视觉/其他视口及金额脱敏实机为假；`visitRecordsAndPlanAcceptance` 校验 39 条新增 evidence 全部存在，三期间/详情和计划编辑/H2 断言为真，完整视觉/其他视口为假。916 写后重新 JSON.parse 成功。首次归档因 H2 输出 CRLF 与字面 `\n` 断言不匹配失败，归一化换行后重跑通过，不是业务保存失败。
- 本组只增加验收脚本、证据和文档，没有修改 Flutter/Java 生产代码，没有重建或重装 APK，也没有重新执行 Flutter 全量测试；当前设备内 debug APK SHA-256 仍为 `4e855f22b785c20369e73f7b29333edc2bb60cec70218e6cf4e9b0b310b2cc54`。
- 追踪清单升级 V1.55，PRD-38 索引追加同批记录，`entireAppAcceptanceCompleted=false`。屏 28/33/34 完整视觉和其他视口、业绩金额脱敏实机及其余页面/边界仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 五十一、拓店/拜访系统相册闭环与窄屏按钮溢出修复（2026-11-12）

### 1. 拓店系统相册、真实提交与进度回读

- 在 emulator-5554 经 18085 响应代理访问 18084 隔离后端和 g 隔离 H2，拓店申请通过 Android 系统 DocumentsUI 选择真实图片，上传至 E2ES001 的 CUSTOMER 命名空间；921 为系统相册，922 为上传后的页面。随后以稳定草稿幂等键真实提交 `CAPP202611120001`，成功页、申请进度列表和详情回读同一门店、联系人、地址及待审核状态，931~934 已实际查看。
- 上传后的 JPEG 已独立读取，确为有效图片；详情两次鉴权图片 GET 均为 HTTP 200。长图在 `BoxFit.cover` 容器中按宽度放大并裁切，中部近似空白不等于上传或 GET 失败，也不据此宣称图片完整视觉验收。
- SELECT-only H2 948 证明该申请仍为 PENDING，`created_customer_code` 和 `audited_at` 均为空，CUSTOMER 对象键归属本人；本轮没有执行 PC 审核，不能写成审核通过或正式客户建档。

### 2. 已有照片操作按钮先红后绿修复

- 真实设备 922 发现已有照片后的「拍照／相册／重拍」固定宽度 Row 右侧溢出 13px；新增 390px Widget 回归后旧实现真实报 `A RenderFlex overflowed by 16 pixels on the right`，红灯保留在 923。
- `customer_apply_page.dart` 仅将操作区改为 `Wrap(spacing: 10, runSpacing: 8)`，移除显式间距节点，上传和业务提交逻辑不变。修复后拓店专项 4/4、Flutter 全量 434/434、`flutter analyze` 和 debug APK 构建通过，日志 924~927。
- APK 以本地 SHA-256→push→`pm install -r`→设备内 base.apk SHA-256 的非流式链安装，二者一致为 `59929be5ef6892526635f53ea12ed322efcce468f5b78ed9cb94526caae60534`。930 实际查看同一草稿与照片恢复、重拍换到第二行且无溢出。

### 3. 拜访系统相册、离店与同记录详情

- 通过真实客户列表对 E2EC001 执行「加入今日拜访」，936~938 回读成功提示和今日 1 家/待拜访 1；不是给屏 9 臆造原型没有的加入按钮。原生单次定位签到生成 `VRC3BF7F458C49`，940 显示真实签到时间和 VISITING。
- 结果页选择「仅沟通」、填写 `E2E_Gallery_Visit_1112`，再次通过系统 DocumentsUI 选择图片并上传至本人 VISIT 命名空间；943 已实际查看照片缩略图和保留的沟通内容。点击完成离店后再次原生单次定位，945 显示「本次拜访已完成／服务端判定为有效拜访」及真实签到、离店时间。
- 返回计划后 946 为 1 家/完成 1/待 0/100%，进入同一详情 947 回读 COMMUNICATION、沟通记录、现场照片（1）和签到/离店定位。SELECT-only H2 948 证明记录 COMPLETED、valid_visit=1、results=COMMUNICATION，1 张 SCENE 照片对象键属于 E2ES001/VISIT，计划明细 COMPLETED 且 `visit_record_id` 关联同一记录；没有直接 SQL 业务写入。

### 4. 机器归档与完成边界

- 949 只提取请求序号、时间、动作、方法、路径和上游状态，不含 token、请求/响应体或密码。机器结果新增 `galleryCheckoutAcceptance`，45 条新增 evidence 全部存在；950 证明写后 JSON.parse 成功、APK 哈希一致、`entireAppAcceptanceCompleted=false`。
- 首次归档要求 VISIT 图片必须有两次 GET，实际只有缩略图的一次真实 200，详情沿用图片缓存；已将断言改为一次真实 GET 加详情可视回读，没有为凑次数伪造请求或声称第二次网络下载。
- 追踪清单升级 V1.56，PRD-38 索引追加同批记录。本切片未修改 Java 后端生产代码；真实相机、外部地图、第三方推送继续人工验收，完整视觉/其他视口、真实手机 GPS、MySQL、正式签名和整体 APP 仍未完成；未提交、未推送、未合 main、未上线。

## 五十二、屏 14 拒收入库真实 PC 审核、回库与重复审核边界（2026-11-12）

### 1. 审核前基线与真实 PC 驱动

- 继续前序屏 14 部分拒收和全部拒收两条真实业务链，目标为 `JSRK202611120001`、`JSRK202611120002`，各回库 E2EG001 联调饮用水 1 瓶，原出库成本均为 ¥1.20。SELECT-only H2 952 固定审核前状态：两单均 PENDING、`stock_updated=FALSE`、无审核人/时间，目标拒收库存流水为 0；E2EG001 联调一号仓实物/锁定/可用为 945.30/942.00/3.30，批次数量 945.30。
- 新增 `sales-app-reject-inbound-audit-pc-e2e.mjs`，强制 `SALES_APP_E2E_ISOLATED=YES`，只连接真实 headless Edge→5174 隔离前端→18084 隔离后端→g 隔离 H2。首轮只读探针在初始文档访问 localStorage 失败，尚未登录或审核；增加显式导航并等待 5174 登录页后重跑成功，953 证明两单均待审核/未入库且有可用“审核”入口，浏览器无运行错误。
- 主流程不是直接调用两次审核来代替页面操作：逐单点击行内“审核”，等待同一待审核抽屉和可用“审核入库”，点击按钮并由 CDP 接受真实原生 confirm。两次 `/sales/reject-inbound/audit` 均 HTTP 200，原生确认恰好两次；列表逐单回读已审核/已入库，操作变为查看/反审核。954~957 已逐张实际查看。

### 2. 重复审核与已审核只读详情

- 主流程完成后，以已登录 PC 会话分别重放两次真实审核接口，均返回 HTTP 400 和“仅待审核的拒收入库单可审核，当前状态：已审核”。两次成功审核与两次拒绝审核的非敏感网络事件均保留，未记录 token、请求头或响应体。
- 随后从列表真实点击“查看”，两单均回读已审核、是否已更新库存=是及原明细数量/成本，只读详情不再出现“审核入库”；958/959 已逐张查看。没有执行反审核，最终两单保持已审核/已入库。
- 960 主结果证明浏览器 Runtime 错误为 0，主审核动作由真实 PC UI 驱动，没有直接 SQL 业务写入，也没有使用 8080 或真实业务库。

### 3. SELECT-only H2 库存、流水与来源财务终检

- SELECT-only H2 961 回读两单均 APPROVED、`stock_updated=TRUE`、主表/明细数量 1、成本 ¥1.20、批次 E2EBATCH001，审核人和审核时间非空，`approved_stock_updated_count=2`。
- 库存余额由 945.30/942.00/3.30 变为 947.30/942.00/5.30，批次数量由 945.30 变为 947.30，成本仍为 ¥1.20。目标流水只有两条 IN：第一单 1 瓶/¥1.20/结存 946.30，第二单 1 瓶/¥1.20/结存 947.30；聚合为 2 条、2 瓶、¥2.40。两次重复审核后没有第三条流水或额外库存。
- 两单 GENERATE、UPDATE、AUDIT 成功日志各 1；PC 抽屉审核前按现实现真实保存一次，因此 UPDATE 日志与审核日志分别留痕。来源部分拒收发货单仍为签收 ¥2/拒收 ¥2、1 笔 AR ¥2 且未收 0，全部拒收仍为签收 ¥0/拒收 ¥2、无 AR；拒收入库审核没有重算或重复生成财务结果。
- 首次 961 查询误把流水金额列写成不存在的 `cost_amount`，H2 返回 Column not found，未把该输出当作通过。按 `V1__schema.sql` 的真实列名改为 `amount` 后重跑全部 SELECT，最终 961 无 SQL 错误；该修正只涉及只读验证脚本，没有修改生产代码或业务数据。

### 4. 机器归档与完成边界

- 新增 `sales-app-record-reject-inbound-audit-results.mjs`，校验审核前后 PC 行状态、两次成功审核、两次原生确认、两次重复审核 400、库存/批次/流水/日志/来源财务和证据路径。机器结果新增 `rejectInboundAuditAcceptance` 及对应断言，16 条新增 evidence 全部存在；962 证明写后 JSON.parse 成功，`entireAppAcceptanceCompleted=false`。
- 追踪清单升级 V1.57，PRD-38 索引追加同批记录。本切片只新增验收脚本、证据和文档，未修改 Flutter/Java/Vue 生产代码，未重建 APK，也未把此前 Flutter 434 项记为本轮新跑。
- 屏 14 后续拒收审核链至此闭合，但不扩展为完整视觉、其他视口、全部 38 屏或整体 APP 验收完成。屏 15 正数逾期、中文客户名设备筛选、其余页面/视口、差异授权、MySQL、正式签名和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 五十三、屏 18 中文客户名称真实设备输入与筛选（2026-11-12）

### 1. 真实导航、中文剪贴板与输入框回读

- 保持 emulator-5554、当前 debug APK SHA-256 `59929be5…534`、18085 响应代理、18084 隔离后端和 g 隔离 H2，不连接 8080 或真实业务库。APP 冷启动保留隔离登录和选仓会话，从工作台进入“我的→收款记录”，968 回读全部 44、待确认 6、已核销 14；969 证明“查询收款记录”弹层已打开且真实 `EditText` 聚焦、初始值为空。
- 复用既有 `ClipboardProbe.java` 和设备 dex，在 APP UID 下通过原生 Binder 将系统剪贴板设为“联调客户二”，969 文本证据精确回读 `hasPrimaryClip=true`、`itemCount=1`、`text[0]=联调客户二`。该步骤只准备系统剪贴板，不单独记作中文筛选通过。
- Android `KEYCODE_PASTE`（279）没有填充 Flutter 输入框，Android 9 的 `input` 命令也不支持 `keycombination`，这些尝试均未记作成功。改用此前订单筛选已验证的 `/dev/input/event2` 底层 Ctrl+V 序列，依次发送 Ctrl/V 的 down/up 与 SYN 事件；971 XML 直接证明聚焦 `EditText.text="联调客户二"`，971 截图已实际查看，未以 Dart 控制器或直接填接口参数替代设备输入。

### 2. 真实接口与排他性结果

- 点击弹层“查询”后，973 非敏感网络摘要记录同一请求链 `POST /api/sales/app/receipt/page`：forward sequence 144、response sequence 145、upstreamStatus=200。摘要仅保留 sequence/time/action/method/path/upstreamStatus，不记录 token、请求头、查询体或响应体。
- 972 XML 与截图证明页面显示“查询：联调客户二”，收款卡片恰好 1 张：`SK202611100001 / AR202611100001 / 联调客户二 / 微信 / 待确认到账 / ¥6.00 / 11-10 01:06`。实际金额以真实接口回读为准，不沿用预估的 ¥34.00；结果未混入联调客户一或当前列表首张 `SK202611120039`。972 截图已实际查看。

### 3. 机器归档与完成边界

- 新增 `sales-app-record-receipt-chinese-filter-results.mjs`，强制 `SALES_APP_E2E_ISOLATED=YES`，校验剪贴板、聚焦空白初态、粘贴后的真实 `EditText.text`、筛选 chip、唯一卡片及全部关键字段、其他客户排除、HTTP 200 请求链和证据路径；974 证明 14 条新增 evidence 全部存在，写后 JSON.parse 成功。
- 机器结果新增 `receiptChineseCustomerNameFilterAcceptance`，`receiptChineseCustomerNameDeviceFilterVerified=true`，同步将原收款切片的 `customerNameChineseDeviceInputVerified` 改为 true 并移除旧中文输入限制。本切片未修改 Flutter/Java/Vue 生产代码，未直接写业务库，未重建或重装 APK。
- 本切片只关闭屏 18 中文客户名称设备输入与筛选缺口，不扩展为屏 17/18 完整视觉、其他视口或整体 APP 完成；`receiptFullVisualAndOtherViewportsVerified=false`、`entireAppAcceptanceCompleted=false`。屏 15 正数逾期、客户账户基线解释、差异授权、MySQL、正式签名和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 五十四、屏 17/18 三档视口、真实结果与受控撤销清理（2026-11-12）

### 1. 真实设备页面检查

- 保持 emulator-5554、当前 debug APK SHA-256 `59929be5…534`、18085→18084 隔离链和 g 隔离 H2，未连接 8080 或真实业务库。density 440/480/400 分别对应约 392.7dp、360dp、432dp 宽度；每次检查后恢复 440。
- 屏 18 的 975/976 回读客户二唯一收款卡，977~980 覆盖详情顶部、底部、应收分配、来源发货单、真实凭证、财务说明和撤销按钮；六张截图均已实际查看。360dp 列表单号有省略，但详情完整显示 `SK202611100001 / AR202611100001 / 微信 / ¥6.00 / 登记时未收 ¥34.00`，未见根级横向溢出。这些视口检查没有点击客户二历史单撤销。
- 屏 17 另通过真实应收筛选和收款表单选择 `AR202611120018`、现金 ¥0.20，创建 `SK202611120040`。986~988 在三档视口回读同一真实单号、联调客户一、现金、应收、金额和“已登记·待交账”，结果卡、提示卡及“收款记录/去交账”完整，三张截图均已实际查看。结果只表示登记和锁定，不表示已审核、已核销或已交账。

### 2. 真实创建、受控撤销与 H2 终检

- 989 证明新单位于真实收款列表第一行；990/991 进入撤销对话框，991b 直接证明聚焦 `EditText.text="E2E-VIEWPORT-CLEANUP"`，随后点击真实“确认撤销”。992 XML/截图已查看：状态为“已作废”、原因一致，并明确回读“收款已撤销，1 笔应收已解锁”。
- 994 非敏感网络摘要仅保留 sequence/time/action/method/path/upstreamStatus；`POST /api/sales/app/receipt/create` 与 `POST /api/sales/app/receipt/cancel` 均为 HTTP 200，不记录 token、请求体或响应体。
- 993 全程 SELECT-only：新单为 `CANCELLED/VOID`，`AR202611120018=NORMAL`、锁主为空、已收 0、未收 ¥0.20；创建/撤销 COMPLETED 幂等各 1，CREATE/CANCEL 成功日志各 1；核销、资金、客户账户、往来和交账明细五类记录均为 0。该验收单已清理，没有留下额外应收锁，也没有用 SQL 改写业务状态。993 同时只读回读客户账户当前快照 `ar_balance=-38.00`，不据此擅自修复或归因，历史基线/增量核对仍单列。

### 3. 机器归档与完成边界

- 新增 `sales-app-extract-receipt-viewport-network.mjs` 和 `sales-app-record-receipt-viewport-results.mjs`，强制 `SALES_APP_E2E_ISOLATED=YES`，校验三档页面、真实创建、原因输入、撤销回读、HTTP 200、H2 终态/解锁/幂等/日志/零副作用及证据路径。995 证明 34 条新增 evidence 全部存在、写后 JSON.parse 成功。
- 机器结果新增 `receiptViewportAndCleanupAcceptance`，`receiptOtherViewportsVerified=true`、`receiptVisualViewportCleanupVerified=true`；完整原型视觉仍明确为 `receiptFullPrototypeVisualVerified=false`，组合标记 `receiptFullVisualAndOtherViewportsVerified=false`，`entireAppAcceptanceCompleted=false`。
- 本切片未修改 Flutter/Java/Vue 生产代码，未直接写业务库，未重建或重装 APK；截图检查不冒充完整原型视觉或逐像素对照。屏 15 正数逾期、其他页面/视口、客户账户历史完整解释、差异授权、MySQL、正式签名和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 五十五、PRD-35 在线应收形成流水、撤销联动与历史缓存闭环（2026-11-12）

### 1. 根因、真值与修复顺序

- 993 只读快照中的客户一缓存 `ar_balance=-38.00` 与当时 `fin_ar.unreceived_amount` 真值 -28.60 相差 9.40。该差额恰好等于 `2.00 + 37 × 0.20`，即当时 38 笔新 AR 的形成总额；全库另有客户二 1 笔缺形成流水，合计 39 条，结算流水缺失为 0。
- `JZ202611120002` 的真实 6 笔结算合计 ¥3.00，可完整解释 -35.00→-38.00。`SK202611120040` 撤销本身没有客户账户流水，根因不是该撤销，而是新 AR 在线形成时没有增加形成流水、后续结算却在线扣减缓存。
- 本轮坚持先写旧实现先红回归、修在线代码并用新单验证，再通过真实 PC“数据修复”一次性纠正历史缓存；不直接 UPDATE 账户或流水表，不用 repair 代替在线闭环，也不擅自增加短款费用、长款收入、FIFO 或其他财务规则。

### 2. 集中在线形成与受控删除

- `CustomerAccountService.postArForming(arNo)` 在同一业务事务重读已插入的 `fin_ar`，锁定客户账户并以 `AR:<ar_no>` 幂等写入形成行；与历史 repair 共用 `buildFormingFlowLine`，统一类型、金额、红字、来源、时间、摘要和结算状态。写入异常不捕获吞掉，必须回滚来源业务。
- 四类来源分别为签收 `AR_SIGN`、销售退货负向 `AR_RETURN`、客户费用收入无资金账户挂账 `AR_EXPENSE`、期初 `AR_OPENING`。签收人工审核/自动审核、退货审核、期初建账和费用审核均接入；飞单审核沿用真实发货/应收链。
- `deleteArForming(arNo)` 在删除 AR 前同时检查 `received_amount`、`fin_reconcile_record` 和非形成类型的下游流水；任一已收/已核销/已结算迹象均返回明确中文拒绝。只有未结算形成行可作为“流水只增不删”的唯一例外，与来源单在同一事务删除并重排余额链、同步账户缓存。
- 发货反审核/撤签、退货反审核、期初反建账和飞单反审核均接入该生命周期，关闭了飞单原来直接 DELETE AR 的旁路。客户费用只修复既有 FIN-EXP-001 无资金账户挂账缺口，没有新增供应商 AP 或费用反审核规则；到期日改由 Java 明确 `expenseDate+30天` 绑定，避免 H2 `DATEADD` 参数类型错误。

### 3. 先红后绿、事务回滚与全量回归

- 新增 `CustomerArFormingFlowTest`，使用内存 H2、全量 Flyway、真实 Controller/Service/JdbcTemplate，仅 mock 权限、日结、GL、库存、通知等外围依赖。997 在旧实现为 5 项、1 Failure+4 Errors，四类形成读取均为 `expected 1, actual 0`，是真实行为红灯而非编译失败。
- 最终 6 项覆盖四类形成、未结算撤删、repair 不双补、已结算撤签拒绝及形成流水写失败时真实 `TransactionTemplate` 整单回滚。已结算夹具全额收款后未收真值和缓存均应为 0，首轮误期 20 的测试预期已按真值修正，仍保留 AR/形成行不得删除的断言。
- 999 为专项 6/6，1000 为六个相关测试类共 29 项全绿，1001 覆盖飞单审核→反审核，1002 为后端全量 248 项、0 Failure、0 Error、BUILD SUCCESS。既有直接构造相关 Controller/Service 的测试均补真实 `CustomerAccountService`，没有用 mock 屏蔽新生命周期。
- 1006 首次 package 因运行中的 18084 隔离后端锁定旧 JAR 而失败；只停止该隔离后端后，1006b 打包成功，并用同一 g 隔离 H2、同一 18084 端口和新 JAR 启动 1007。没有停止或修改其他 Java 实例。

### 4. A 单在线形成与真实 PC 历史修复

- 1003 仅通过真实 APP/PC API 履约 A：`XSDD202611120052→XSFH202611120040→AR202611120039`，签收 ¥0.20，形成行 `CAFD008495FF29C / AR_SIGN / 未结算 / is_red=N`，账户余额 -38.00→-37.80。此时故意尚未修复历史数据，证明新代码本身在线形成。
- 新增 `sales-app-customer-account-repair-pc-e2e.mjs`，通过 headless Edge→5174→18084 进入真实“客户账户”页面，实际点击“数据修复”并接受原生确认。1004 第一次返回账户 2 个、补形成 39 条、结算 0 条、重排 4 链、差异 0；第二次补形成/结算均为 0。两次 `/api/finance/customer-account/repair` 均 HTTP 200，浏览器异常为 0。
- 1004a/b/c 已实际查看：修复前客户一为 -37.80，第一次后客户一 -28.40、客户二 34.00，第二次保持且页面明确零补缺。全过程没有 SQL 改账，原始网络摘要不含 token、密码或响应体。

### 5. 修复后 B/C、真实撤签与 SELECT-only 终检

- 1005 的 B 为 `XSDD202611120053→XSFH202611120041→AR202611120040`，修复后继续在线形成 ¥0.20，余额 -28.40→-28.20；C 为 `XSDD202611120054→XSFH202611120042→AR202611120041`，形成后余额到 -28.00。
- C 随后通过真实 `/sales/receipt/unsign` 撤签，余额恢复 -28.20，发货单回 `PENDING/待签收`，形成流水 API 查询为 0。A/B/C 订单创建幂等键各只有 1 条 COMPLETED；HTTP 摘要共 41 条均 200/code=0，不含 token、密码或响应体。
- 1008 全程 SELECT/WITH-only：A/B 各 1 条形成行，C 的 AR/形成行均为 0；全库 `missing_forming_flow_count=0`、`missing_settle_flow_count=0`、孤儿形成行 0、重复形成键 0、余额链断点 0、账户缓存真值差异 0。客户一缓存/真值同为 -28.20，客户二同为 34.00；最近两次修复成功日志分别明确 39 条和 0 条。
- 结果脚本首次在 B/C 业务断言全部完成后，结果对象和 console 各引用一次不存在的 `formingFlowCAfterUnsign`，导致 1005 未写出；这不是业务接口失败，也没有凭空补写结果。修正两处变量后，通过真实 B 撤签恢复修复后基线，再按原订单幂等键完整重跑 B/C。1008 如实保留恢复产生的重复 SIGN/UNSIGN 成功日志，最终业务单据和幂等记录未重复。

### 6. 机器归档与完成边界

- 新增 `sales-app-record-customer-ar-forming-results.mjs`，校验先红、6/29/248 回归、A/B/C 接口、PC 两次修复、H2 全部零差异、只读 SQL、幂等及证据路径。首次归档因 H2 输出 CRLF 与字面 `\n` 不匹配失败，统一归一化换行后通过，不是业务失败。
- 总机器结果新增 `customerArFormingLifecycleAcceptance`；1009 证明 27 条新增 evidence 全部存在、3 张 PC 截图已列入实际查看清单、写后 JSON.parse 成功。`receiptCustomerAccountBalanceBaselineReconciled=true`，`customerArFormingRealApiAndPcRepairVerified=true`，`entireAppAcceptanceCompleted=false`。
- 追踪清单升级 V1.60，PRD-38 索引追加同批记录。本切片修改 Java 生产代码和测试，未修改 Flutter/Vue 生产代码，未重建或重装 APK，当前设备内 APK 哈希不变；没有新增 Flyway 迁移。
- 此处只关闭 PRD-35 在线应收形成/撤销与本轮历史缓存差异，不扩展为全部财务场景、完整视觉或整体 APP 验收完成。屏 15 正数逾期仍受现有真实到期日规则限制，其他页面/视口、完整视觉、业绩金额脱敏实机、差异授权、MySQL、正式签名和实体硬件仍未完成；真实相机、外部地图、第三方推送继续人工验收；未提交、未推送、未合 main、未上线。

## 五十六、屏 28 真实逾期应收、原型差异与金额脱敏（2026-11-12）

### 1. 真实逾期口径与权限边界

- `SalesAppPerformanceService` 新增 `overdueArBalance`，与应收余额共用同一归属、当前登录仓、历史人员快照回退和客户/人员/仓库数据范围。只汇总非 `CANCELLED`、`unreceived_amount>0`、`due_date IS NOT NULL` 且到期日早于服务端当天的 `fin_ar.unreceived_amount`；到期当天、未来、无到期日、零、负向退货、他仓、他人和范围外客户均不计。
- 逾期与应收余额均为当前快照，不随本月、上月、本季、本年期间切换改变；字段归入 `VIEW_AR_BALANCE`，无权限时保留 `null`，Flutter 显示“含逾期 ¥—”，不伪造成 0。没有新增迁移，也没有直改业务库或到期日制造逾期。
- 原型客户榜“回款率”没有已拍板的分母与期间口径，本切片不擅自创造财务公式，继续展示接口真实订单数。

### 2. 无歧义原型差异与布局修复

- 退货格正数改为红色 `–金额`，0 和脱敏空值不伪造负号；蓝色净销售卡仍展示正数退货的“签收 − 退货”算式。净销售格说明改为“签收 − 退货”，回款说明改为“已核销收款”。
- 应收格改为原型琥珀色并展示真实“含逾期”；趋势月均/最高月及商品 Top5 金额补 `¥`。六格数字改为原型 18px，客户头像改为两字、40×40、12px 圆角及蓝/琥珀/紫/灰顺序配色。
- 首次补 `¥` 后，390px 大金额 Widget 夹具真实捕获趋势汇总 Row 横向溢出 17px；左右文本改为 `Expanded` 约束、8px 间距、单行省略及右对齐，未缩小或伪造金额。此项是布局回归，不混同为业务接口失败。

### 3. 先红后绿与全量回归

- 后端新增/扩展真实内存 H2 测试，旧实现 13 项中 4 项因 `overdueArBalance` 缺失或为 null 失败；实现后专项 13/13、0 Failure、0 Error，后端全量 `1033-backend-full-test.log` 为 BUILD SUCCESS。脱敏测试明确覆盖新增字段为 null，榜单真实单数、名称、数量和月份不变。
- Flutter 先在模型缺少 `overdueArBalance` 时发生契约编译红灯，随后补齐模型和页面；趋势布局红灯修复后专项 8/8、全量 436 项及 `flutter analyze` 全部通过。1032 保存本轮红绿摘要，1034/1035 保存全量与静态分析日志。
- 后端停止旧 18084 隔离进程后重新 package 并以原 g 隔离 H2、原端口启动；debug APK 使用 `API_BASE=http://192.168.1.3:18085/api` 重建并覆盖安装。首次设备哈希命令遗漏 `MSYS_NO_PATHCONV=1`，远端路径被转换而失败；修正后本地与设备内 SHA-256 均为 `746ad703001bb8d6e71d3cdd0ac678e028f9b467d565c47d753e742820430c45`。

### 4. 当前验收边界（设备结果待续）

- 三视口与非超管金额脱敏脚本已补真实服务器地址保存、登录选仓、可见节点位置驱动滚动、雷电广告明确关闭控件、有限 XML 转储重试和角色原快照恢复保护。控制面首次误用 PC `/auth/login` token 请求业绩，被端隔离正确返回 HTTP 401；已改为 `/sales/app/login + E2E_WH_1`，不能把该 401 记作业绩业务回归。
- 截至本节首次写入，最终三视口与真实撤权/恢复结果尚未取得，分类服务超时拦截的调用均未执行；因此 `performanceMaskedAmountRealDeviceVerified`、`performanceFullVisualAndOtherViewportsVerified` 和 `entireAppAcceptanceCompleted` 继续保持 false，不写设备通过结论。
- 本切片已修改 Java/Dart、测试和 V2.1 口径说明，追踪清单升级 V1.61；未提交、未推送、未合 main、未上线。真实相机、外部地图、第三方推送继续人工验收，其余页面、完整视觉、MySQL、正式签名、真实手机 GPS 和实体硬件仍未完成。

## 五十七、屏 18 收款记录列表状态信息对齐原型（2026-12-04）

### 1. 静态原型核对发现的两处无歧义差异

- 原型屏 18 中，待确认到账的微信单右侧副信息为“已传凭证”，已核销现金单右侧为交账单号（`HJ…001`），副行时间为“10-28 已交账”。旧实现列表副信息一律优先取应收号，导致有凭证的待确认单被应收号覆盖、已核销现金单无法回读交账单号和财务确认日期。
- 后端 `fin_receipt_bill` 已有 `sales_handover_no`（V140）与 `audit_time`（V32），无需新增迁移或改动收款、交账、核销状态机，只做只读字段透出。

### 2. 实现内容（不改业务规则）

- `SalesAppReceiptService.mapReceipt` 增加 `handoverNo`（取 `sales_handover_no`）和 `confirmedAt`（取 `audit_time` 转 LocalDateTime 文本，为空给 null），列表与详情同一映射，分页装配、脱敏和本人当前仓过滤逻辑不变。
- Flutter `ReceiptRecord` 增加同名两字段并保留空串默认值；列表 `_ReceiptRow` 副信息改为：`VOID` 显示“已解锁”；`RECONCILED` 且有交账单号时显示交账单号；`PENDING_CONFIRM` 且 `proofCount>0` 时显示“已传凭证”；其余仍显示应收号（多笔显示“首号 等 N 笔”）。
- 新增 `formatStatusDate`：已核销行按服务端 `confirmedAt` 显示“MM-DD 已交账/已核销”，跨年补全年份；时间缺失时只显示状态文案，不用创建时间冒充。待处理行继续沿用 `formatOrderSubmittedAt` 的今天/昨天/月日规则。

### 3. 先红后绿与全量回归

- 后端先在 `cashMustUseIdempotentHandoverBeforeStrictConfirmation` 追加断言，旧实现 9 项中 1 项因缺少 `handoverNo` 失败；实现后专项 9/9 通过，后端全量 `mvn -o test` BUILD SUCCESS。
- Flutter 先加两条 Widget 断言（待确认有凭证显示“已传凭证”且不显示应收号；已核销现金显示交账单号与“10-28 已交账”且不显示应收号），旧实现两项如预期失败；实现后收款专项转绿，全量 436 项全部通过。
- `flutter analyze` 首次报 `curly_braces_in_flow_control_structures`（格式化后单行 if 缺花括号），补花括号后重跑为 No issues found，并再跑一次全量 436 项确认无行为影响。新增 `formatStatusDate` 的确定性单测并入 `order_query_test.dart`。
- 同期修正屏 28 三视口设备脚本：360dp 下大滑动把“近 6 个月订单额”标题滚出屏幕，旧断言误判失败；改为月均可见后小幅回滚并用可见 bounds 断言标题真实入镜。该修正只涉及测试脚本，未改生产代码；修正后的完整三视口与非超管脱敏实机尚未跑完，不记通过。

### 4. 当前验收边界

- 本切片仅对齐列表只读展示，不改任何写接口、锁、核销或交账逻辑；新 APK 尚未重建，屏 18 新文案的真机回读待后续设备验收，`receiptFullPrototypeVisualVerified` 与整体完成标记继续为 false。
- 本节改动随本次分支提交入库，未推送、未合 main、未上线。
