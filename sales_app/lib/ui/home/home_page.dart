import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/customer.dart';
import '../../models/dashboard.dart';
import '../../models/order.dart';
import '../../models/visit_plan.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/message_service.dart';
import '../../services/order_service.dart';
import '../../services/visit_plan_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';

/// 工作台（原型 03 工作台）。
///
/// 工作台并行读取真实聚合、最近订单、今日计划和未读数（方案 §5.2）。
/// 任一区块失败只展示该区块的真实错误/重试，不填原型假数据，也不让
/// 非核心角标或列表失败掩盖整个工作台。快捷操作均进入已建真实业务路由。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _loading = true;
  String? _error;
  HomeDashboard? _dashboard;
  List<OrderListItem> _recentOrders = const [];
  List<VisitPlanItem> _todayVisits = const [];
  int _unreadCount = 0;
  String? _recentError;
  String? _visitError;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
      _recentError = null;
      _visitError = null;
    });
    await Future.wait([
      _fetchDashboard(),
      _fetchRecentOrders(),
      _fetchTodayVisits(),
      _fetchUnread(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _fetchDashboard() async {
    try {
      final data =
          await ApiService.instance.get('/sales/app/dashboard/today')
              as Map<String, dynamic>;
      if (!mounted) return;
      setState(() => _dashboard = HomeDashboard.fromJson(data));
    } catch (e) {
      if (mounted) setState(() => _error = ApiService.friendlyError(e));
    }
  }

  Future<void> _fetchRecentOrders() async {
    try {
      final page = await OrderService.instance.page(pageNo: 1, pageSize: 3);
      if (mounted) setState(() => _recentOrders = page.records);
    } catch (e) {
      if (mounted) {
        setState(() => _recentError = ApiService.friendlyError(e));
      }
    }
  }

  Future<void> _fetchTodayVisits() async {
    try {
      final plans = await VisitPlanService.instance.list();
      if (mounted) {
        setState(
          () => _todayVisits = plans.days.isEmpty
              ? const []
              : plans.days.first.items,
        );
      }
    } catch (e) {
      if (mounted) setState(() => _visitError = ApiService.friendlyError(e));
    }
  }

  Future<void> _fetchUnread() async {
    try {
      final count = await MessageService.instance.unreadCount();
      if (mounted) setState(() => _unreadCount = count);
    } catch (_) {
      // 角标失败不伪造未读数，也不阻断工作台其他真实数据。
    }
  }

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 12) return '早上好';
    if (h < 18) return '下午好';
    return '晚上好';
  }

  @override
  Widget build(BuildContext context) {
    final user = AuthService.instance.current;
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: _fetch,
          color: SalesColors.brand,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 26),
            children: [
              _HomeHeader(
                greeting: user == null
                    ? '您好'
                    : '$_greeting，${user.displayName}',
                regionLine: _dateLine(user?.regionName),
                unreadCount: _unreadCount,
                onMessages: () async {
                  await context.push('/messages');
                  await _fetchUnread();
                },
                onWarehouse: () => context.go('/warehouse'),
              ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 80),
                  child: AppLoadingView(),
                )
              else if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: AppErrorView(message: _error!, onRetry: _fetch),
                )
              else ...[
                _buildSalesCard(),
                const AppSectionTitle('今日待办'),
                _buildTodoGrid(),
                const AppSectionTitle('快捷操作'),
                _buildQuickActions(),
                const AppSectionTitle('今日拜访'),
                _buildTodayVisits(),
                const AppSectionTitle('最近单据'),
                _buildRecentOrders(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openReceipt() async {
    final customer = await context.push<CustomerListItem>('/receipt/customer');
    if (!mounted || customer == null) return;
    await context.push(
      '/receivables/${Uri.encodeComponent(customer.customerCode)}',
      extra: customer.customerName,
    );
  }

  Future<void> _openPlan() async {
    await context.push('/visit/plan');
    if (mounted) {
      await Future.wait([_fetchDashboard(), _fetchTodayVisits()]);
    }
  }

  Future<void> _openHandover() async {
    await context.push('/handover');
    if (mounted) await _fetchDashboard();
  }

  Future<void> _openTodayVisit(VisitPlanItem item) async {
    final customerQuery =
        'customerCode=${Uri.encodeComponent(item.customerCode)}'
        '&customerName=${Uri.encodeComponent(item.customerName)}';
    if (item.pending) {
      await context.push('/visit/checkin?$customerQuery');
    } else if (item.visiting && item.recordId.isNotEmpty) {
      await context.push(
        '/visit/result?recordId=${Uri.encodeComponent(item.recordId)}'
        '&$customerQuery',
      );
    } else if (item.completed && item.recordId.isNotEmpty) {
      await context.push('/visit/record/${Uri.encodeComponent(item.recordId)}');
    } else {
      return;
    }
    if (mounted) {
      await Future.wait([_fetchDashboard(), _fetchTodayVisits()]);
    }
  }

  Widget? _visitAction(VisitPlanItem item) {
    final label = item.pending
        ? '签到'
        : item.visiting && item.recordId.isNotEmpty
        ? '离店'
        : item.completed && item.recordId.isNotEmpty
        ? '详情'
        : null;
    if (label == null) return null;
    return SizedBox(
      height: 30,
      child: TextButton(
        key: Key('home-visit-action-${item.itemId}'),
        onPressed: () => _openTodayVisit(item),
        style: TextButton.styleFrom(
          minimumSize: const Size(52, 30),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: item.pending
              ? SalesColors.brand
              : SalesColors.brandSoft,
          foregroundColor: item.pending ? Colors.white : SalesColors.brand,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
        child: Text(label),
      ),
    );
  }

  Widget _buildTodayVisits() {
    if (_visitError != null) {
      return AppCard.p12(
        child: AppErrorView(message: _visitError!, onRetry: _fetchTodayVisits),
      );
    }
    if (_todayVisits.isEmpty) {
      return AppCard.p12(
        onTap: _openPlan,
        child: const AppEmptyView(
          '今日暂无拜访计划，点击安排',
          icon: Icons.event_note_outlined,
        ),
      );
    }
    final visibleCount = _todayVisits.length < 3 ? _todayVisits.length : 3;
    return AppCard.p12(
      onTap: _openPlan,
      child: Column(
        children: [
          for (var i = 0; i < visibleCount; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == visibleCount - 1 ? 0 : 9),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _todayVisits[i].customerName,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t3,
                    ),
                  ),
                  Text(
                    _todayVisits[i].completed
                        ? '已完成'
                        : _todayVisits[i].visiting
                        ? '拜访中'
                        : '待拜访',
                    style: SalesText.t4,
                  ),
                  if (_visitAction(_todayVisits[i]) case final action?) ...[
                    const SizedBox(width: 8),
                    action,
                  ],
                ],
              ),
            ),
          if (_todayVisits.length > 3)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '等 ${_todayVisits.length} 家，查看全部',
                style: SalesText.t4,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildRecentOrders() {
    if (_recentError != null) {
      return AppCard.p12(
        child: AppErrorView(
          message: _recentError!,
          onRetry: _fetchRecentOrders,
        ),
      );
    }
    if (_recentOrders.isEmpty) {
      return const AppCard.p12(
        child: AppEmptyView('暂无最近单据', icon: Icons.receipt_long_outlined),
      );
    }
    // p12 的 padding 是固定常量，要零内边距须走基础构造器显式传值
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < _recentOrders.length; i++)
            InkWell(
              key: Key('home-recent-order-${_recentOrders[i].orderNo}'),
              onTap: () => context.push(
                '/orders/${Uri.encodeComponent(_recentOrders[i].orderNo)}',
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _recentOrders[i].customerName,
                            style: SalesText.t3,
                          ),
                          Text(
                            '${_recentOrders[i].orderNo} · ${_recentOrders[i].progressText}',
                            style: SalesText.t4,
                          ),
                        ],
                      ),
                    ),
                    Text(
                      _recentOrders[i].amount == null
                          ? '—'
                          : _money(_recentOrders[i].amount),
                      style: SalesText.t3,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 「周五 10月30日 · 城东片区」：日期取设备时间，片区取登录账号真实字段。
  String _dateLine(String? regionName) {
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final now = DateTime.now();
    final date = '${weekdays[now.weekday - 1]} ${now.month}月${now.day}日';
    if (regionName == null || regionName.isEmpty) return date;
    return '$date · $regionName';
  }

  // ============ 蓝色数据卡 ============

  Widget _buildSalesCard() {
    final d = _dashboard;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: SalesTheme.blueCardGradient,
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        boxShadow: [
          BoxShadow(
            color: SalesColors.brandDark.withValues(alpha: 0.55),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '本月净销售额',
            style: TextStyle(fontSize: 11.5, color: Color(0x9EFFFFFF)),
          ),
          const SizedBox(height: 6),
          Text(
            _money(d?.netSales),
            style: const TextStyle(
              fontSize: 31,
              fontWeight: FontWeight.w700,
              letterSpacing: -1.1,
              height: 1.08,
              color: Colors.white,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _statItem('订单额', _money(d?.orderAmount)),
              _statItem('回款', _money(d?.receiptAmount)),
              _statItem('应收余额', _money(d?.arBalance)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statItem(String label, String value) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, color: Color(0x9EFFFFFF)),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Colors.white,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ),
  );

  // ============ 今日待办 ============

  Widget _buildTodoGrid() {
    final d = _dashboard;
    String? visitDetail;
    if (d != null && d.visitTotal != null) {
      visitDetail = '共${d.visitTotal}家计划';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          _todoTile(
            label: '待拜访',
            value: d == null || d.pendingVisit == null
                ? '—'
                : (d.visitTotal == null
                      ? '${d.pendingVisit}'
                      : '${d.pendingVisit}/${d.visitTotal}'),
            detail: visitDetail,
            onTap: _openPlan,
          ),
          const SizedBox(width: 8),
          _todoTile(
            label: '待处理单',
            value: d?.pendingOrderCount?.toString() ?? '—',
            onTap: () => context.push('/orders'),
          ),
          const SizedBox(width: 8),
          _todoTile(
            label: '待回款客',
            value: d?.pendingArCustomer?.toString() ?? '—',
            onTap: () => context.go('/customers'),
          ),
          const SizedBox(width: 8),
          _todoTile(
            label: '待交账',
            value: d?.pendingHandoverAmount == null
                ? '—'
                : _money(d!.pendingHandoverAmount),
            highlight: d?.pendingHandoverAmount != null,
            onTap: _openHandover,
          ),
        ],
      ),
    );
  }

  Widget _todoTile({
    required String label,
    required String value,
    String? detail,
    bool highlight = false,
    VoidCallback? onTap,
  }) {
    return Expanded(
      child: AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
        margin: EdgeInsets.zero,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.4,
                color: highlight ? SalesColors.amber : SalesColors.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 4),
            Text(label, style: SalesText.t4),
            if (detail != null) Text(detail, style: SalesText.t4),
          ],
        ),
      ),
    );
  }

  // ============ 快捷操作 ============

  Widget _buildQuickActions() {
    return AppCard.p12(
      child: Column(
        children: [
          Row(
            children: [
              _quick(
                '快速开单',
                icon: Icons.add,
                bg: SalesColors.greenSoft,
                fg: SalesColors.green,
                onTap: () => context.go('/order'),
              ),
              _quick(
                '收款',
                icon: Icons.payments_outlined,
                bg: SalesColors.amberSoft,
                fg: SalesColors.amber,
                onTap: _openReceipt,
              ),
              _quick(
                '交账',
                icon: Icons.account_balance_wallet_outlined,
                bg: SalesColors.violetSoft,
                fg: SalesColors.violet,
                onTap: _openHandover,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _quick(
                '退货',
                icon: Icons.undo,
                bg: SalesColors.redSoft,
                fg: SalesColors.red,
                onTap: () => context.push('/returns'),
              ),
              _quick(
                '拜访计划',
                icon: Icons.calendar_month_outlined,
                bg: Color(0xFFEDF3FF),
                fg: Color(0xFF4A5BD6),
                onTap: _openPlan,
              ),
              _quick(
                '拓店',
                icon: Icons.person_add_alt_1_outlined,
                bg: Color(0xFFFFF4E8),
                fg: Color(0xFFC46A16),
                onTap: () => context.push('/customer-apply'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _quick(
    String label, {
    required IconData icon,
    required Color bg,
    required Color fg,
    VoidCallback? onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Column(
          children: [
            // 原型 .q-ico：44×44、14px 圆角、浅色底 + 语义色图标
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, size: 21, color: fg),
            ),
            const SizedBox(height: 7),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: SalesColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ 工具 ============

  /// 金额展示：¥ + 千分位 + 两位小数；null 返回「—」。
  static String _money(num? v) {
    if (v == null) return '—';
    final s = v.toStringAsFixed(2);
    final parts = s.split('.');
    final intPart = parts[0];
    final buf = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
      buf.write(intPart[i]);
    }
    return '¥$buf.${parts[1]}';
  }
}

/// 工作台头部（原型 .home-head）：问候 + 铃铛 + 当前仓胶囊。
class _HomeHeader extends StatelessWidget {
  final String greeting;
  final String regionLine;
  final int unreadCount;
  final VoidCallback onMessages;
  final VoidCallback onWarehouse;

  const _HomeHeader({
    required this.greeting,
    required this.regionLine,
    required this.unreadCount,
    required this.onMessages,
    required this.onWarehouse,
  });

  @override
  Widget build(BuildContext context) {
    final warehouse = AuthService.instance.warehouseName;
    return Container(
      color: SalesColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(regionLine, style: SalesText.t4),
                    const SizedBox(height: 4),
                    Text(
                      greeting,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.4,
                        color: SalesColors.ink,
                      ),
                    ),
                  ],
                ),
              ),
              // 原型 .bell：34px 圆 + 右上红点
              InkWell(
                key: const Key('home-messages'),
                onTap: onMessages,
                borderRadius: BorderRadius.circular(17),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: const BoxDecoration(
                        color: SalesColors.icoActive,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.notifications_none,
                        size: 18,
                        color: SalesColors.ink,
                      ),
                    ),
                    if (unreadCount > 0)
                      Positioned(
                        top: -2,
                        right: -2,
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            color: SalesColors.red,
                            shape: BoxShape.circle,
                            border: Border.fromBorderSide(
                              BorderSide(color: Colors.white, width: 1.5),
                            ),
                          ),
                          child: SizedBox(
                            width: unreadCount > 9 ? 16 : 10,
                            height: 10,
                            child: Center(
                              child: unreadCount > 9
                                  ? const Text(
                                      '9+',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 7,
                                        height: 1,
                                      ),
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // 原型 .pill-wh：当前仓胶囊
          InkWell(
            key: const Key('home-switch-warehouse'),
            onTap: onWarehouse,
            borderRadius: BorderRadius.circular(14),
            child: Container(
              height: 27,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F4F9),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.home_outlined,
                    size: 12,
                    color: SalesColors.ink2,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    warehouse.isEmpty ? '未选择仓库' : warehouse,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: SalesColors.ink2,
                    ),
                  ),
                  if (warehouse.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.expand_more,
                      size: 13,
                      color: SalesColors.ink3,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
