# sales_app · 管理通（业务员端）

第一阶段可运行 Flutter 骨架。视觉与交互严格对齐
`docs/管理通APP-业务员端-可交互原型.html`，端隔离点全部独立：
网络路径 `/sales/app/**`、JWT 端类型 `SALES_APP`、本地持久化 key `sales_app_*`。

## 已实现（本阶段）

| 模块 | 说明 |
| --- | --- |
| 登录页 | 工号/手机号 + 密码、记住工号（只存工号）、两步选仓入口；原型 Logo/字段/按钮/页脚 |
| 选仓页 | 登录第二步（内存凭据）+「我的→切换仓库」（需重输密码确认）；单选卡片、主仓/次仓徽标 |
| 五 Tab 壳 | 78px 底部导航、中央 42px 渐变「开单」按钮、`StatefulShellRoute.indexedStack` 保留各 Tab 状态 |
| 工作台 | 真实聚合接口容器 `GET /sales/app/dashboard/today`：加载/错误重试/空态齐全，无原型假数据 |
| 客户/业绩/我的 | 页面骨架（导航/搜索/分段控件就位），业务数据二期接入，点击提示不伪装已上线 |
| 通用组件 | AppCard（16px 圆角/选中高亮）、AppBadge、AppButton（46px）、AppBottomSheet、AppNavBar、加载/错误/空态、toast |
| 基础能力 | AppConfig（API 地址运行时可改，key 全 `sales_app_` 前缀）、Dio 封装（Bearer/统一响应解包/中文错误/401 回调）、AuthService（两步登录/会话恢复/SALES_APP JWT 预校验/退出）、go_router 登录态重定向 |

主题 token（原型 :root）：`#1667E8 #0E4FBC #EAF1FE #F4F6F9 #131721 #5B6472 #98A1AF #EBEEF3 #F2F4F8`
+ 语义色 green/amber/red/violet 各带浅底；卡片 16px、按钮 46px、Tab 78px、中央按钮 42px。
字体：Android 系统 CJK 默认回退即 Noto Sans CJK（思源黑体同一源码），不引入第三方字体文件，不使用微软雅黑。

## 后端契约（待后端落地，字段以登录响应实际为准）

- `POST /sales/app/login` `{username, password, warehouseId?}`
  两步选仓：单仓自动签发；多仓返回 `{needWarehouse:true, warehouses:[{warehouseId, warehouseCode, warehouseName, isPrimary}]}`；
  签发返回 `{token, user:{userId, username, displayName, employeeId, employeeCode, roleCodes, primaryRoleCode, roleName, warehouseId, warehouseCode, warehouseName, regionName?, mustChangePwd}, warehouses}`。
  JWT 必须携带 `appType=SALES_APP` 与 `exp`，否则客户端预校验拒绝、后端守卫 401。
- `GET /sales/app/dashboard/today`：工作台蓝色数据卡 + 今日待办聚合（字段全部可缺省）。

## 目录

```
lib/
  config/app_config.dart        服务器地址/持久化 key/超时
  theme/sales_theme.dart        设计 token + Material3 主题
  models/auth_models.dart       登录响应模型（WarehouseOption/SalesUser/LoginOutcome/SalesSession）
  models/dashboard.dart         工作台聚合数据模型
  services/api_service.dart     Dio 封装（Bearer/解包/中文错误/401）
  services/auth_service.dart    两步登录/会话恢复/SALES_APP JWT 预校验/退出
  router/app_router.dart        go_router + 登录态重定向
  ui/{login,shell,home,customers,order,performance,mine}/  页面
  widgets/                      通用组件
test/                           40 个用例：JWT 预校验/模型解析/会话恢复/Widget 冒烟/配置补全
```

## 运行与检查

```bash
# 依赖与检查
flutter pub get && flutter analyze && flutter test
# 模拟器/真机联调（换网后优先在登录页「服务器地址」改，不必重新出包）
flutter run --dart-define=API_BASE=http://<宿主机IP>:8080/api
# 出包
flutter build apk --debug
```

## 二期待接入

## 二期待接入

客户列表/搜索、选商品与取价（`/base/goods/sale-price`）、下单/收款/交账/退货/拜访全流程、
消息中心、业绩聚合、档案变更申请、推送与本地通知、扫码。
