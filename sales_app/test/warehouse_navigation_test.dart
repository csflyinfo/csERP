import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/models/auth_models.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:sales_app/ui/login/warehouse_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() async {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.logout();
    await _seedLoggedIn();
  });

  tearDown(() async {
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
    await AuthService.instance.logout();
  });

  Future<void> pumpWarehouseAtRoot(WidgetTester tester) async {
    final router = GoRouter(
      initialLocation: '/warehouse',
      routes: [
        GoRoute(path: '/warehouse', builder: (_, _) => const WarehousePage()),
        GoRoute(
          path: '/mine',
          builder: (_, _) => const Scaffold(body: Text('我的页面测试落点')),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const Scaffold(body: Text('工作台测试落点')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    expect(find.text('切换仓库'), findsOneWidget);
  }

  testWidgets('从我的整栈进入切仓页时，顶部返回到我的且不 pop 空栈', (tester) async {
    await pumpWarehouseAtRoot(tester);

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();

    expect(find.text('我的页面测试落点'), findsOneWidget);
    expect(find.byType(WarehousePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切仓成功后明确进入工作台，不依赖可 pop 的上一页', (tester) async {
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    ApiService.instance.dio.httpClientAdapter = _SwitchWarehouseAdapter(
      _loginResponse(exp),
    );
    await pumpWarehouseAtRoot(tester);

    await tester.enterText(find.byType(TextField), 'secret');
    await tester.tap(find.text('城东前置仓'));
    await tester.pump();
    await tester.tap(find.text('确认切换'));
    await tester.pumpAndSettle();

    expect(AuthService.instance.current?.warehouseId, 'wh2');
    expect(find.text('工作台测试落点'), findsOneWidget);
    expect(find.byType(WarehousePage), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _seedLoggedIn() async {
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
  SharedPreferences.setMockInitialValues({
    AppConfig.tokenKey: _token(
      DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
    ),
    AppConfig.sessionKey: session.encode(),
  });
  await AuthService.instance.restore();
}

Map<String, dynamic> _loginResponse(int exp) => {
  'token': _token(exp),
  'user': {
    'userId': 'u1',
    'username': 'yg1024',
    'displayName': '张建国',
    'employeeId': 'emp7',
    'employeeCode': 'YG1024',
    'roleCodes': ['SALESMAN'],
    'primaryRoleCode': 'SALESMAN',
    'roleName': '业务员',
    'warehouseId': 'wh2',
    'warehouseCode': 'WH007',
    'warehouseName': '城东前置仓',
    'mustChangePwd': false,
  },
  'warehouses': [
    {
      'warehouseId': 'wh1',
      'warehouseCode': 'WH001',
      'warehouseName': '华东中心仓',
      'isPrimary': true,
    },
    {
      'warehouseId': 'wh2',
      'warehouseCode': 'WH007',
      'warehouseName': '城东前置仓',
      'isPrimary': false,
    },
  ],
};

String _token(int exp) {
  String encode(Object value) =>
      base64UrlEncode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${encode({'alg': 'HS256'})}.${encode({'userId': 'u1', 'username': 'yg1024', 'appType': 'SALES_APP', 'exp': exp})}.sig';
}

class _SwitchWarehouseAdapter implements HttpClientAdapter {
  _SwitchWarehouseAdapter(this.response);

  final Map<String, dynamic> response;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.path, '/sales/app/login');
    expect(options.data, isA<Map>());
    expect((options.data as Map)['warehouseId'], 'wh2');
    expect((options.data as Map)['password'], 'secret');
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'message': 'success', 'data': response}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
