import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/models/auth_models.dart';
import 'package:sales_app/models/profile.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:sales_app/services/biometric_auth_service.dart';
import 'package:sales_app/services/profile_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/login/login_page.dart';
import 'package:sales_app/ui/mine/profile_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    await AuthService.instance.logout();
  });

  test('启用指纹后冷启动不自动恢复，系统验证通过才建立会话', () async {
    _seedSession(biometric: true);
    expect(await AuthService.instance.restore(), isFalse);
    expect(AuthService.instance.isLoggedIn, isFalse);
    expect(await AuthService.instance.hasBiometricLogin(), isTrue);

    expect(
      await AuthService.instance.restore(biometricAuthenticated: true),
      isTrue,
    );
    expect(AuthService.instance.current?.userId, 'u1');
    await AuthService.instance.logout();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(AppConfig.biometricEnabledKey), isNull);
    expect(prefs.getString(AppConfig.biometricUserKey), isNull);
  });

  test('未启用指纹时仍按有效 JWT 正常恢复会话', () async {
    _seedSession();
    expect(await AuthService.instance.restore(), isTrue);
    expect(AuthService.instance.isLoggedIn, isTrue);
  });

  test('原生通道读取真实能力并返回系统验证结果', () async {
    const channel = MethodChannel('sales_app/native_device');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final service = _ChannelBiometricService(channel: channel);
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'getBiometricStatus') {
        return {'available': true, 'reason': ''};
      }
      expect(call.arguments, {'reason': '验证指纹'});
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect((await service.status()).available, isTrue);
    expect(await service.authenticate(reason: '验证指纹'), isTrue);
    expect(calls.map((call) => call.method), [
      'getBiometricStatus',
      'authenticateBiometric',
    ]);
  });

  testWidgets('登录页指纹按钮经系统验证后恢复本机会话', (tester) async {
    await AuthService.instance.logout();
    _seedSession(biometric: true);
    expect(await AuthService.instance.restore(), isFalse);
    final biometric = _FakeBiometricService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: LoginPage(biometricService: biometric),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('login-biometric')));
    await tester.pumpAndSettle();

    expect(biometric.authCalls, 1);
    expect(AuthService.instance.isLoggedIn, isTrue);
  });

  testWidgets('个人资料开启指纹必须先通过系统验证', (tester) async {
    _seedSession();
    expect(await AuthService.instance.restore(), isTrue);
    final biometric = _FakeBiometricService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: ProfilePage(
          service: _FakeProfileService(),
          biometricService: biometric,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final toggle = find.byKey(const Key('profile-biometric-switch'));
    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pumpAndSettle();
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(biometric.authCalls, 1);
    expect(await AuthService.instance.biometricEnabledForCurrentUser(), isTrue);
    expect(await AuthService.instance.hasBiometricLogin(), isTrue);
  });
}

void _seedSession({bool biometric = false}) {
  final session = SalesSession(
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
      mustChangePwd: false,
    ),
    warehouses: const [
      WarehouseOption(
        warehouseId: 'wh1',
        warehouseCode: 'WH001',
        warehouseName: '华东中心仓',
        isPrimary: true,
      ),
    ],
    superAdmin: false,
  );
  String encode(Object value) =>
      base64UrlEncode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final token =
      '${encode({'alg': 'HS256'})}.${encode({'appType': 'SALES_APP', 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600})}.sig';
  SharedPreferences.setMockInitialValues({
    AppConfig.tokenKey: token,
    AppConfig.sessionKey: session.encode(),
    if (biometric) AppConfig.biometricEnabledKey: true,
    if (biometric) AppConfig.biometricUserKey: 'u1',
  });
}

class _ChannelBiometricService extends BiometricAuthService {
  _ChannelBiometricService({required super.channel});

  @override
  bool get isSupported => true;
}

class _FakeBiometricService extends BiometricAuthService {
  int authCalls = 0;

  @override
  Future<BiometricStatus> status() async =>
      const BiometricStatus(available: true);

  @override
  Future<bool> authenticate({String reason = ''}) async {
    authCalls++;
    return true;
  }
}

class _FakeProfileService extends ProfileService {
  _FakeProfileService() : super(ApiService.instance);

  @override
  Future<SalesProfile> detail() async => const SalesProfile(
    employeeId: 'emp7',
    employeeCode: 'YG1024',
    employeeName: '张建国',
    warehouseName: '华东中心仓',
  );
}
