import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../theme/sales_theme.dart';
import '../../services/auth_service.dart';

/// 底部五 Tab 壳（原型 .tabbar）：78px 高、白底 96% + 顶部 1px 分割线，
/// 中央「开单」为 42×42 品牌渐变按钮（原型 .mid-btn），选中项品牌蓝。
class AppShell extends StatelessWidget {
  final StatefulNavigationShell navigationShell;

  const AppShell({super.key, required this.navigationShell});

  void _onTap(BuildContext context, int index) {
    navigationShell.goBranch(
      index,
      // 重复点击当前 Tab 回到该 Tab 根路径
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: navigationShell,
      bottomNavigationBar: _TabBar(
        key: const Key('sales-tabbar'),
        currentIndex: navigationShell.currentIndex,
        onTap: (i) => _onTap(context, i),
      ),
    );
  }
}

class _TabBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;

  const _TabBar({super.key, required this.currentIndex, required this.onTap});

  static const _tabs =
      <({String label, bool mid, IconData? icon, IconData? iconOn})>[
        (
          label: '工作台',
          mid: false,
          icon: Icons.home_outlined,
          iconOn: Icons.home,
        ),
        (
          label: '客户',
          mid: false,
          icon: Icons.people_alt_outlined,
          iconOn: Icons.people_alt,
        ),
        (label: '开单', mid: true, icon: null, iconOn: null),
        (
          label: '业绩',
          mid: false,
          icon: Icons.bar_chart_outlined,
          iconOn: Icons.bar_chart,
        ),
        (
          label: '我的',
          mid: false,
          icon: Icons.person_outline,
          iconOn: Icons.person,
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    return Container(
      height: SalesTheme.tabBarHeight + bottomInset,
      decoration: const BoxDecoration(
        color: Color(0xF5FFFFFF),
        border: Border(top: BorderSide(color: SalesColors.line)),
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Row(
          children: [
            for (var i = 0; i < _tabs.length; i++)
              Expanded(child: _buildTab(context, i)),
          ],
        ),
      ),
    );
  }

  Widget _buildTab(BuildContext context, int index) {
    final tab = _tabs[index];
    final selected = index == currentIndex;
    final mid = tab.mid == true;

    if (mid) {
      return InkWell(
        onTap: () => onTap(index),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // 原型 .mid-btn：42×42、15px 圆角、品牌渐变 + 投影
            Container(
              width: SalesTheme.centerButtonSize,
              height: SalesTheme.centerButtonSize,
              decoration: BoxDecoration(
                gradient: SalesTheme.brandGradient,
                borderRadius: BorderRadius.circular(15),
                boxShadow: [
                  BoxShadow(
                    color: SalesColors.brand.withValues(alpha: 0.55),
                    blurRadius: 16,
                    offset: const Offset(0, 7),
                  ),
                ],
              ),
              child: const Icon(Icons.add, size: 22, color: Colors.white),
            ),
            const SizedBox(height: 3),
            Text(
              tab.label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? SalesColors.brand : SalesColors.ink3,
              ),
            ),
          ],
        ),
      );
    }

    final icon = tab.icon!;
    final iconOn = tab.iconOn!;
    return InkWell(
      onTap: () => onTap(index),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            selected ? iconOn : icon,
            size: 21,
            color: selected ? SalesColors.brand : SalesColors.ink3,
          ),
          const SizedBox(height: 3),
          Text(
            tab.label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? SalesColors.brand : SalesColors.ink3,
            ),
          ),
        ],
      ),
    );
  }
}

/// 退出登录确认（原型「我的」页底部红字按钮）。
Future<void> confirmLogout(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('退出登录'),
      content: const Text('确定要退出当前账号吗？'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('退出', style: TextStyle(color: SalesColors.red)),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  await AuthService.instance.logout();
  // 路由经 refreshListenable 自动回登录页
}
