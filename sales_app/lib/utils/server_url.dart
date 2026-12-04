import '../config/app_config.dart';
import '../services/api_service.dart';

/// 本地/MinIO 返回的相对对象地址按当前 API 源解析，切换服务器后不会继续指向旧主机。
///
/// Spring 的 context-path（默认 /api）同样覆盖静态资源；老数据若只保存
/// /uploads/...，这里必须补回 API context-path，已经带 /api 的地址则不重复添加。
String resolveServerUrl(String value) {
  final raw = value.trim();
  if (raw.isEmpty) return '';
  final uri = Uri.tryParse(raw);
  if (uri != null && uri.hasScheme) return raw;
  final api = Uri.parse(AppConfig.apiBase);
  final origin = Uri(scheme: api.scheme, host: api.host, port: api.port);
  final rawPath = raw.startsWith('/') ? raw : '/$raw';
  final contextPath = api.path.endsWith('/')
      ? api.path.substring(0, api.path.length - 1)
      : api.path;
  final hasContext =
      contextPath.isEmpty ||
      rawPath == contextPath ||
      rawPath.startsWith('$contextPath/');
  return origin
      .resolve(hasContext ? rawPath : '$contextPath$rawPath')
      .toString();
}

/// 同源本地图片经 JwtAuthFilter，必须带当前 Bearer；外部 MinIO/CDN 不泄漏令牌。
Map<String, String> serverImageHeaders(String value) {
  final resolved = resolveServerUrl(value);
  if (resolved.isEmpty) return const {};
  final target = Uri.tryParse(resolved);
  final api = Uri.parse(AppConfig.apiBase);
  if (target == null ||
      target.scheme != api.scheme ||
      target.host != api.host ||
      target.port != api.port) {
    return const {};
  }
  final token = ApiService.instance.token;
  return token.isEmpty ? const {} : {'Authorization': 'Bearer $token'};
}
