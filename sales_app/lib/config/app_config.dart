import 'package:flutter/foundation.dart' show kIsWeb, kDebugMode;
import 'package:shared_preferences/shared_preferences.dart';

/// 管理通 · 业务员端全局配置。
///
/// 所有持久化 key 都以 `sales_app_` 为前缀，与 WMS_PDA / DRIVER 端隔离，
/// 严禁复用其他端的 key；JWT 端类型为 SALES_APP（见 AuthService 预校验）。
class AppConfig {
  AppConfig._();

  /// 开发期后端地址（不含 /api，下方拼接）。
  ///
  /// 默认用宿主机局域网 IP（雷电/MuMu 等 VirtualBox 系模拟器没有 10.0.2.2
  /// 别名）；换网络后优先在登录页「服务器地址」入口改，不必重新出包。
  static const String devHost = String.fromEnvironment(
    'DEV_HOST',
    defaultValue: '192.168.0.237',
  );

  /// 运行时手工配置的服务端地址持久化 key。
  static const String apiBaseKey = 'sales_app_api_base';

  /// token 持久化 key。
  static const String tokenKey = 'sales_app_token';

  /// 登录会话快照（user/warehouses/superAdmin 等）持久化 key。
  static const String sessionKey = 'sales_app_session';

  /// 指纹恢复本机会话的开关与绑定账号；不保存密码或生物特征数据。
  static const String biometricEnabledKey = 'sales_app_biometric_enabled';
  static const String biometricUserKey = 'sales_app_biometric_user';

  /// 「记住工号」持久化 key（只存工号，不存密码）。
  static const String rememberedUsernameKey = 'sales_app_remembered_username';

  static String _override = '';

  /// 当前生效地址。优先级：运行时配置 > 编译参数 > 内置默认。
  static String get apiBase {
    if (_override.isNotEmpty) return _override;
    const env = String.fromEnvironment('API_BASE', defaultValue: '');
    if (env.isNotEmpty) return env;
    return kIsWeb ? 'http://localhost:8080/api' : 'http://$devHost:8080/api';
  }

  /// 编译参数/内置默认给出的地址（不含运行时覆盖），供配置页展示。
  static String get defaultApiBase {
    const env = String.fromEnvironment('API_BASE', defaultValue: '');
    if (env.isNotEmpty) return env;
    return kIsWeb ? 'http://localhost:8080/api' : 'http://$devHost:8080/api';
  }

  /// 是否正在使用运行时手工配置的地址。
  static bool get hasApiBaseOverride => _override.isNotEmpty;

  /// 启动时载入本地保存的地址。必须在任何网络请求之前调用。
  static Future<void> loadApiBaseOverride() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _override = prefs.getString(apiBaseKey) ?? '';
    } catch (_) {
      _override = '';
    }
  }

  /// 保存运行时地址；传空串表示恢复默认。
  static Future<void> saveApiBaseOverride(String value) async {
    final normalized = normalizeApiBase(value);
    _override = normalized;
    final prefs = await SharedPreferences.getInstance();
    if (normalized.isEmpty) {
      await prefs.remove(apiBaseKey);
    } else {
      await prefs.setString(apiBaseKey, normalized);
    }
  }

  /// 把用户手输的内容补全成合法 baseUrl：
  /// `192.168.1.5` -> `http://192.168.1.5:8080/api`；`host:9090` -> `http://host:9090/api`
  static String normalizeApiBase(String input) {
    var s = input.trim();
    if (s.isEmpty) return '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    final schemeEnd = s.indexOf('://') + 3;
    final rest = s.substring(schemeEnd);
    if (!rest.contains('/') && !rest.contains(':')) {
      s = '$s:8080';
    }
    if (!s.substring(schemeEnd).contains('/')) {
      s = '$s/api';
    }
    return s;
  }

  static const Duration connectTimeout = Duration(seconds: 10);
  static const Duration receiveTimeout = Duration(seconds: 30);

  /// 应用版本号（与 pubspec version 一致，展示在登录页/关于页）。
  static const String appVersion = 'v1.0.0';

  /// 支持的最低 Android 版本文案（原型页脚约定 Android 8.0+）。
  static const String minAndroidHint = '支持 Android 8.0 及以上';

  /// 调试期是否允许在登录页展示「服务器地址」入口（release 固定隐藏）。
  static const bool showServerEntryInDebug = bool.fromEnvironment(
    'SHOW_SERVER_ENTRY',
    defaultValue: kDebugMode,
  );
}
