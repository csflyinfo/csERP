import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/auth_models.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_toast.dart';

/// 两步登录的选仓页（原型 02 选择仓库 / 30 切换仓库）。
///
/// 两种进入模式：
/// - 登录第二步：用户名来自 AuthService.pendingUsername（登录首步缓存），
///   底部按钮「进入工作台」带 warehouseId 二次提交登录；
/// - 已登录切换仓库：需重新输入密码确认（换仓需重新签发 JWT，
///   不落盘密码），成功后明确回到工作台，避免整栈进入时 pop 空栈。
class WarehousePage extends StatefulWidget {
  const WarehousePage({super.key});

  @override
  State<WarehousePage> createState() => _WarehousePageState();
}

class _WarehousePageState extends State<WarehousePage> {
  final _passwordCtrl = TextEditingController();
  String? _selectedId;
  bool _busy = false;

  bool get _switchMode => AuthService.instance.isLoggedIn;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final auth = AuthService.instance;
    final warehouses = auth.availableWarehouses;
    if (warehouses.isEmpty) {
      toast(context, '暂无可用仓库，请联系管理员', error: true);
      return;
    }
    final selected =
        _selectedId ??
        (warehouses.length == 1 ? warehouses.first.warehouseId : null);
    if (selected == null) {
      toast(context, '请选择登录仓库', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      if (_switchMode) {
        final password = _passwordCtrl.text;
        if (password.isEmpty) {
          toast(context, '请输入密码确认切换', error: true);
          setState(() => _busy = false);
          return;
        }
        await auth.switchWarehouse(selected, password);
        if (mounted) {
          toast(context, '已切换到 ${auth.warehouseName}');
          context.go('/home');
        }
      } else {
        final pendingUser = auth.pendingUsername;
        if (pendingUser == null) {
          toast(context, '登录凭据已失效，请重新登录', error: true);
          return;
        }
        // 二次提交：带 warehouseId 签发；成功后刷新登录态并进工作台
        await auth.login(
          pendingUser,
          auth.pendingPassword ?? '',
          warehouseId: selected,
        );
        if (!mounted) return;
        toast(context, '已登录 ${auth.warehouseName}');
        context.go('/home');
      }
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = AuthService.instance;
    final warehouses = auth.availableWarehouses;
    final profileLine = _switchMode
        ? auth.current!.profileLine
        : auth.pendingUsername ?? '';

    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            AppNavBar(
              title: _switchMode ? '切换仓库' : '选择登录仓库',
              onBack: () =>
                  _switchMode ? context.go('/mine') : context.go('/login'),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _switchMode
                                ? auth.current!.profileLine
                                : profileLine,
                            style: SalesText.t3,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        AppBadge.blue('${warehouses.length} 个可用'),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '你名下有多个仓库权限。开单与退货将使用所选仓库的库存，随时可在「我的」切换。',
                      style: SalesText.t4,
                    ),
                    if (_switchMode) ...[
                      const SizedBox(height: 16),
                      const Text('为确认身份，请输入登录密码', style: SalesText.label),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _passwordCtrl,
                        obscureText: true,
                        style: const TextStyle(
                          fontSize: 15,
                          color: SalesColors.ink,
                        ),
                        decoration: const InputDecoration(
                          hintText: '请输入密码',
                          hintStyle: TextStyle(
                            fontSize: 15,
                            color: SalesColors.placeholder,
                          ),
                        ),
                      ),
                    ],
                    // 仓库卡片
                    ...warehouses.map(
                      (w) => _WarehouseCard(
                        option: w,
                        selected: w.warehouseId == _selectedId,
                        current:
                            _switchMode &&
                            w.warehouseId == auth.current?.warehouseId,
                        onTap: () =>
                            setState(() => _selectedId = w.warehouseId),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _switchMode
                          ? '开单与退货的仓库固定取登录仓，APP 不会把仓库作为参数提交，从根上避免越仓操作。'
                          : '登录后如需切换仓库，将重新校验权限与库存，不影响已提交单据。',
                      style: SalesText.t4.copyWith(height: 1.65),
                    ),
                  ],
                ),
              ),
            ),
            // 底部操作条（原型 .actionbar）
            Container(
              decoration: const BoxDecoration(
                color: Color(0xF7FFFFFF),
                border: Border(top: BorderSide(color: SalesColors.line)),
              ),
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
              child: AppButton(
                _switchMode ? '确认切换' : '进入工作台',
                block: true,
                busy: _busy,
                onPressed: _confirm,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 仓库卡片（原型选仓卡）：左侧圆形单选 + 名称/主仓徽标 + 编码行。
class _WarehouseCard extends StatelessWidget {
  final WarehouseOption option;
  final bool selected;
  final bool current;
  final VoidCallback onTap;

  const _WarehouseCard({
    required this.option,
    required this.selected,
    required this.current,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final subLines = <String>[
      if (option.warehouseCode.isNotEmpty) option.warehouseCode,
      if (current) '当前登录仓',
    ];
    return AppCard.p12(
      highlight: selected,
      onTap: onTap,
      child: Row(
        children: [
          // 原型 .radio：20px 圆，选中品牌蓝粗圈
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? SalesColors.brand : SalesColors.radioBorder,
                width: selected ? 5.5 : 1.5,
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
                        option.warehouseName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SalesText.t1,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (option.isPrimary == true)
                      const AppBadge.blue('主仓')
                    else if (option.isPrimary == false)
                      const AppBadge.gray('次仓'),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subLines.isEmpty ? ' ' : subLines.join(' · '),
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
