import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../models/handover.dart';
import '../models/order.dart';
import '../models/receipt.dart';
import '../models/receipt_draft.dart';
import '../services/auth_service.dart';
import '../services/visit_location_gateway.dart';
import '../ui/customer_apply/customer_apply_list_page.dart';
import '../ui/customer_apply/customer_apply_page.dart';
import '../ui/customer_change/customer_change_list_page.dart';
import '../ui/customer_change/customer_change_page.dart';
import '../ui/customers/customer_detail_page.dart';
import '../ui/customers/customer_picker_page.dart';
import '../ui/customers/customers_page.dart';
import '../ui/home/home_page.dart';
import '../ui/handover/handover_detail_page.dart';
import '../ui/handover/handover_form_page.dart';
import '../ui/handover/handovers_page.dart';
import '../ui/login/login_page.dart';
import '../ui/login/warehouse_page.dart';
import '../ui/message/message_detail_page.dart';
import '../ui/message/message_settings_page.dart';
import '../ui/message/messages_page.dart';
import '../ui/mine/about_page.dart';
import '../ui/mine/accounts_page.dart';
import '../ui/mine/change_password_page.dart';
import '../ui/mine/help_page.dart';
import '../ui/mine/mine_page.dart';
import '../ui/mine/profile_page.dart';
import '../ui/order/order_confirm_page.dart';
import '../ui/order/order_detail_page.dart';
import '../ui/order/order_goods_page.dart';
import '../ui/order/order_page.dart';
import '../ui/order/order_success_page.dart';
import '../ui/order/orders_page.dart';
import '../ui/performance/performance_page.dart';
import '../ui/receipt/receivables_page.dart';
import '../ui/receipt/receipt_form_page.dart';
import '../ui/receipt/receipt_success_page.dart';
import '../ui/receipt/receipts_page.dart';
import '../ui/return/return_bill_form_page.dart';
import '../ui/return/return_detail_page.dart';
import '../ui/return/return_goods_confirm_page.dart';
import '../ui/return/return_goods_page.dart';
import '../ui/return/return_list_page.dart';
import '../ui/return/return_records_page.dart';
import '../ui/shell/app_shell.dart';
import '../ui/visit/visit_checkin_page.dart';
import '../ui/visit/visit_plan_edit_page.dart';
import '../ui/visit/visit_plan_page.dart';
import '../ui/visit/visit_record_detail_page.dart';
import '../ui/visit/visit_records_page.dart';
import '../ui/visit/visit_result_page.dart';

