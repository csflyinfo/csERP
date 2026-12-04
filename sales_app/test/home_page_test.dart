import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/customer.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/home/home_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    SharedPreferences.setMockInitialValues({});
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(390, 844);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  });

  tearDown(() {
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
  });

  testWidgets('今日拜访按真实状态进入签到、离店和详情，返回后刷新计划', (tester) async {
    await AuthService.instance.logout();
    final adapter = _HomeAdapter();
    ApiService.instance.dio.httpClientAdapter = adapter;
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const HomePage()),
        GoRoute(
          path: '/visit/checkin',
          builder: (_, state) => Scaffold(
            body: Text(
              '签到页 ${state.uri.queryParameters['customerCode']} '
              '${state.uri.queryParameters['customerName']}',
            ),
          ),
        ),
        GoRoute(
          path: '/visit/result',
          builder: (_, state) => Scaffold(
            body: Text(
              '离店页 ${state.uri.queryParameters['recordId']} '
              '${state.uri.queryParameters['customerCode']}',
            ),
          ),
        ),
        GoRoute(
          path: '/visit/record/:recordId',
          builder: (_, state) =>
              Scaffold(body: Text('详情页 ${state.pathParameters['recordId']}')),
        ),
        GoRoute(
          path: '/visit/plan',
          builder: (_, __) => const Scaffold(body: Text('计划页')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
    );
    await tester.pumpAndSettle();
    expect(adapter.visitCalls, 1);

    Future<void> openAndReturn(String itemId, String marker) async {
      final action = find.byKey(Key('home-visit-action-$itemId'));
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text(marker), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
    }

    await openAndReturn('P1', '签到页 C/1 门店 一');
    expect(adapter.visitCalls, 2);
    await openAndReturn('V1', '离店页 VR/2 C2');
    expect(adapter.visitCalls, 3);
    await openAndReturn('D1', '详情页 VR/3');
    expect(adapter.visitCalls, 4);
    expect(adapter.dashboardCalls, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('交账入口返回工作台后重新读取待交账金额', (tester) async {
    await AuthService.instance.logout();
    final adapter = _HomeAdapter();
    ApiService.instance.dio.httpClientAdapter = adapter;
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const HomePage()),
        GoRoute(
          path: '/handover',
          builder: (_, __) => const Scaffold(body: Text('交账页')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
    );
    await tester.pumpAndSettle();
    expect(adapter.dashboardCalls, 1);

    Future<void> openAndReturn(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(find.text('交账页'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
    }

    await openAndReturn('交账');
    expect(adapter.dashboardCalls, 2, reason: '快捷交账返回后必须刷新');
    await openAndReturn('待交账');
    expect(adapter.dashboardCalls, 3, reason: '待交账待办返回后必须刷新');
    expect(tester.takeException(), isNull);
  });

  testWidgets('快捷收款先选客户再进入该客户应收，不落入普通客户地图', (tester) async {
    await AuthService.instance.logout();
    ApiService.instance.dio.httpClientAdapter = _HomeAdapter();
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const HomePage()),
        GoRoute(
          path: '/receipt/customer',
          builder: (context, _) => Scaffold(
            body: TextButton(
              key: const Key('pick-receipt-customer'),
              onPressed: () => context.pop(
                const CustomerListItem(
                  customerId: 'CU1',
                  customerCode: 'C/1',
                  customerName: '门店 一',
                  todayOrdered: false,
                  hasLocation: false,
                ),
              ),
              child: const Text('选中客户'),
            ),
          ),
        ),
        GoRoute(
          path: '/receivables/:customerCode',
          builder: (_, state) => Scaffold(
            body: Text(
              '应收页 ${state.pathParameters['customerCode']} ${state.extra}',
            ),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('收款'));
    await tester.tap(find.text('收款'));
    await tester.pumpAndSettle();
    expect(find.text('选中客户'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pick-receipt-customer')));
    await tester.pumpAndSettle();

    expect(find.text('应收页 C/1 门店 一'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _HomeAdapter implements HttpClientAdapter {
  int visitCalls = 0;
  int dashboardCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final Object data;
    switch (options.path) {
      case '/sales/app/dashboard/today':
        dashboardCalls++;
        data = const {
          'netSales': 34,
          'orderAmount': 68,
          'receiptAmount': 30,
          'arBalance': 4,
          'pendingVisit': 1,
          'visitTotal': 3,
        };
      case '/sales/app/order/page':
        data = const {'records': [], 'pageNo': 1, 'pageSize': 3, 'total': 0};
      case '/sales/app/visit-plan/list':
        visitCalls++;
        data = const {
          'days': [
            {
              'date': '2026-11-01',
              'source': 'SELF',
              'remark': '',
              'items': [
                {
                  'itemId': 'P1',
                  'customerCode': 'C/1',
                  'customerName': '门店 一',
                  'status': 'PENDING',
                  'source': 'ADMIN',
                  'recordId': '',
                },
                {
                  'itemId': 'V1',
                  'customerCode': 'C2',
                  'customerName': '门店二',
                  'status': 'VISITING',
                  'source': 'SELF',
                  'recordId': 'VR/2',
                },
                {
                  'itemId': 'D1',
                  'customerCode': 'C3',
                  'customerName': '门店三',
                  'status': 'COMPLETED',
                  'source': 'SELF',
                  'recordId': 'VR/3',
                },
              ],
            },
          ],
        };
      case '/sales/app/message/unread-count':
        data = const {'unreadCount': 0};
      default:
        throw StateError('未预置接口 ${options.path}');
    }
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'message': 'success', 'data': data}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
