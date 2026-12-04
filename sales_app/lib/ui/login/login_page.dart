import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../config/app_config.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/biometric_auth_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_toast.dart';

/// 登录页（原型 01 登录）。
///
/// 工号/手机号 + 密码，可记住工号（只存工号不存密码）。两步选仓：
/// 单仓账号直接签发进入工作台；多仓账号跳 /warehouse 选仓页二次确认。
class LoginPage extends StatefulWidget {
  final BiometricAuthService? biometricService;

  const LoginPage({super.key, this.biometricService});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _remember = true;
  bool _busy = false;
  late final BiometricAuthService _biometric =
      widget.biometricService ?? BiometricAuthService.instance;
  bool _showBiometric = false;
  bool _biometricAvailable = false;
  bool _biometricBusy = false;
  String _biometricReason = '';

  @override
  void initState() {
    super.initState();
    _loadRememberedUsername();
    _prepareBiometric();
  }

  Future<void> _prepareBiometric() async {
    final saved = await AuthService.instance.hasBiometricLogin();
    if (!saved) return;
    final status = await _biometric.status();
    if (!mounted) return;
    setState(() {
      _showBiometric = true;
      _biometricAvailable = status.available;
      _biometricReason = status.reason;
    });
  }

  Future<void> _biometricLogin() async {
    if (_biometricBusy) return;
    setState(() => _biometricBusy = true);
    try {
      final authenticated = await _biometric.authenticate();
      if (!mounted) return;
      if (!authenticated) {
        toast(context, '已取消指纹验证');
        return;
      }
      final restored = await AuthService.instance.restore(
        biometricAuthenticated: true,
      );
      if (mounted && !restored) {
        setState(() => _showBiometric = false);
        toast(context, '本机会话已失效，请使用密码登录', error: true);
      }
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _biometricBusy = false);
    }
  }

  Future<void> _loadRememberedUsername() async {
    final saved = await AuthService.instance.loadRememberedUsername();
    if (!mounted || saved.isEmpty) return;
    setState(() {
      _usernameCtrl.text = saved;
      _remember = true;
    });
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _usernameCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (username.isEmpty) {
      toast(context, '请输入工号/手机号', error: true);
      return;
    }
    if (password.isEmpty) {
      toast(context, '请输入密码', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final outcome = await AuthService.instance.login(username, password);
      if (!mounted) return;
      if (outcome.needWarehouse) {
        // 两步选仓第二步：/warehouse 页从 pending 凭据取用户名
        context.go('/warehouse');
        return;
      }
      // 签发成功：记住工号按勾选状态落盘；路由经 refreshListenable 自动进工作台
      if (_remember) {
        await AuthService.instance.rememberUsername(username);
      } else {
        await AuthService.instance.forgetRememberedUsername();
      }
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showForgotPassword() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('忘记密码'),
        content: const Text(
          '当前未开放业务员自助找回密码。请联系统管理员在'
          '「系统管理 → 用户管理」中重置密码，再使用新密码登录。\n\n'
          '请勿向他人透露密码或短信验证码。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _showLegal(String title) {
    final content = title == '使用协议'
        ? '管理通业务员端用于已授权员工的客户拜访、开单、收款登记、退货和交账。'
              '请使用本人账号并妥善保管密码，不得冒用他人身份或越权处理业务。\n\n'
              '订单、收款、交账等正式交易需要在线提交；本地草稿不代表业务已生效，'
              '最终结果以服务端返回的单据编号和状态为准。'
        : '为完成移动访销，本端会处理账号、员工编号、当前登录仓及业务单据信息。\n\n'
              '仅在主动签到、离店或维护客户坐标时申请单次定位，不进行全天候轨迹采集；'
              '照片仅在你主动拍摄或选择并提交时上传。工号和会话保存在本机，密码不会被持久化。\n\n'
              '业务数据会发送至你配置的企业服务器，用于权限校验和真实业务处理。';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(content)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _openServerAddress() {
    final ctrl = TextEditingController(text: AppConfig.apiBase);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('服务器地址'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: '例: 192.168.1.5:8080'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () async {
              await AppConfig.saveApiBaseOverride(ctrl.text.trim());
              ApiService.instance.applyBaseUrl();
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) toast(context, '已保存服务器地址');
            },
            child: const Text('保存'),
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
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 52),
              _buildBrand(),
              const SizedBox(height: 24),
              // 工号 / 手机号
              const Text('工号 / 手机号', style: SalesText.label),
              const SizedBox(height: 6),
              _buildField(
                controller: _usernameCtrl,
                hint: '请输入工号或手机号',
                keyboardType: TextInputType.text,
              ),
              const SizedBox(height: 16),
              const Text('密码', style: SalesText.label),
              const SizedBox(height: 6),
              _buildField(
                controller: _passwordCtrl,
                hint: '请输入密码',
                obscure: true,
                onSubmitted: (_) => _busy ? null : _submit(),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  // 记住工号
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _remember = !_remember),
                    child: Row(
                      children: [
                        _RememberCheck(checked: _remember),
                        const SizedBox(width: 8),
                        const Text('记住工号', style: SalesText.t3),
                      ],
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const Key('login-forgot-password'),
                    onPressed: _showForgotPassword,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(64, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      '忘记密码',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: SalesColors.brand,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              AppButton('登 录', block: true, busy: _busy, onPressed: _submit),
              if (_showBiometric) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const Key('login-biometric'),
                  onPressed: _biometricAvailable && !_biometricBusy
                      ? _biometricLogin
                      : null,
                  icon: _biometricBusy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.fingerprint),
                  label: Text(
                    _biometricAvailable
                        ? '指纹登录'
                        : '指纹登录不可用${_biometricReason.isEmpty ? '' : '：$_biometricReason'}',
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('登录即代表同意', style: SalesText.t4),
                  _legalLink('《使用协议》'),
                  const Text('与', style: SalesText.t4),
                  _legalLink('《隐私政策》'),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                '${AppConfig.appVersion} · ${AppConfig.minAndroidHint}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.7,
                  color: SalesColors.ink3,
                ),
              ),
              if (AppConfig.showServerEntryInDebug) ...[
                const SizedBox(height: 20),
                TextButton(
                  onPressed: _openServerAddress,
                  child: const Text(
                    '服务器地址',
                    style: TextStyle(fontSize: 12.5, color: SalesColors.ink3),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _legalLink(String label) {
    final title = label.replaceAll('《', '').replaceAll('》', '');
    return InkWell(
      key: Key('login-legal-$title'),
      onTap: () => _showLegal(title),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Text(
          label,
          style: SalesText.t4.copyWith(color: SalesColors.brand),
        ),
      ),
    );
  }

  Widget _buildBrand() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      // 原型 .logo：54px 圆角 16 品牌渐变块
      Container(
        width: 54,
        height: 54,
        decoration: BoxDecoration(
          gradient: SalesTheme.brandGradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: SalesColors.brandDark.withValues(alpha: 0.55),
              blurRadius: 14,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: const Text(
          '管',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
      const SizedBox(height: 16),
      const Text(
        '管理通 · 业务员端',
        style: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.7,
          color: SalesColors.ink,
        ),
      ),
      const SizedBox(height: 6),
      const Text('签单、收款、对账，一部手机跑完全程', style: SalesText.t3),
    ],
  );

  Widget _buildField({
    required TextEditingController controller,
    required String hint,
    bool obscure = false,
    TextInputType? keyboardType,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      onSubmitted: onSubmitted,
      style: const TextStyle(fontSize: 15, color: SalesColors.ink),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(
          fontSize: 15,
          color: SalesColors.placeholder,
        ),
      ),
    );
  }
}

/// 原型 .cb 勾选框：20×20、6px 圆角、选中品牌蓝底白勾。
class _RememberCheck extends StatelessWidget {
  final bool checked;
  const _RememberCheck({required this.checked});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        color: checked ? SalesColors.brand : SalesColors.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: checked ? SalesColors.brand : SalesColors.radioBorder,
          width: 1.5,
        ),
      ),
      child: checked
          ? const Icon(Icons.check, size: 13, color: Colors.white)
          : null,
    );
  }
}
