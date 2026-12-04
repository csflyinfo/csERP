import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/services/auth_service.dart';

/// JWT 预校验测试：SALES_APP 端类型 + exp 过期检查。
/// 对应后端 SalesAppGuardInterceptor 的端隔离语义。
void main() {
  /// 构造合法三段式 JWT（base64url 无填充，与真实令牌一致）。
  String buildToken({String appType = 'SALES_APP', int? exp}) {
    String enc(Object o) =>
        base64UrlEncode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final header = enc({'alg': 'HS256', 'typ': 'JWT'});
    final payload = enc({
      'userId': 'u1',
      'username': 'yg1024',
      'appType': appType,
      if (exp != null) 'exp': exp,
    });
    return '$header.$payload.sig';
  }

  group('decodeJwtPayload', () {
    test('合法三段式返回 payload Map', () {
      final t = buildToken(exp: 2000000000);
      final p = AuthService.decodeJwtPayload(t);
      expect(p, isNotNull);
      expect(p!['appType'], 'SALES_APP');
      expect(p['userId'], 'u1');
    });

    test('段数不足返回 null', () {
      expect(AuthService.decodeJwtPayload('a.b'), isNull);
      expect(AuthService.decodeJwtPayload('abc'), isNull);
      expect(AuthService.decodeJwtPayload(''), isNull);
    });

    test('非法 base64 payload 返回 null 不抛异常', () {
      expect(AuthService.decodeJwtPayload('a.!!!.c'), isNull);
      expect(AuthService.decodeJwtPayload('a.中文.c'), isNull);
    });

    test('payload 非 JSON 对象返回 null', () {
      final bad =
          '${base64UrlEncode(utf8.encode('x'))}.'
          '${base64UrlEncode(utf8.encode('"just a string"'))}.'
          '${base64UrlEncode(utf8.encode('y'))}';
      expect(AuthService.decodeJwtPayload(bad), isNull);
    });
  });

  group('isTokenValid', () {
    test('SALES_APP 令牌未过期 → 通过', () {
      final t = buildToken(
        exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      );
      expect(AuthService.isTokenValid(t), isTrue);
    });

    test('已过期 → 拒绝', () {
      final t = buildToken(
        exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60,
      );
      expect(AuthService.isTokenValid(t), isFalse);
    });

    test('appType 非 SALES_APP（WMS_PDA/DRIVER/缺失/ERP）→ 拒绝', () {
      for (final t in [
        buildToken(appType: 'WMS_PDA'),
        buildToken(appType: 'DRIVER'),
        buildToken(appType: 'ERP'),
        buildToken(appType: ''),
      ]) {
        expect(AuthService.isTokenValid(t), isFalse, reason: 'token=$t');
      }
    });

    test('缺 exp 字段的 SALES_APP 令牌 → 拒绝', () {
      expect(AuthService.isTokenValid(buildToken()), isFalse);
    });

    test('非三段式/空串 → 拒绝', () {
      expect(AuthService.isTokenValid(''), isFalse);
      expect(AuthService.isTokenValid('a.b'), isFalse);
    });
  });
}
