import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/profile.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/biometric_auth_service.dart';
import '../../services/profile_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 个人资料（原型 30）。
///
/// 全部只读真实字段，来自 `/sales/app/profile/detail`（SalesAppProfileService）：
/// 员工档案（工号/姓名/手机号/部门/职位/直属主管）+ 当前登录仓 + 角色码；
/// 无档案（离职/无档案）时仅展示登录身份，不伪造片区。直属主管在档案缺失或
/// 重名时后端给 null，页面显示「—」。
///
/// 「修改密码」进入 `/profile/change-password`（主线程注册）；「退出登录」
/// 在个人中心（我的 Tab）已有入口，本页不重复。
class ProfilePage extends StatefulWidget {
  final ProfileService? service;
  final BiometricAuthService? biometricService;

  const ProfilePage({super.key, this.service, this.biometricService});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  late final ProfileService _service =
      widget.service ?? ProfileService.instance;
  late final BiometricAuthService _biometric =
      widget.biometricService ?? BiometricAuthService.instance;

  SalesProfile? _profile;
  BiometricStatus _biometricStatus = const BiometricStatus(available: false);
  bool _biometricEnabled = false;
  bool _biometricBusy = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
    _loadBiometric();
  }

  Future<void> _loadBiometric() async {
    final enabled = await AuthService.instance.biometricEnabledForCurrentUser();
    final status = await _biometric.status();
    if (!mounted) return;
    setState(() {
      _biometricEnabled = enabled;
      _biometricStatus = status;
    });
  }

  Future<void> _setBiometric(bool enabled) async {
    if (_biometricBusy) return;
    setState(() => _biometricBusy = true);
    try {
      if (enabled) {
        final authenticated = await _biometric.authenticate(
          reason: '验证指纹以开启管理通指纹登录',
        );
        if (!authenticated) {
          if (mounted) toast(context, '未完成指纹验证，设置未变更');
          return;
        }
      }
      await AuthService.instance.setBiometricEnabled(enabled);
      if (!mounted) return;
      setState(() => _biometricEnabled = enabled);
      toast(context, enabled ? '指纹登录已开启' : '指纹登录已关闭');
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _biometricBusy = false);
    }
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await _service.detail();
      if (!mounted) return;
      setState(() {
        _profile = p;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ApiService.friendlyError(e);
        _loading = false;
      });
    }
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
              title: '个人资料',
              onBack: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go('/mine');
                }
              },
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _fetch,
                color: SalesColors.brand,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
                  children: [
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
                      _buildHeader(),
                      const AppSectionTitle('基本信息'),
                      _buildInfoCard(),
                      _buildArchiveNote(),
                      const AppSectionTitle('账号安全'),
                      _buildSecurityCard(),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final p = _profile!;
    final name = p.employeeName.isEmpty ? '业务员' : p.employeeName;
    final initial = name.isEmpty ? '业' : name.characters.first;
    return AppCard(
      margin: EdgeInsets.zero,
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
                    if (p.primaryRoleCode.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      AppBadge.blue(p.primaryRoleCode),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  p.employeeCode.isEmpty ? '工号 —' : '工号 ${p.employeeCode}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoCard() {
    final p = _profile!;
    final supervisor = p.hasSupervisor
        ? '${p.supervisorName}'
              '${(p.supervisorCode?.isNotEmpty ?? false) ? ' · ${p.supervisorCode}' : ''}'
        : '—';
    final roles = p.roleCodes.isEmpty ? '—' : p.roleCodes.join('、');
    return AppCard.p12(
      child: Column(
        children: [
          _kv('手机号', p.mobile.isEmpty ? '—' : p.mobile),
          _kv('部门', p.department.isEmpty ? '—' : p.department),
          _kv('职位', p.position.isEmpty ? '—' : p.position),
          _kv('直属主管', supervisor),
          _kv(
            '当前登录仓',
            p.warehouseName?.isEmpty ?? true ? '—' : p.warehouseName!,
          ),
          _kv('角色', roles),
        ],
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 92, child: Text(label, style: SalesText.t4)),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: SalesColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArchiveNote() {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFAFBFD),
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        border: Border.all(color: SalesColors.line),
      ),
      child: const Text(
        '工号、姓名、手机号等档案信息由人事档案统一维护，如需修改请联系公司管理员。',
        style: TextStyle(fontSize: 12.5, height: 1.7, color: SalesColors.ink2),
      ),
    );
  }

  Widget _buildSecurityCard() {
    return AppCard.p12(
      child: Column(
        children: [
          InkWell(
            key: const Key('profile-change-password'),
            onTap: () => context.push('/profile/change-password'),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 11),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 19, color: SalesColors.ink2),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '修改密码',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: SalesColors.ink,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: SalesColors.chevron,
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1, color: SalesColors.line2),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(
              children: [
                const Icon(
                  Icons.fingerprint,
                  size: 22,
                  color: SalesColors.ink2,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('指纹登录', style: SalesText.t2),
                      const SizedBox(height: 2),
                      Text(
                        !_biometricStatus.available
                            ? _biometricStatus.reason
                            : _biometricEnabled
                            ? '已开启 · 冷启动验证指纹后恢复本机会话'
                            : '验证指纹后开启，不保存密码',
                        style: SalesText.t4,
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: const Key('profile-biometric-switch'),
                  value: _biometricEnabled,
                  onChanged:
                      _biometricBusy ||
                          (!_biometricStatus.available && !_biometricEnabled)
                      ? null
                      : _setBiometric,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
