import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../services/api_service.dart';
import '../../services/profile_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';

/// 修改密码（原型 30 账号安全 → 修改密码）。
///
/// 真实接口 `/sales/app/profile/change-password`：旧密码校验、强度校验（8–50 位，
/// 至少含大小写字母/数字/特殊符号中 3 类）、近 3 次历史防重用、审计全部在
/// 服务端完成（复用后台 PasswordService，不复制算法）。
///
/// 安全约定：
/// - 密码只存在于本次请求体内，绝不本地持久化（不写任何 key/缓存/日志）；
/// - 校验失败的错误只展示服务端返回的中文文案（[ApiService.friendlyError]）；
/// - 成功后清空三个敏感输入框，弹「修改成功」并返回；按 AuthService 现状不
///   强制登出（后端已同步清 must_change_pwd，现有会话令牌继续有效）。
class ChangePasswordPage extends StatefulWidget {
  final ProfileService? service;

  const ChangePasswordPage({super.key, this.service});

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage> {
  late final ProfileService _service =
      widget.service ?? ProfileService.instance;

  final _oldCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();

  bool _obscureOld = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    // 敏感输入随页面销毁立即释放
    _oldCtrl.dispose();
    _newCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  /// 客户端预校验（服务端还会复核强度与历史）。
  String? _validate() {
    final oldPwd = _oldCtrl.text;
    final newPwd = _newCtrl.text;
    final confirm = _confirmCtrl.text;
    if (oldPwd.isEmpty) return '原密码不能为空';
    if (newPwd.isEmpty) return '新密码不能为空';
    if (newPwd.length < 8 || newPwd.length > 50) {
      return '新密码长度需在 8–50 位之间';
    }
    final kinds = [
      RegExp(r'[a-z]'),
      RegExp(r'[A-Z]'),
      RegExp(r'[0-9]'),
      RegExp(r'[^A-Za-z0-9]'),
    ].where((r) => r.hasMatch(newPwd)).length;
    if (kinds < 3) {
      return '新密码需包含大小写字母、数字、特殊符号中的至少 3 类';
    }
    if (newPwd == oldPwd) return '新密码不能与原密码相同';
    if (confirm != newPwd) return '两次输入的新密码不一致';
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    final problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _service.changePassword(
        oldPassword: _oldCtrl.text,
        newPassword: _newCtrl.text,
      );
      if (!mounted) return;
      // 成功后立即清空敏感输入，绝不留存
      _oldCtrl.clear();
      _newCtrl.clear();
      _confirmCtrl.clear();
      setState(() => _busy = false);
      _showSuccess();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = ApiService.friendlyError(e);
      });
    }
  }

  void _showSuccess() {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('修改成功'),
        content: const Text('密码已修改成功，请妥善保管新密码。'),
        actions: [
          TextButton(
            key: const Key('change-password-done'),
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pop(context);
            },
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: '修改密码',
              onBack: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go('/profile');
                }
              },
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
                children: [
                  AppCard(
                    margin: EdgeInsets.zero,
                    child: Column(
                      children: [
                        _field(
                          controller: _oldCtrl,
                          label: '原密码',
                          obscure: _obscureOld,
                          onToggle: () =>
                              setState(() => _obscureOld = !_obscureOld),
                        ),
                        _field(
                          controller: _newCtrl,
                          label: '新密码',
                          obscure: _obscureNew,
                          onToggle: () =>
                              setState(() => _obscureNew = !_obscureNew),
                        ),
                        _field(
                          controller: _confirmCtrl,
                          label: '确认新密码',
                          obscure: _obscureConfirm,
                          onToggle: () => setState(
                            () => _obscureConfirm = !_obscureConfirm,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '密码需 8–50 位，且至少包含字母大小写、数字、特殊符号中的 3 类；'
                    '不能与原密码相同，也不能是最近 3 次使用过的密码。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: SalesColors.ink3,
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: SalesColors.redSoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          height: 1.5,
                          color: SalesColors.red,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  AppButton(
                    '确认修改',
                    key: const Key('change-password-submit'),
                    block: true,
                    busy: _busy,
                    onPressed: _submit,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required bool obscure,
    required VoidCallback onToggle,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 6),
            child: Text(label, style: SalesText.label),
          ),
          TextField(
            controller: controller,
            obscureText: obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              hintText: '请输入$label',
              suffixIcon: IconButton(
                onPressed: onToggle,
                icon: Icon(
                  obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 19,
                  color: SalesColors.ink3,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
