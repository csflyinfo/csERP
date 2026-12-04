import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';
import '../models/auth_models.dart';
import 'api_service.dart';

/// 业务员端登录态：两步选仓登录、SALES_APP JWT 预校验、会话恢复/退出。
///
/// 参考 WMS PDA 的 AuthService 但独立建模（SalesUser/SalesSession），
/// 端隔离点：
///   - 登录端点 `/sales/app/login`；
///   - JWT 预校验要求 appType = SALES_APP（后端 SalesAppGuardInterceptor
///     对 /sales/app/** 只认该令牌类型，ERP 令牌/老版本令牌一律 401）；
///   - 本地持久化 key 全部以 sales_app_ 为前缀。
///
/// 实现 ChangeNotifier：go_router 以 refreshListenable 监听，登录态变化
/// （登录/登出/401 清会话）自动触发重定向。
class AuthService extends ChangeNotifier {
  AuthService._();
  static final AuthService instance = AuthService._();

  SalesUser? _user;
  SalesSession? _session;

  /// 两步登录第二步的待定凭据（仅内存，不落盘）。
  String? _pendingUsername;
  String? _pendingPassword;
  List<WarehouseOption> _pendingWarehouses = const [];

  SalesUser? get current => _user;
  SalesSession? get session => _session;
  bool get isLoggedIn => _user != null;

  String? get pendingUsername => _pendingUsername;
  String? get pendingPassword => _pendingPassword;

  /// 登录后可用的全部仓库（选仓/切换仓共用，来自登录响应 warehouses）。
  List<WarehouseOption> get availableWarehouses =>
      _session?.warehouses ?? _pendingWarehouses;

  /// 当前登录仓。
  String get warehouseName => _user?.warehouseName ?? '';

  // ==================== 两步登录 ====================

  /// 登录。warehouseId 为空时：单仓自动签发，多仓返回仓库列表（needWarehouse）。
  ///
  /// 返回 needWarehouse 时凭据缓存在内存（_pending*），由选仓页带
  /// warehouseId 二次调用；签发成功即持久化会话并通知监听者。
  Future<LoginOutcome> login(
    String username,
    String password, {
    String? warehouseId,
  }) async {
    final data =
        await ApiService.instance.post(
              '/sales/app/login',
              body: {
                'username': username,
                'password': password,
                if (warehouseId != null && warehouseId.isNotEmpty)
                  'warehouseId': warehouseId,
              },
            )
            as Map<String, dynamic>;

    final outcome = LoginOutcome.fromResponse(data);
    if (outcome.needWarehouse) {
      _pendingUsername = username;
      _pendingPassword = password;
      _pendingWarehouses = outcome.warehouses;
      return outcome;
    }

    _pendingUsername = null;
    _pendingPassword = null;
    await _applySession(outcome);
    return outcome;
  }

  /// 「我的→切换仓库」复用选仓页：需重新输入密码确认换仓后重新签发。
  Future<void> switchWarehouse(String warehouseId, String password) async {
    final username = _user?.username ?? _pendingUsername ?? '';
    if (username.isEmpty) throw StateError('登录态已失效，请重新登录');
    final data =
        await ApiService.instance.post(
              '/sales/app/login',
              body: {
                'username': username,
                'password': password,
                'warehouseId': warehouseId,
              },
            )
            as Map<String, dynamic>;
    final outcome = LoginOutcome.fromResponse(data);
    if (outcome.needWarehouse) {
      throw StateError('服务端要求重新选仓，请退出后重新登录');
    }
    await _applySession(outcome);
  }

