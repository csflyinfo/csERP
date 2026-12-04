import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/models/auth_models.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AuthService 会话逻辑测试（本地态，不依赖网络）：
/// 恢复（SALES_APP JWT 预校验 + 会话反序列化）、登出清态、记住工号。
void main() {
  String buildToken({String appType = 'SALES_APP', int? exp}) {
    String enc(Object o) =>
        base64UrlEncode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final header = enc({'alg': 'HS256'});
    final payload = enc({
      'userId': 'u1',
      'username': 'yg1024',
      'appType': appType,
      if (exp != null) 'exp': exp,
    });
    return '$header.$payload.sig';
  }

  SalesSession session() => SalesSession(
    user: const SalesUser(
      userId: 'u1',
      username: 'yg1024',
      displayName: '张建国',
      employeeId: 'emp7',
      employeeCode: 'YG1024',
      roleCodes: ['SALESMAN'],
      primaryRoleCode: 'SALESMAN',
      roleName: '业务员',
      warehouseId: 'wh1',
      warehouseCode: 'WH001',
      warehouseName: '华东中心仓',
      regionName: '城东片区',
      mustChangePwd: false,
    ),
    warehouses: const [
      WarehouseOption(
        warehouseId: 'wh1',
        warehouseCode: 'WH001',
        warehouseName: '华东中心仓',
        isPrimary: true,
      ),
      WarehouseOption(
        warehouseId: 'wh2',
        warehouseCode: 'WH007',
        warehouseName: '城东前置仓',
      ),
    ],
    superAdmin: false,
  );

  group('restore', () {
    test('合法 SALES_APP 令牌 + 完整会话 → 恢复成功', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(
          exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
        ),
        AppConfig.sessionKey: session().encode(),
      });
      final ok = await AuthService.instance.restore();
      expect(ok, isTrue);
      expect(AuthService.instance.isLoggedIn, isTrue);
      expect(AuthService.instance.current?.displayName, '张建国');
      expect(AuthService.instance.availableWarehouses, hasLength(2));
      expect(AuthService.instance.warehouseName, '华东中心仓');
      await AuthService.instance.logout();
    });

    test('无 token → 不恢复', () async {
      SharedPreferences.setMockInitialValues({});
      await AuthService.instance.logout();
      expect(await AuthService.instance.restore(), isFalse);
      expect(AuthService.instance.isLoggedIn, isFalse);
    });

    test('appType 非 SALES_APP（复用 WMS_PDA 令牌）→ 拒绝并清缓存', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(
          appType: 'WMS_PDA',
          exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
        ),
        AppConfig.sessionKey: session().encode(),
      });
      expect(await AuthService.instance.restore(), isFalse);
      expect(AuthService.instance.isLoggedIn, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.tokenKey), isNull);
      expect(prefs.getString(AppConfig.sessionKey), isNull);
    });

    test('过期令牌 → 拒绝并清缓存', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(
          exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60,
        ),
        AppConfig.sessionKey: session().encode(),
      });
      expect(await AuthService.instance.restore(), isFalse);
      expect(AuthService.instance.isLoggedIn, isFalse);
    });

    test('会话快照损坏 → 拒绝并清缓存', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(
          exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
        ),
        AppConfig.sessionKey: 'corrupted{',
      });
      expect(await AuthService.instance.restore(), isFalse);
      expect(AuthService.instance.isLoggedIn, isFalse);
    });
  });

  group('两步选仓登录', () {
    late HttpClientAdapter originalAdapter;

    Map<String, dynamic> issuedLogin(
      String token,
      String warehouseId, {
      bool includeWarehouses = false,
    }) {
      return {
        'token': token,
        'user': {
          'userId': 'u1',
          'username': 'yg1024',
          'displayName': '张建国',
          'employeeId': 'emp7',
          'employeeCode': 'YG1024',
          'roleCodes': ['SALESMAN'],
          'primaryRoleCode': 'SALESMAN',
          'roleName': '业务员',
          'warehouseId': warehouseId,
          'warehouseCode': warehouseId == 'wh1' ? 'WH001' : 'WH007',
          'warehouseName': warehouseId == 'wh1' ? '华东中心仓' : '城东前置仓',
          'mustChangePwd': false,
        },
        if (includeWarehouses)
          'warehouses': session().warehouses
              .map(
                (w) => {
                  'warehouseId': w.warehouseId,
                  'warehouseCode': w.warehouseCode,
                  'warehouseName': w.warehouseName,
                  'isPrimary': w.isPrimary,
                },
              )
              .toList(),
      };
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      originalAdapter = ApiService.instance.dio.httpClientAdapter;
      await AuthService.instance.logout();
    });

    tearDown(() async {
      ApiService.instance.dio.httpClientAdapter = originalAdapter;
      await AuthService.instance.logout();
    });

    test('多仓首步保留待选仓，二次签发后保留完整仓库列表', () async {
      final futureExp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
      ApiService.instance.dio.httpClientAdapter = _QueueLoginAdapter([
        {
          'needWarehouse': true,
          'warehouses': session().warehouses
              .map(
                (w) => {
                  'warehouseId': w.warehouseId,
                  'warehouseCode': w.warehouseCode,
                  'warehouseName': w.warehouseName,
                  'isPrimary': w.isPrimary,
                },
              )
              .toList(),
        },
        // 即使旧服务签发响应未重复返回 warehouses，也不能丢掉首步列表。
        issuedLogin(buildToken(exp: futureExp), 'wh2'),
      ]);

      final first = await AuthService.instance.login('yg1024', 'secret');
      expect(first.needWarehouse, isTrue);
      expect(AuthService.instance.isLoggedIn, isFalse);
      expect(AuthService.instance.availableWarehouses, hasLength(2));
      expect(ApiService.instance.token, isEmpty);

      final second = await AuthService.instance.login(
        'yg1024',
        'secret',
        warehouseId: 'wh2',
      );
      expect(second.needWarehouse, isFalse);
      expect(AuthService.instance.isLoggedIn, isTrue);
      expect(AuthService.instance.current?.warehouseId, 'wh2');
      expect(AuthService.instance.availableWarehouses, hasLength(2));
      expect(AuthService.instance.pendingPassword, isNull);
      expect(ApiService.instance.token, isNotEmpty);
    });

    test('签发响应携带异端 token 时拒绝建立会话', () async {
      final futureExp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
      ApiService.instance.dio.httpClientAdapter = _QueueLoginAdapter([
        issuedLogin(
          buildToken(appType: 'ERP', exp: futureExp),
          'wh1',
          includeWarehouses: true,
        ),
      ]);

      await expectLater(
        AuthService.instance.login('yg1024', 'secret'),
        throwsA(isA<FormatException>()),
      );
      expect(AuthService.instance.isLoggedIn, isFalse);
      expect(ApiService.instance.token, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.tokenKey), isNull);
      expect(prefs.getString(AppConfig.sessionKey), isNull);
    });
  });

  group('logout', () {
    test('清内存与本地缓存并通知', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(
          exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
        ),
        AppConfig.sessionKey: session().encode(),
      });
      await AuthService.instance.restore();
      var notified = false;
      void listener() => notified = true;
      AuthService.instance.addListener(listener);
      await AuthService.instance.logout();
      expect(notified, isTrue);
      expect(AuthService.instance.isLoggedIn, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.tokenKey), isNull);
      expect(prefs.getString(AppConfig.sessionKey), isNull);
      AuthService.instance.removeListener(listener);
    });
  });

  group('记住工号', () {
    test('写入/读取/清除', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await AuthService.instance.loadRememberedUsername(), '');
      await AuthService.instance.rememberUsername('yg1024');
      expect(await AuthService.instance.loadRememberedUsername(), 'yg1024');
      await AuthService.instance.forgetRememberedUsername();
      expect(await AuthService.instance.loadRememberedUsername(), '');
    });
  });
}

/// 按调用顺序返回真实 Dio 响应，经过 ApiService 的响应解包拦截器。
class _QueueLoginAdapter implements HttpClientAdapter {
  _QueueLoginAdapter(this.responses);

  final List<Map<String, dynamic>> responses;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (responses.isEmpty) throw StateError('没有预置登录响应');
    return ResponseBody.fromString(
      jsonEncode({
        'code': 0,
        'message': 'success',
        'data': responses.removeAt(0),
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
