import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/order_draft_store.dart';
import 'package:sales_app/services/order_service.dart';
import 'package:sales_app/state/order_session.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/order/order_detail_page.dart';
import 'package:sales_app/ui/order/order_success_page.dart';
import 'package:sales_app/ui/order/orders_page.dart';
import 'package:sales_app/widgets/app_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'order_query_test.dart'
    show orderDetailJson, orderHeadJson, orderPageJson, pendingOrderDetailJson;

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    await OrderSession.instance.complete();
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
  });

  Future<_RecordingAdapter> pumpOrders(
    WidgetTester tester, {
    List<Object>? extraResponses,
  }) async {
    final adapter = _RecordingAdapter([orderPageJson(), ...?extraResponses]);
    ApiService.instance.dio.httpClientAdapter = adapter;
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: OrdersPage(service: OrderService(ApiService.instance)),
      ),
    );
    await tester.pumpAndSettle();
    return adapter;
  }

  Future<_RecordingAdapter> pumpDetail(
    WidgetTester tester, {
    Map<String, dynamic>? response,
    List<Object>? extraResponses,
  }) async {
    final adapter = _RecordingAdapter([
      response ?? orderDetailJson(),
      ...?extraResponses,
    ]);
    ApiService.instance.dio.httpClientAdapter = adapter;
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: OrderDetailPage(
          orderKey: 'SO20261030012',
          service: OrderService(ApiService.instance),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return adapter;
  }

  group('我的单据', () {
    testWidgets('真实列表、后端状态计数、配送方式和空金额渲染', (tester) async {
      await pumpOrders(tester);

      expect(find.text('SO20261030012'), findsOneWidget);
      expect(find.text('SO20261030011'), findsOneWidget);
      expect(find.text('张记便利店 · 物流配送'), findsOneWidget);
      expect(find.text('惠民生活超市 · 客户自提'), findsOneWidget);
      expect(find.text('待审核 1'), findsOneWidget);
      expect(find.text('待发货 3'), findsOneWidget);
      expect(find.text('已签收 4'), findsOneWidget);
      expect(find.text('¥1,465.00'), findsOneWidget);
      expect(find.text('¥—'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('状态 chips 发真实 quick 筛选并展示空态', (tester) async {
      final filtered = {
        ...orderPageJson(),
        'records': <Map<String, dynamic>>[],
        'total': 0,
      };
      final adapter = await pumpOrders(tester, extraResponses: [filtered]);

      await tester.tap(find.byKey(const Key('orders-quick-PENDING')));
      await tester.pumpAndSettle();

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[1].body['filters'], {'quick': 'PENDING'});
      expect(find.text('没有符合条件的订单\n可调整状态或筛选条件'), findsOneWidget);
    });

    testWidgets('客户与日期弹层提交真实筛选条件', (tester) async {
      final adapter = await pumpOrders(
        tester,
        extraResponses: [orderPageJson()],
      );
      await tester.tap(find.byKey(const Key('orders-filter')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('orders-filter-keyword')),
        '张记',
      );
      await tester.enterText(
        find.byKey(const Key('orders-filter-from')),
        '2026-10-01',
      );
      await tester.enterText(
        find.byKey(const Key('orders-filter-to')),
        '2026-10-31',
      );
      await tester.tap(find.byKey(const Key('orders-filter-apply')));
      await tester.pumpAndSettle();

      expect(adapter.requests[1].body['filters'], {
        'quick': 'ALL',
        'keyword': '张记',
        'dateFrom': '2026-10-01',
        'dateTo': '2026-10-31',
      });
    });

    testWidgets('无效日期本地拦截，不发查询请求', (tester) async {
      final adapter = await pumpOrders(tester);
      await tester.tap(find.byKey(const Key('orders-filter')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('orders-filter-from')),
        '2026-02-30',
      );
      await tester.tap(find.byKey(const Key('orders-filter-apply')));
      await tester.pump();

      expect(find.text('日期格式应为 YYYY-MM-DD，且必须是有效日期'), findsOneWidget);
      expect(adapter.requests, hasLength(1));
    });

    testWidgets('加载更多追加第二页', (tester) async {
      final first = {...orderPageJson(), 'total': 3};
      final second = {
        ...orderPageJson(),
        'records': [orderHeadJson(orderNo: 'SO-PAGE-2')],
        'pageNo': 2,
        'total': 3,
      };
      final adapter = _RecordingAdapter([first, second]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrdersPage(service: OrderService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('orders-load-more')));
      await tester.pumpAndSettle();

      expect(adapter.requests[1].body['pageNo'], 2);
      expect(find.text('SO-PAGE-2'), findsOneWidget);
      expect(find.text('已加载全部 3 笔订单'), findsOneWidget);
    });
  });

  group('订单详情', () {
    testWidgets('使用真实状态说明、结构化时间线和商品明细', (tester) async {
      await pumpDetail(tester);

      expect(find.text('待签收'), findsOneWidget);
      expect(find.text('备货完成，等待客户自提签收'), findsOneWidget);
      expect(find.text('等待客户自提签收'), findsOneWidget);
      expect(find.text('自提单不进入 TMS 派单'), findsOneWidget);
      expect(find.text('司机已出发'), findsNothing);
      await tester.dragUntilVisible(
        find.text('农夫山泉 550ml*24'),
        find.byKey(const Key('order-detail-scroll')),
        const Offset(0, -240),
      );
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(find.text('¥36.00 × 20 箱'), findsOneWidget);
      expect(find.text('720.00'), findsOneWidget);
      expect(find.textContaining('¥— × 10 箱'), findsOneWidget);
      // 已审核且有出库/发货：改撤全禁，原因由服务端 allowedActions 下发
      expect(
        find.text('仅待审核订单可修改；订单已生成出库单或发货单，不允许撤销'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('order-detail-change')))
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('金额脱敏显示空值，部分商品不可复制', (tester) async {
      await pumpDetail(
        tester,
        response: {
          ...orderDetailJson(),
          'amount': null,
          'partialAmounts': true,
        },
      );

      expect(find.text('¥—'), findsOneWidget);
      expect(find.text('可见含税金额'), findsOneWidget);
      expect(find.text('仅展示部分商品，不能完整复制原单'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('order-detail-copy')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('PENDING 无出库：改撤弹层按动作启用，撤销真实关闭并刷新详情', (tester) async {
      final closedDetail = {
        ...orderDetailJson(),
        'status': 'CLOSED',
        'progressCode': 'CANCELLED',
        'progressText': '订单已关闭',
        'allowedActions': [
          {'code': 'COPY', 'enabled': true},
          {'code': 'EDIT', 'enabled': false, 'reason': '仅待审核订单可修改'},
          {
            'code': 'CANCEL',
            'enabled': false,
            'reason': '当前状态不允许撤销',
          },
          {
            'code': 'CHANGE_OR_CANCEL',
            'enabled': false,
            'reason': '仅待审核订单可修改；当前状态不允许撤销',
          },
        ],
      };
      final adapter = await pumpDetail(
        tester,
        response: pendingOrderDetailJson(),
        extraResponses: [
          {
            'orderId': 'SO1',
            'orderNo': 'SO20261030012',
            'status': 'CLOSED',
            'effect': '订单已关闭，未出库部分的库存占用已释放',
            'success': true,
            'statusText': '已关闭',
          },
          closedDetail,
        ],
      );

      // 申请改撤可用 → 底部弹层展示修改/撤销两行
      await tester.tap(find.byKey(const Key('order-detail-change')));
      await tester.pumpAndSettle();
      expect(find.text('订单操作'), findsOneWidget);
      expect(find.text('修改订单'), findsOneWidget);
      expect(find.text('撤销订单'), findsOneWidget);

      // 撤销：二次确认 → 真实 close 请求 → 成功后以服务端结果刷新详情
      await tester.tap(find.byKey(const Key('order-change-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-cancel-dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('order-cancel-confirm')));
      await tester.pumpAndSettle();

      expect(find.text('订单已撤销'), findsOneWidget);
      final closeRequest = adapter.requests[1];
      expect(closeRequest.path, '/sales/app/order/close');
      expect(closeRequest.body['orderId'], 'SO20261030012');
      expect(closeRequest.body['clientRequestId'], isNotEmpty);
      // 刷新详情：状态已关闭、动作全禁、原因显示
      expect(adapter.requests.last.path, '/sales/app/order/detail');
      expect(find.text('订单已关闭'), findsOneWidget);
      expect(find.text('仅待审核订单可修改；当前状态不允许撤销'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('order-detail-change')))
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('撤销失败只提示不伪成功，详情保持原状', (tester) async {
      final adapter = await pumpDetail(
        tester,
        response: pendingOrderDetailJson(),
        extraResponses: [
          _badResponse({
            'code': 'ORDER_CLOSE_REJECTED',
            'message': '订单状态不允许关闭',
          }),
        ],
      );

      await tester.tap(find.byKey(const Key('order-detail-change')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-change-cancel')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-cancel-confirm')));
      await tester.pumpAndSettle();

      // 失败提示真实错误；不出现成功文案、不刷新详情
      expect(find.text('订单状态不允许关闭'), findsOneWidget);
      expect(find.text('订单已撤销'), findsNothing);
      expect(adapter.requests, hasLength(2)); // 首次 detail + close
      expect(adapter.requests.last.path, '/sales/app/order/close');
      // 动作栏仍可用：失败不改变详情状态
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('order-detail-change')))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('首屏失败可重试', (tester) async {
      final adapter = _RecordingAdapter([
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/order/detail'),
          type: DioExceptionType.unknown,
          message: '测试详情网络异常',
        ),
        orderDetailJson(),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderDetailPage(
            orderKey: 'SO20261030012',
            service: OrderService(ApiService.instance),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('测试详情网络异常'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        find.text('农夫山泉 550ml*24'),
        find.byKey(const Key('order-detail-scroll')),
        const Offset(0, -240),
      );
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
    });
  });

  group('路由与复制开单', () {
    testWidgets('我的单据点击订单进入真实详情', (tester) async {
      final adapter = _RecordingAdapter([orderPageJson(), orderDetailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = OrderService(ApiService.instance);
      final router = GoRouter(
        initialLocation: '/orders',
        routes: [
          GoRoute(
            path: '/orders',
            builder: (_, __) => OrdersPage(service: service),
          ),
          GoRoute(
            path: '/orders/:orderKey',
            builder: (_, state) => OrderDetailPage(
              orderKey: state.pathParameters['orderKey']!,
              service: service,
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('order-row-SO20261030012')),
      );
      await tester.tap(find.byKey(const Key('order-row-SO20261030012')));
      await tester.pumpAndSettle();

      expect(adapter.requests.last.path, '/sales/app/order/detail');
      expect(adapter.requests.last.body, {'orderId': 'SO20261030012'});
      expect(find.text('备货完成，等待客户自提签收'), findsOneWidget);
    });

    testWidgets('成功页查看订单进入同一订单真实详情', (tester) async {
      final adapter = _RecordingAdapter([orderDetailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = OrderService(ApiService.instance);
      final result = OrderCreateResult.fromJson(const {
        'orderId': 'SO1',
        'orderNo': 'SO20261030012',
        'amount': 1465,
        'success': true,
        'status': 'PENDING',
        'customerName': '张记便利店',
        'warehouse': '华东中心仓',
        'deliveryType': 'SELF_PICKUP',
      });
      final router = GoRouter(
        initialLocation: '/done',
        routes: [
          GoRoute(
            path: '/done',
            builder: (_, __) => OrderSuccessPage(result: result),
          ),
          GoRoute(
            path: '/orders/:orderKey',
            builder: (_, state) => OrderDetailPage(
              orderKey: state.pathParameters['orderKey']!,
              service: service,
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );
      await tester.tap(find.text('查看订单'));
      await tester.pumpAndSettle();

      expect(adapter.requests.single.path, '/sales/app/order/detail');
      expect(adapter.requests.single.body, {'orderId': 'SO20261030012'});
      await tester.dragUntilVisible(
        find.text('农夫山泉 550ml*24'),
        find.byKey(const Key('order-detail-scroll')),
        const Offset(0, -240),
      );
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
    });

    testWidgets('成功页继续开单和关闭分别进入选客户与首页', (tester) async {
      final result = OrderCreateResult.fromJson(const {
        'orderId': 'SO1',
        'orderNo': 'SO20261030012',
        'amount': 1465,
        'success': true,
        'status': 'PENDING',
        'customerName': '张记便利店',
        'warehouse': '华东中心仓',
        'deliveryType': 'DELIVERY',
      });
      final router = GoRouter(
        initialLocation: '/done',
        routes: [
          GoRoute(
            path: '/done',
            builder: (_, __) => OrderSuccessPage(result: result),
          ),
          GoRoute(
            path: '/order',
            builder: (_, __) => const Scaffold(body: Text('开单选客户')),
          ),
          GoRoute(
            path: '/home',
            builder: (_, __) => const Scaffold(body: Text('工作台首页')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );

      await tester.tap(find.text('继续开单'));
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/order');
      expect(find.text('开单选客户'), findsOneWidget);

      router.go('/done');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-done-close')));
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/home');
      expect(find.text('工作台首页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('复制开单创建新草稿并进入选品重新取价', (tester) async {
      OrderSession.instance.start(customerCode: 'OLD', customerName: '旧客户');
      final oldRequestId = OrderSession.instance.clientRequestId!;
      final adapter = _RecordingAdapter([orderDetailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = OrderService(ApiService.instance);
      final router = GoRouter(
        initialLocation: '/orders/SO20261030012',
        routes: [
          GoRoute(
            path: '/orders/:orderKey',
            builder: (_, state) => OrderDetailPage(
              orderKey: state.pathParameters['orderKey']!,
              service: service,
            ),
          ),
          GoRoute(
            path: '/order/goods',
            builder: (_, __) => const Scaffold(body: Text('真实选品页')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-detail-copy')));
      await tester.pumpAndSettle();

      expect(find.text('真实选品页'), findsOneWidget);
      expect(OrderSession.instance.clientRequestId, isNot(oldRequestId));
      expect(OrderSession.instance.customerCode, 'C001');
      expect(OrderSession.instance.resumeDetails, hasLength(2));
    });

    testWidgets('修改订单进入编辑会话：编辑原单而非复制，草稿不落盘', (tester) async {
      final adapter = _RecordingAdapter([pendingOrderDetailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = OrderService(ApiService.instance);
      final router = GoRouter(
        initialLocation: '/orders/SO20261030012',
        routes: [
          GoRoute(
            path: '/orders/:orderKey',
            builder: (_, state) => OrderDetailPage(
              orderKey: state.pathParameters['orderKey']!,
              service: service,
            ),
          ),
          GoRoute(
            path: '/order/goods',
            builder: (_, __) => const Scaffold(body: Text('真实选品页')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-detail-change')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-change-edit')));
      await tester.pumpAndSettle();

      expect(find.text('真实选品页'), findsOneWidget);
      expect(OrderSession.instance.editing, isTrue);
      expect(OrderSession.instance.editOrderKey, 'SO20261030012');
      expect(OrderSession.instance.customerCode, 'C001');
      expect(OrderSession.instance.customerName, '张记便利店');
      expect(OrderSession.instance.deliveryType, 'SELF_PICKUP');
      expect(OrderSession.instance.resumeDetails, hasLength(2));
      // 编辑草稿不落盘：冷启动恢复不会把改单当成新单
      expect(OrderDraftStore.instance.current, isNull);
    });
  });
}

DioException _badResponse(Map<String, dynamic> body) {
  final ro = RequestOptions(path: '/sales/app/order/close');
  return DioException(
    requestOptions: ro,
    type: DioExceptionType.badResponse,
    response: Response(requestOptions: ro, statusCode: 400, data: body),
  );
}

class _RecordedRequest {
  final String path;
  final Map<String, dynamic> body;

  const _RecordedRequest(this.path, this.body);
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.responses);

  final List<Object> responses;
  final List<_RecordedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (responses.isEmpty) throw StateError('没有预置响应');
    final data = options.data;
    requests.add(
      _RecordedRequest(
        options.path,
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
      ),
    );
    final next = responses.removeAt(0);
    if (next is Exception) throw next;
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'message': 'success', 'data': next}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