/// 业务员端路由表。
///
/// 登录态守卫：未登录只能访问 /login 与 /warehouse（两步登录第二步，
/// 需要内存中的待定凭据）；已登录访问 /login 重定向到工作台，
/// /warehouse 则放行（「我的→切换仓库」复用该页）。登出/401 清会话时
/// 通过 refreshListenable 自动重算，无需页面手动导航。
final GoRouter appRouter = GoRouter(
  initialLocation: '/home',
  refreshListenable: AuthService.instance,
  redirect: (context, state) {
    final logged = AuthService.instance.isLoggedIn;
    final loc = state.matchedLocation;
    final isLoginRoute = loc == '/login';
    if (loc == '/warehouse') {
      // 选仓页两种进入方式：登录第二步（内存有待定凭据）或已登录切换仓库
      if (logged) return null;
      return AuthService.instance.pendingUsername != null ? null : '/login';
    }
    if (!logged) return isLoginRoute ? null : '/login';
    if (isLoginRoute) return '/home';
    return null;
  },
  routes: [
    GoRoute(
      path: '/login',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const LoginPage(),
      ),
    ),
    GoRoute(
      path: '/warehouse',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const WarehousePage(),
      ),
    ),
    // 客户 360：全屏页（盖住底部 Tab），从客户列表点击进入。
    // extra 透传列表行里的客户名，数据加载完成前先做导航栏标题。
    GoRoute(
      path: '/customer/:customerCode',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: CustomerDetailPage(
          customerCode: state.pathParameters['customerCode'] ?? '',
          customerName: state.extra as String?,
        ),
      ),
    ),
    // 工作台快捷收款先选真实客户，再进入该客户的应收列表。
    GoRoute(
      path: '/receipt/customer',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const CustomerPickerPage(title: '选择收款客户'),
      ),
    ),
    // 待收应收（原型 15）：从客户 360 进入，客户归属仍由服务端复核。
    GoRoute(
      path: '/receivables/:customerCode',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: ReceivablesPage(
          customerCode: state.pathParameters['customerCode'] ?? '',
          customerName: state.extra as String?,
        ),
      ),
    ),
    // 收款登记 → 登记结果 → 收款记录（原型 16～18）。
    // extra 仅传本地草稿/服务端结果；账户、锁状态和财务结果仍由服务端裁决。
    GoRoute(
      path: '/receipt/register',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: state.extra is ReceiptDraft
            ? ReceiptFormPage(draft: state.extra! as ReceiptDraft)
            : const _MissingReceiptDraftPage(),
      ),
    ),
    GoRoute(
      path: '/receipt/done',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: ReceiptSuccessPage(result: state.extra as ReceiptRecord?),
      ),
    ),
    GoRoute(
      path: '/receipts',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const ReceiptsPage(),
      ),
    ),
    // 现金交账（原型 19～21）：草稿在页面内恢复，extra 仅传已提交的真实详情。
    GoRoute(
      path: '/handover',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const HandoverFormPage(),
      ),
    ),
    GoRoute(
      path: '/handovers',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const HandoversPage(),
      ),
    ),
    GoRoute(
      path: '/handover/:handoverNo',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: HandoverDetailPage(
          handoverNo: state.pathParameters['handoverNo'] ?? '',
          initial: state.extra as HandoverRecord?,
        ),
      ),
    ),
    // 我的单据 / 订单详情（原型 13/14）：全屏页，数据均从真实接口加载。
    GoRoute(
      path: '/orders',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const OrdersPage(),
      ),
    ),
    GoRoute(
      path: '/orders/:orderKey',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: OrderDetailPage(
          orderKey: state.pathParameters['orderKey'] ?? '',
        ),
      ),
    ),
    // 在线开单三连页（原型 10 选品 → 11 确认 → 12 成功）：
    // 全屏页盖住底部 Tab；会话状态在 OrderSession，extra 只传提交结果。
    GoRoute(
      path: '/order/goods',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const OrderGoodsPage(),
      ),
    ),
    GoRoute(
      path: '/order/confirm',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const OrderConfirmPage(),
      ),
    ),
    GoRoute(
      path: '/order/done',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: OrderSuccessPage(result: state.extra as OrderCreateResult?),
      ),
    ),
    // 退货（原型 22 选择来源发货单 → 23 按单表单 → 24 详情；37/38 按品选品与确认）。
    // 字面量路由（/return/records、/return/customer）排在动态段
    // /return/:applyNo 之前，go_router 亦按字面量优先匹配。
    GoRoute(
      path: '/returns',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: ReturnListPage(entry: state.extra as ReturnEntryCustomer?),
      ),
    ),
    GoRoute(
      path: '/return/customer',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const CustomerPickerPage(),
      ),
    ),
    GoRoute(
      path: '/return/records',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const ReturnRecordsPage(),
      ),
    ),
    GoRoute(
      path: '/return/by-order/:outboundNo',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: ReturnBillFormPage(
          outboundNo: Uri.decodeComponent(
            state.pathParameters['outboundNo'] ?? '',
          ),
        ),
      ),
    ),
    GoRoute(
      path: '/return/goods',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: ReturnGoodsPage(entry: state.extra as ReturnEntryCustomer?),
      ),
    ),
    GoRoute(
      path: '/return/goods/confirm',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: const ReturnGoodsConfirmPage(),
      ),
    ),
    GoRoute(
      path: '/return/:applyNo',
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        transitionDuration: const Duration(milliseconds: 220),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        child: ReturnDetailPage(
          applyNo: Uri.decodeComponent(state.pathParameters['applyNo'] ?? ''),
        ),
      ),
    ),
    // 拓店、档案纠错与申请进度：生产路由显式注入真实单次定位能力。
    GoRoute(
      path: '/customer-apply',
      pageBuilder: (context, state) => _fadePage(
        state,
        CustomerApplyPage(locationGateway: NativeVisitLocationGateway.instance),
      ),
    ),
    GoRoute(
      path: '/customer-apply/list',
      pageBuilder: (context, state) =>
          _fadePage(state, const CustomerApplyListPage()),
    ),
    GoRoute(
      path: '/customer-applies',
      pageBuilder: (context, state) =>
          _fadePage(state, const CustomerApplyListPage()),
    ),
    GoRoute(
      path: '/customer-change/list',
      pageBuilder: (context, state) =>
          _fadePage(state, const CustomerChangeListPage()),
    ),
    GoRoute(
      path: '/customer-change/:customerCode',
      pageBuilder: (context, state) => _fadePage(
        state,
        CustomerChangePage(
          customerCode: state.pathParameters['customerCode'] ?? '',
          initialCustomerName: state.uri.queryParameters['customerName'],
          locationGateway: NativeVisitLocationGateway.instance,
        ),
      ),
    ),
    // 拜访计划、单次定位签到、离店结果和真实记录。
    GoRoute(
      path: '/visit/plan',
      pageBuilder: (context, state) => _fadePage(
        state,
        VisitPlanPage(initialPlanId: state.uri.queryParameters['planId']),
      ),
    ),
    GoRoute(
      path: '/visit/plan/add',
      pageBuilder: (context, state) => _fadePage(
        state,
        VisitPlanEditPage(initialDate: state.uri.queryParameters['date']),
      ),
    ),
    GoRoute(
      path: '/visit/checkin',
      pageBuilder: (context, state) => _fadePage(
        state,
        VisitCheckinPage(
          customerCode: state.uri.queryParameters['customerCode'] ?? '',
          customerName: state.uri.queryParameters['customerName'] ?? '',
          locationGateway: NativeVisitLocationGateway.instance,
        ),
      ),
    ),
    GoRoute(
      path: '/visit/result',
      pageBuilder: (context, state) => _fadePage(
        state,
        VisitResultPage(
          recordId: state.uri.queryParameters['recordId'] ?? '',
          customerCode: state.uri.queryParameters['customerCode'],
          customerName: state.uri.queryParameters['customerName'],
          locationGateway: NativeVisitLocationGateway.instance,
        ),
      ),
    ),
    GoRoute(
      path: '/visit/records',
      pageBuilder: (context, state) =>
          _fadePage(state, const VisitRecordsPage()),
    ),
    GoRoute(
      path: '/visit/record/:recordId',
      pageBuilder: (context, state) => _fadePage(
        state,
        VisitRecordDetailPage(
          recordId: Uri.decodeComponent(state.pathParameters['recordId'] ?? ''),
        ),
      ),
    ),
    // 消息与白名单业务深链。
    GoRoute(
      path: '/messages',
      pageBuilder: (context, state) => _fadePage(state, const MessagesPage()),
    ),
    GoRoute(
      path: '/message-settings',
      pageBuilder: (context, state) =>
          _fadePage(state, const MessageSettingsPage()),
    ),
    GoRoute(
      path: '/message/:messageId',
      pageBuilder: (context, state) => _fadePage(
        state,
        MessageDetailPage(
          messageId: state.pathParameters['messageId'] ?? '',
          onNavigate: (destination) {
            final path = destination.routePath;
            if (path != null && path.isNotEmpty) context.push(path);
          },
        ),
      ),
    ),
    // 个人中心二级页。
    GoRoute(
      path: '/profile',
      pageBuilder: (context, state) => _fadePage(state, const ProfilePage()),
    ),
    GoRoute(
      path: '/profile/change-password',
      pageBuilder: (context, state) =>
          _fadePage(state, const ChangePasswordPage()),
    ),
    GoRoute(
      path: '/accounts',
      pageBuilder: (context, state) => _fadePage(state, const AccountsPage()),
    ),
    GoRoute(
      path: '/help',
      pageBuilder: (context, state) => _fadePage(state, const HelpPage()),
    ),
    GoRoute(
      path: '/about',
      pageBuilder: (context, state) => _fadePage(state, const AboutPage()),
    ),
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) =>
          AppShell(navigationShell: navigationShell),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/home',
              pageBuilder: (context, state) =>
                  _NoTransitionPage(child: HomePage()),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/customers',
              pageBuilder: (context, state) =>
                  _NoTransitionPage(child: CustomersPage()),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/order',
              pageBuilder: (context, state) =>
                  _NoTransitionPage(child: OrderPage()),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/performance',
              pageBuilder: (context, state) =>
                  _NoTransitionPage(child: PerformancePage()),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/mine',
              pageBuilder: (context, state) =>
                  _NoTransitionPage(child: MinePage()),
            ),
          ],
        ),
      ],
    ),
  ],
);

CustomTransitionPage<void> _fadePage(GoRouterState state, Widget child) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    transitionDuration: const Duration(milliseconds: 220),
    transitionsBuilder: (_, animation, __, child) =>
        FadeTransition(opacity: animation, child: child),
    child: child,
  );
}

class _MissingReceiptDraftPage extends StatelessWidget {
  const _MissingReceiptDraftPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('收款登记')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('没有可恢复的收款草稿\n请重新选择未收应收', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go('/home'),
              child: const Text('返回工作台'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoTransitionPage extends CustomTransitionPage<void> {
  _NoTransitionPage({required super.child})
    : super(
        transitionDuration: Duration.zero,
        transitionsBuilder: (_, __, ___, child) => child,
      );
}
