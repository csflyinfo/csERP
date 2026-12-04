import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../config/app_config.dart';
import '../../services/auth_service.dart';
import '../../services/handover_service.dart';
import '../../services/order_service.dart';
import '../../services/receipt_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../shell/app_shell.dart';

/// 我的 Tab（原型 29 我的）。
///
/// 个人资料卡/当前登录仓为真实登录态数据；单据、收款、交账、退货、拜访入口
/// 全部接入真实页面路由（主线程在 app_router 注册后即通）：
///   /profile 个人资料 /accounts 我的收款账户 /message-settings 消息设置
///   /help 帮助与反馈 /about 关于 /visit/records 拜访记录
/// 「切换仓库」与「退出登录」沿用既有能力。
class MinePage extends StatefulWidget {
  final Future<List<int>> Function()? statsLoader;

  const MinePage({super.key, this.statsLoader});

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  List<int>? _stats;
  bool _statsFailed = false;

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    setState(() => _statsFailed = false);
    try {
      final values = await (widget.statsLoader ?? _loadRealStats)();
      if (!mounted) return;
      setState(() => _stats = values);
    } catch (_) {
      if (mounted) {
        setState(() {
          _stats = null;
          _statsFailed = true;
        });
      }
    }
  }

  static Future<List<int>> _loadRealStats() async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month);
    final to = DateTime(
      now.year,
      now.month + 1,
    ).subtract(const Duration(days: 1));
    String date(DateTime value) =>
        '${value.year.toString().padLeft(4, '0')}-'
        '${value.month.toString().padLeft(2, '0')}-'
        '${value.day.toString().padLeft(2, '0')}';
    return Future.wait<int>([
      OrderService.instance
          .page(
            pageNo: 1,
            pageSize: 1,
            filters: {'dateFrom': date(from), 'dateTo': date(to)},
          )
          .then((page) => page.total),
      ReceiptService.instance
          .page(pageNo: 1, pageSize: 1)
          .then((page) => page.total),
      HandoverService.instance
          .page(pageNo: 1, pageSize: 1)
          .then((page) => page.total),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final user = AuthService.instance.current;
    final name = user?.displayName ?? user?.username ?? '业务员';
    final initial = name.isEmpty ? '业' : name.characters.first;
    final roleName = user?.roleName ?? '';

    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 26),
          children: [
            const AppNavBar(title: '我的'),
            // 个人资料卡（原型头像 58×58 渐变圆角块 + 姓名/工号/片区/仓库）
            AppCard(
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              onTap: () => context.push('/profile'),
              child: Row(
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      gradient: SalesTheme.brandGradient,
                      borderRadius: BorderRadius.circular(19),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      initial,
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SalesText.lg,
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (roleName.isNotEmpty) AppBadge.blue(roleName),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(() {
                          final region = user?.regionName ?? '';
                          return '工号 ${user?.employeeCode ?? user?.username ?? '—'}'
                              '${region.isEmpty ? '' : ' · $region'}';
                        }(), style: SalesText.t4),
                        const SizedBox(height: 4),
                        Text(
                          '当前登录仓：${user?.warehouseName ?? '—'}',
                          style: SalesText.t4,
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: SalesColors.chevron,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  _statCard(context, 0, '本月单据', '/orders'),
                  const SizedBox(width: 8),
                  _statCard(context, 1, '收款单', '/receipts'),
                  const SizedBox(width: 8),
                  _statCard(context, 2, '交账单', '/handovers'),
                ],
              ),
            ),
            if (_statsFailed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: TextButton.icon(
                  key: const Key('mine-stats-retry'),
                  onPressed: _loadStats,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('统计加载失败，点击重试'),
                ),
              ),
            const AppSectionTitle('我的业务'),
            AppCard.p12(
              child: Column(
                children: [
                  _menuTile(
                    context,
                    icon: Icons.receipt_long_outlined,
                    label: '我的单据',
                    onTap: () => context.push('/orders'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.payments_outlined,
                    label: '收款记录',
                    onTap: () => context.push('/receipts'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.receipt_outlined,
                    label: '交账记录',
                    onTap: () => context.push('/handovers'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.edit_note_outlined,
                    label: '客户档案变更',
                    onTap: () => context.push('/customer-change/list'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.undo,
                    label: '退货记录',
                    onTap: () => context.push('/return/records'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.event_note_outlined,
                    label: '拜访记录',
                    onTap: () => context.push('/visit/records'),
                  ),
                ],
              ),
            ),
            const AppSectionTitle('账户与设置'),
            AppCard.p12(
              child: Column(
                children: [
                  _menuTile(
                    context,
                    icon: Icons.person_outline,
                    label: '个人资料',
                    onTap: () => context.push('/profile'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.account_balance_wallet_outlined,
                    label: '我的收款账户',
                    onTap: () => context.push('/accounts'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.store_outlined,
                    label: '切换仓库',
                    trailingText: AuthService.instance.warehouseName,
                    onTap: () => context.go('/warehouse'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.notifications_none_outlined,
                    label: '消息设置',
                    onTap: () => context.push('/message-settings'),
                  ),
                ],
              ),
            ),
            AppCard.p12(
              child: Column(
                children: [
                  _menuTile(
                    context,
                    icon: Icons.help_outline,
                    label: '帮助与反馈',
                    onTap: () => context.push('/help'),
                  ),
                  _menuTile(
                    context,
                    icon: Icons.info_outline,
                    label: '关于',
                    trailingText: AppConfig.appVersion,
                    onTap: () => context.push('/about'),
                  ),
                ],
              ),
            ),
            // 退出登录（原型红字线框按钮）
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: OutlinedButton(
                onPressed: () => confirmLogout(context),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  side: const BorderSide(color: Color(0xFFF3D4D6)),
                  foregroundColor: SalesColors.red,
                ),
                child: const Text(
                  '退出登录',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statCard(
    BuildContext context,
    int index,
    String label,
    String route,
  ) {
    return Expanded(
      child: AppCard(
        key: Key('mine-stat-$label'),
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
        onTap: () => context.push(route),
        child: Column(
          children: [
            Text(
              _stats?[index].toString() ?? '—',
              key: Key('mine-stat-value-$label'),
              style: SalesText.lg,
            ),
            const SizedBox(height: 4),
            Text(label, style: SalesText.t4),
          ],
        ),
      ),
    );
  }

  Widget _menuTile(
    BuildContext context, {
    required IconData icon,
    required String label,
    String? trailingText,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            Icon(icon, size: 19, color: SalesColors.ink2),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: SalesColors.ink,
                ),
              ),
            ),
            if (trailingText != null && trailingText.isNotEmpty)
              Text(trailingText, style: SalesText.t4),
            const Icon(
              Icons.chevron_right,
              size: 18,
              color: SalesColors.chevron,
            ),
          ],
        ),
      ),
    );
  }
}