  Future<void> _applySession(LoginOutcome outcome) async {
    final user = outcome.user!;
    final token = outcome.token!;
    if (!isTokenValid(token)) {
      throw const FormatException('登录令牌无效：必须为未过期的 SALES_APP 令牌');
    }
    final warehouses = outcome.warehouses.isNotEmpty
        ? outcome.warehouses
        : _pendingWarehouses;
    _user = user;
    _session = SalesSession(
      user: user,
      warehouses: warehouses,
      superAdmin: false,
    );
    _pendingUsername = null;
    _pendingPassword = null;
    _pendingWarehouses = const [];
    ApiService.instance.setToken(token);
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(AppConfig.biometricUserKey) != user.userId) {
      await _clearBiometric(prefs);
    }
    await prefs.setString(AppConfig.tokenKey, token);
    await prefs.setString(AppConfig.sessionKey, _session!.encode());
    notifyListeners();
  }

  // ==================== 会话恢复 / 退出 ====================

  /// 冷启动恢复会话：本地 token 必须先通过 SALES_APP 预校验，否则后端
  /// SalesAppGuardInterceptor 必 401——提前拦下清会话，省一次网络往返。
  Future<bool> restore({bool biometricAuthenticated = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(AppConfig.tokenKey) ?? '';
    if (token.isEmpty) return false;
    if (!isTokenValid(token)) {
      await prefs.remove(AppConfig.tokenKey);
      await prefs.remove(AppConfig.sessionKey);
      return false;
    }
    final raw = prefs.getString(AppConfig.sessionKey);
    if (raw == null || raw.isEmpty) return false;
    final session = SalesSession.tryDecode(raw);
    if (session == null) {
      await prefs.remove(AppConfig.tokenKey);
      await prefs.remove(AppConfig.sessionKey);
      return false;
    }
    final biometricUser = prefs.getString(AppConfig.biometricUserKey);
    if (biometricUser != null && biometricUser != session.user.userId) {
      await _clearBiometric(prefs);
    } else if (prefs.getBool(AppConfig.biometricEnabledKey) == true &&
        biometricUser == session.user.userId &&
        !biometricAuthenticated) {
      // 保留有效会话快照供登录页指纹恢复，但不提前建立内存登录态。
      return false;
    }
    _user = session.user;
    _session = session;
    ApiService.instance.setToken(token);
    notifyListeners();
    return true;
  }

  /// 登出：无状态 JWT 只清本地（后端无专用登出端点）。
  Future<void> logout() async {
    _pendingUsername = null;
    _pendingPassword = null;
    _pendingWarehouses = const [];
    _user = null;
    _session = null;
    ApiService.instance.clearToken();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.tokenKey);
    await prefs.remove(AppConfig.sessionKey);
    await _clearBiometric(prefs);
    notifyListeners();
  }

  /// 401 回调使用：只清本地态，不打登出端点。
  Future<void> forceLogout() => logout();

  // ==================== 记住工号 ====================

  Future<void> rememberUsername(String username) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.rememberedUsernameKey, username);
  }

  Future<void> forgetRememberedUsername() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.rememberedUsernameKey);
  }

  Future<String> loadRememberedUsername() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(AppConfig.rememberedUsernameKey) ?? '';
  }

  // ==================== 指纹恢复本机会话 ====================

  Future<bool> biometricEnabledForCurrentUser() async {
    final userId = _user?.userId;
    if (userId == null || userId.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(AppConfig.biometricEnabledKey) == true &&
        prefs.getString(AppConfig.biometricUserKey) == userId;
  }

  Future<void> setBiometricEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    if (!enabled) {
      await _clearBiometric(prefs);
      return;
    }
    final userId = _user?.userId;
    final token = ApiService.instance.token;
    if (userId == null || userId.isEmpty || !isTokenValid(token)) {
      throw StateError('登录态已失效，请使用密码重新登录后再开启');
    }
    await prefs.setString(AppConfig.biometricUserKey, userId);
    await prefs.setBool(AppConfig.biometricEnabledKey, true);
  }

  /// 登录页是否可展示指纹入口。这里只检查本机会话快照，不恢复登录态，
  /// 真正的系统指纹验证由 BiometricAuthService 完成。
  Future<bool> hasBiometricLogin() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(AppConfig.biometricEnabledKey) != true) return false;
    final userId = prefs.getString(AppConfig.biometricUserKey) ?? '';
    final token = prefs.getString(AppConfig.tokenKey) ?? '';
    if (userId.isEmpty || !isTokenValid(token)) return false;
    final raw = prefs.getString(AppConfig.sessionKey) ?? '';
    final session = SalesSession.tryDecode(raw);
    return session?.user.userId == userId;
  }

  static Future<void> _clearBiometric(SharedPreferences prefs) async {
    await prefs.remove(AppConfig.biometricEnabledKey);
    await prefs.remove(AppConfig.biometricUserKey);
  }

  // ==================== JWT 预校验 ====================

  /// 客户端 JWT 预校验：appType 必须为 SALES_APP，且 exp 未过期。
  /// 不引入外部 JWT 库——JWT 是 base64url 编码的 JSON，手动解码即可。
  static bool isTokenValid(String token) {
    final payload = decodeJwtPayload(token);
    if (payload == null) return false;
    if ((payload['appType']?.toString() ?? '') != 'SALES_APP') return false;
    final exp = payload['exp'];
    if (exp is! num) return false;
    final expiryMs = exp.toInt() * 1000;
    return DateTime.now().millisecondsSinceEpoch < expiryMs;
  }

  /// 解析 JWT 三段式结构的中间 payload 段为 Map；非法格式返回 null。
  static Map<String, dynamic>? decodeJwtPayload(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      String p = parts[1];
      // base64Url codec 要求输入长度为 4 的倍数，缺位补 '='
      p += '=' * ((4 - p.length % 4) % 4);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(p)));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
