import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/main.dart';
import 'package:sales_app/models/auth_models.dart';
import 'package:sales_app/models/customer_detail.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:sales_app/services/customer_service.dart';
import 'package:sales_app/services/native_device_service.dart';
import 'package:sales_app/state/order_session.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/customers/customer_detail_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('客户 360 模型', () {
    test('完整字段与嵌套列表正确解析', () {
      final detail = CustomerDetail.fromJson(detailJson());
      expect(detail.customerId, 'C1');
      expect(detail.customerName, '张记便利店');
      expect(detail.creditLimit, 30000);
      expect(detail.termDays, 30);
      expect(detail.settlementType, 'TERM');
      expect(detail.arBalance, 18600);
      expect(detail.overdueAmount, 3200);
      expect(detail.advanceBalance, 0);
      expect(detail.creditControlled, isTrue);
      expect(detail.availableCredit, 11400);
      expect(detail.addresses, hasLength(1));
      expect(detail.addresses.single.isDefault, isTrue);
      expect(detail.addresses.single.addressName, '门店');
      expect(detail.recentOrders.single.orderNo, 'SO20261030012');
      expect(detail.recentOrders.single.statusText, '已审核');
      expect(detail.recentOrders.single.deliveryText, '配送');
      expect(detail.recentOrders.single.amount, 1465);
      expect(detail.recentReceipts.single.receiptNo, 'RC20261028007');
      expect(detail.recentReceipts.single.paymentMethodText, '现金');
      expect(detail.recentReceipts.single.statusText, '已核销');
      expect(detail.recentReceipts.single.amount, 5000);
      expect(detail.recentReturns.single.applyNo, 'RT20261028003');
      expect(detail.recentReturns.single.statusText, '已入库');
      expect(detail.recentReturns.single.amount, 320);
      expect(detail.frequentGoods.single.goodsName, '农夫山泉 550ml*24');
      expect(detail.frequentGoods.single.totalQty, 62);
      expect(detail.frequentGoods.single.orderCount, 5);
    });

    test('金额字段脱敏为 null：creditControlled=false 且 availableCredit=null', () {
      final detail = CustomerDetail.fromJson(detailJson(masked: true));
      expect(detail.arBalance, isNull);
      expect(detail.overdueAmount, isNull);
      expect(detail.advanceBalance, isNull);
      expect(detail.creditLimit, isNull);
      expect(detail.creditControlled, isFalse);
      expect(detail.availableCredit, isNull);
      expect(detail.recentOrders.single.amount, isNull);
      expect(detail.recentReceipts.single.amount, isNull);
      expect(detail.recentReturns.single.amount, isNull);
      expect(detail.frequentGoods.single.averagePrice, isNull);
    });

    test('列表最多截断 5 条', () {
      final json = detailJson();
      json['recentOrders'] = [
        for (var i = 0; i < 7; i++) {'orderId': 'SO$i', 'orderNo': 'SO2026$i'},
      ];
      final detail = CustomerDetail.fromJson(json);
      expect(detail.recentOrders, hasLength(5));
      json['recentReceipts'] = [
        for (var i = 0; i < 7; i++) {'receiptNo': 'RC$i'},
      ];
      json['recentReturns'] = [
        for (var i = 0; i < 7; i++) {'applyNo': 'RT$i'},
      ];
      final clipped = CustomerDetail.fromJson(json);
      expect(clipped.recentReceipts, hasLength(5));
      expect(clipped.recentReturns, hasLength(5));
    });

    test('状态/配送/账期码到中文映射', () {
      expect(orderStatusText('PENDING'), '待审核');
      expect(orderStatusText('APPROVED'), '已审核');
      expect(orderStatusText('AUDITED'), '已审核');
      expect(orderStatusText('CLOSED'), '已关闭');
      expect(orderStatusText('CANCELLED'), '已作废');
      expect(orderStatusText('UNKNOWN'), 'UNKNOWN');
      expect(orderStatusText(null), '');
      expect(deliveryTypeText('DELIVERY'), '配送');
      expect(deliveryTypeText('SELF_PICKUP'), '自提');
      expect(deliveryTypeText(null), '');
      expect(
        settlementSummary(
          settlementType: 'TERM',
          termType: 'MONTHLY',
          termDays: 30,
        ),
        '账期 · 月结 30 天',
      );
      expect(
        settlementSummary(
          settlementType: 'TERM',
          termType: 'FIXED',
          termDays: 15,
        ),
        '账期 · 固定 15 天',
      );
      expect(settlementSummary(settlementType: 'PREPAY'), '预付');
      expect(settlementSummary(settlementType: 'COD'), '货到付款');
      expect(settlementSummary(settlementType: null), '');
    });
  });

  group('客户 360 服务', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('customerCode 原样提交到真实端点并解析详情', () async {
      final adapter = _RecordingAdapter([detailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final detail = await CustomerService(ApiService.instance).detail('C1');

      expect(detail.customerName, '张记便利店');
      expect(detail.arBalance, 18600);
      expect(adapter.requests.single.path, '/sales/app/customer/detail');
      expect(adapter.requests.single.body, {'customerCode': 'C1'});
    });

    test('非 Map 响应抛出格式异常', () async {
      final adapter = _RecordingAdapter(['not-a-map']);
      ApiService.instance.dio.httpClientAdapter = adapter;

      expect(
        () => CustomerService(ApiService.instance).detail('C1'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('客户 360 Widget', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    Future<void> pumpPage(
      WidgetTester tester, {
      NativeDeviceService? devices,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: CustomerDetailPage(
            customerCode: 'C1',
            service: CustomerService(ApiService.instance),
            devices: devices,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// 页面是懒构建 ListView，下部分区需先滚动到可见再断言。
    Future<void> scrollTo(WidgetTester tester, String text) async {
      await tester.dragUntilVisible(
        find.text(text),
        find.byType(Scrollable),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('真实响应渲染头部/应收/信用/常购/最近订单', (tester) async {
      final adapter = _RecordingAdapter([detailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      // 头部：名称（导航栏标题 + 头部卡各一处）、级别徽标、编码·片区·业务员
      expect(find.text('张记便利店'), findsNWidgets(2));
      expect(find.text('A'), findsOneWidget);
      expect(find.text('C1 · 城东 · 张三 · 13800112233'), findsOneWidget);
      // 应收/逾期/信用/预收
      expect(find.text('¥18,600.00'), findsOneWidget);
      expect(find.text('¥3,200.00'), findsOneWidget);
      expect(find.text('30,000'), findsOneWidget);
      expect(find.text('¥11,400'), findsOneWidget);
      expect(find.text('账期 · 月结 30 天'), findsOneWidget);
      expect(find.text('预收 ¥0'), findsOneWidget);
      // 开单、收款、拨号与拜访均接入真实动作。
      expect(
        tester
            .widget<InkWell>(find.byKey(const Key('customer-quick-order')))
            .onTap,
        isNotNull,
      );
      expect(
        tester
            .widget<InkWell>(find.byKey(const Key('customer-quick-receipt')))
            .onTap,
        isNotNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('customer-call')))
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<InkWell>(find.byKey(const Key('customer-quick-visit')))
            .onTap,
        isNotNull,
      );
      // 常购商品 / 最近往来（下部分区，先滚动）
      await scrollTo(tester, 'SO20261030012');
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(find.text('近 90 天购 62 箱 · 均价 ¥36.00'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('customer-rebuy-G1')))
            .onPressed,
        isNotNull,
      );
      // 最近往来：订单/收款/退货混合，按登记时间倒序
      await scrollTo(tester, 'RC20261028007');
      expect(find.text('SO20261030012'), findsOneWidget);
      expect(find.text('¥1,465.00'), findsOneWidget);
      expect(find.text('10-30 · 已审核 · 未出库 · 配送'), findsOneWidget);
      expect(find.text('RT20261028003'), findsOneWidget);
      expect(find.text('¥320.00'), findsOneWidget);
      expect(find.text('10-28 · 已入库'), findsOneWidget);
      expect(find.text('RC20261028007'), findsOneWidget);
      expect(find.text('¥5,000.00'), findsOneWidget);
      expect(find.text('10-28 · 现金 · 已核销'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('SO20261030012')).dy,
        lessThan(tester.getTopLeft(find.text('RT20261028003')).dy),
      );
      expect(
        tester.getTopLeft(find.text('RT20261028003')).dy,
        lessThan(tester.getTopLeft(find.text('RC20261028007')).dy),
      );
      // 收款/退货/订单行均有真实路由入口
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const Key('customer-recent-order-SO20261030012')),
            )
            .onTap,
        isNotNull,
      );
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const Key('customer-recent-receipt-RC20261028007')),
            )
            .onTap,
        isNotNull,
      );
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const Key('customer-recent-return-RT20261028003')),
            )
            .onTap,
        isNotNull,
      );
    });

    testWidgets('电话与导航调用真实设备能力并传真实号码坐标', (tester) async {
      final devices = _FakeDevices();
      final adapter = _RecordingAdapter([detailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester, devices: devices);

      await tester.tap(find.byKey(const Key('customer-call')));
      await tester.pump();
      expect(devices.dialedPhone, '13800112233');

      await tester.tap(find.byKey(const Key('customer-navigate')));
      await tester.pump();
      expect(devices.latitude, 30.2);
      expect(devices.longitude, 120.1);
      expect(devices.navigationLabel, '张记便利店');
    });

    testWidgets('缺少电话或坐标时明确提示，不调用设备能力', (tester) async {
      final devices = _FakeDevices();
      final json = detailJson()
        ..['mobile'] = null
        ..['longitude'] = null
        ..['latitude'] = null;
      ApiService.instance.dio.httpClientAdapter = _RecordingAdapter([json]);
      await pumpPage(tester, devices: devices);

      await tester.tap(find.byKey(const Key('customer-call')));
      await tester.pump();
      expect(find.text('电话 —'), findsOneWidget);
      expect(find.text('该客户未维护联系电话或当前账号无权查看'), findsOneWidget);
      await tester.tap(find.byKey(const Key('customer-navigate')));
      await tester.pump();
      expect(find.text('该客户未维护有效门店坐标，可点击纠错补充'), findsOneWidget);
      expect(devices.dialedPhone, isNull);
      expect(devices.latitude, isNull);
    });

    testWidgets('纠错与拜访进入带真实客户参数的路由', (tester) async {
      ApiService.instance.dio.httpClientAdapter = _RecordingAdapter([
        detailJson(),
      ]);
      late GoRouter router;
      router = GoRouter(
        initialLocation: '/customer/C1',
        routes: [
          GoRoute(
            path: '/customer/:customerCode',
            builder: (_, state) => CustomerDetailPage(
              customerCode: state.pathParameters['customerCode']!,
              service: CustomerService(ApiService.instance),
            ),
          ),
          GoRoute(
            path: '/customer-change/:customerCode',
            builder: (_, state) => Scaffold(
              body: Text(
                '纠错 ${state.pathParameters['customerCode']} '
                '${state.uri.queryParameters['customerName']}',
              ),
            ),
          ),
          GoRoute(
            path: '/visit/checkin',
            builder: (_, state) => Scaffold(
              body: Text(
                '签到 ${state.uri.queryParameters['customerCode']} '
                '${state.uri.queryParameters['customerName']}',
              ),
            ),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('customer-correct')));
      await tester.pumpAndSettle();
      expect(find.text('纠错 C1 张记便利店'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('customer-quick-visit')));
      await tester.pumpAndSettle();
      expect(find.text('签到 C1 张记便利店'), findsOneWidget);
    });

    testWidgets('最近往来收款行进收款记录页、退货行进真实退货详情', (tester) async {
      ApiService.instance.dio.httpClientAdapter = _RecordingAdapter([
        detailJson(),
      ]);
      late GoRouter router;
      router = GoRouter(
        initialLocation: '/customer/C1',
        routes: [
          GoRoute(
            path: '/customer/:customerCode',
            builder: (_, state) => CustomerDetailPage(
              customerCode: state.pathParameters['customerCode']!,
              service: CustomerService(ApiService.instance),
            ),
          ),
          GoRoute(
            path: '/receipts',
            builder: (_, __) => const Scaffold(body: Text('收款记录页')),
          ),
          GoRoute(
            path: '/return/:applyNo',
            builder: (_, state) =>
                Scaffold(body: Text('退货详情 ${state.pathParameters['applyNo']}')),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      await scrollTo(tester, 'RC20261028007');

      await tester.tap(
        find.byKey(const Key('customer-recent-receipt-RC20261028007')),
      );
      await tester.pumpAndSettle();
      expect(find.text('收款记录页'), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('customer-recent-return-RT20261028003')),
      );
      await tester.pumpAndSettle();
      expect(find.text('退货详情 RT20261028003'), findsOneWidget);
    });

    testWidgets('常购再买按当前商品单位建草稿，不使用历史均价直接入车', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await OrderSession.instance.complete();
      addTearDown(OrderSession.instance.complete);
      ApiService.instance.dio.httpClientAdapter = _RecordingAdapter([
        detailJson(),
        {
          'records': [
            {
              'goodsId': 'G1',
              'goodsCode': 'G1',
              'goodsName': '农夫山泉 550ml*24',
              'units': [
                {'unitLevel': 1, 'unitName': '瓶', 'price': '2.00'},
                {
                  'unitLevel': 2,
                  'unitName': '箱',
                  'price': '48.00',
                  'minOrderQty': '2',
                  'availableQty': '10',
                },
              ],
            },
          ],
          'pageNo': 1,
          'pageSize': 20,
          'total': 1,
        },
      ]);
      final router = GoRouter(
        initialLocation: '/customer/C1',
        routes: [
          GoRoute(
            path: '/customer/:customerCode',
            builder: (_, state) => CustomerDetailPage(
              customerCode: state.pathParameters['customerCode']!,
              service: CustomerService(ApiService.instance),
            ),
          ),
          GoRoute(
            path: '/order/goods',
            builder: (_, __) => const Scaffold(body: Text('真实选品页入口')),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      await scrollTo(tester, 'SO20261030012');
      await tester.tap(find.byKey(const Key('customer-rebuy-G1')));
      await tester.pumpAndSettle();

      expect(find.text('真实选品页入口'), findsOneWidget);
      expect(OrderSession.instance.customerCode, 'C1');
      expect(OrderSession.instance.lines, isEmpty);
      final detail = OrderSession.instance.resumeDetails!.single;
      expect(detail.goodsCode, 'G1');
      expect(detail.unitLevel, 2);
      expect(detail.qty, 2);
    });

    testWidgets('无权限金额显示 — 而不是 0', (tester) async {
      final adapter = _RecordingAdapter([detailJson(masked: true)]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      expect(find.text('—'), findsWidgets);
      expect(find.text('¥0.00'), findsNothing);
      expect(find.text('应收余额'), findsOneWidget);
      // 未设正数授信：可用为 —，不渲染臆造的填充条
      expect(find.text('可用'), findsOneWidget);
      await scrollTo(tester, '近 90 天购 62 箱 · 均价 —');
      expect(find.text('近 90 天购 62 箱 · 均价 —'), findsOneWidget);
    });

    testWidgets('常购/最近往来无数据时展示真实空态', (tester) async {
      final json = detailJson()
        ..['frequentGoods'] = const []
        ..['recentOrders'] = const []
        ..['recentReceipts'] = const []
        ..['recentReturns'] = const [];
      final adapter = _RecordingAdapter([json]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      expect(find.text('近 90 天暂无购买记录'), findsOneWidget);
      await scrollTo(tester, '暂无往来单据');
      expect(find.text('暂无往来单据'), findsOneWidget);
    });

    testWidgets('首屏失败可重试，成功后替换错误态', (tester) async {
      final adapter = _RecordingAdapter([
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/customer/detail'),
          type: DioExceptionType.unknown,
          message: '测试网络异常',
        ),
        detailJson(),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      expect(find.text('测试网络异常'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('¥18,600.00'), findsOneWidget);
      expect(find.text('测试网络异常'), findsNothing);
    });
  });

  group('客户列表 → 客户 360 路由集成', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    String buildToken({String appType = 'SALES_APP'}) {
      String enc(Object o) =>
          base64UrlEncode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
      final header = enc({'alg': 'HS256'});
      final payload = enc({
        'userId': 'u1',
        'username': 'yg1024',
        'appType': appType,
        'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      });
      return '$header.$payload.sig';
    }

    Future<void> seedLoggedIn() async {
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
        ],
        superAdmin: false,
      );
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(),
        AppConfig.sessionKey: session.encode(),
      });
      await AuthService.instance.restore();
    }

    testWidgets('点击客户行进入 360 并渲染真实详情，返回后回列表', (tester) async {
      await seedLoggedIn();
      // 工作台并行加载聚合、最近订单、今日计划和未读数，再进入客户列表与详情。
      final adapter = _RecordingAdapter([
        <String, dynamic>{},
        {'records': const [], 'total': 0, 'pageNo': 1, 'pageSize': 3},
        {'days': const []},
        {'unreadCount': 0},
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
        detailJson(),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await tester.pumpWidget(const SalesApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('sales-tabbar')),
          matching: find.text('客户'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('张记便利店'), findsOneWidget);

      await tester.tap(find.byKey(const Key('customer-row-C1')));
      await tester.pumpAndSettle();

      expect(adapter.requests.last.path, '/sales/app/customer/detail');
      expect(adapter.requests.last.body, {'customerCode': 'C1'});
      expect(find.text('¥18,600.00'), findsOneWidget);
      await tester.dragUntilVisible(
        find.text('近 90 天购 62 箱 · 均价 ¥36.00'),
        find.byType(Scrollable),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(find.text('近 90 天购 62 箱 · 均价 ¥36.00'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
      await tester.pumpAndSettle();
      expect(find.text('搜客户名称 / 编码 / 电话 / 联系人'), findsOneWidget);
    });
  });
}

Map<String, dynamic> customerRow(String code, String name) => {
  'customerId': code,
  'customerCode': code,
  'customerName': name,
  'channelType': '流通',
  'contactName': '张老板',
  'mobile': '13800112233',
  'territory': '城东',
  'salesman': '张三',
  'salesmanCode': 'S001',
  'customerLevel': 'A',
  'lastOrderDate': '2026-10-30',
  'monthOrderAmount': '100.00',
  'todayOrdered': true,
  'arBalance': '40.00',
  'overdueAmount': '40.00',
  'distanceKm': '0.4',
  'hasLocation': false,
};

Map<String, dynamic> pageResponse(
  List<Map<String, dynamic>> records, {
  int pageNo = 1,
  required int total,
}) => {
  'records': records,
  'pageNo': pageNo,
  'pageSize': 20,
  'total': total,
  'summary': {
    'all': total,
    'orderedToday': 1,
    'notOrderedToday': total > 0 ? total - 1 : 0,
    'unlocated': total,
  },
};

Map<String, dynamic> detailJson({bool masked = false}) => {
  'customerId': 'C1',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'channelType': '流通',
  'contactName': '张老板',
  'mobile': '13800112233',
  'territory': '城东',
  'routeLine': '城东-1',
  'salesman': '张三',
  'salesmanCode': 'S001',
  'customerLevel': 'A',
  'creditLimit': masked ? null : '30000',
  'longitude': '120.1',
  'latitude': '30.2',
  'addressDetail': '城东老街 12 号',
  'shippingAddress': '城东老街 12 号',
  'settlementType': 'TERM',
  'termType': 'MONTHLY',
  'termDays': 30,
  'arBalance': masked ? null : '18600',
  'overdueAmount': masked ? null : '3200',
  'advanceBalance': masked ? null : '0',
  'creditControlled': masked ? false : true,
  'availableCredit': masked ? null : '11400',
  'addresses': [
    {
      'addressId': 'A1',
      'addressName': '门店',
      'contactName': '张老板',
      'contactMobile': '13800112233',
      'province': '浙江省',
      'city': '杭州市',
      'district': '城东区',
      'detailAddress': '城东老街 12 号',
      'longitude': '120.1',
      'latitude': '30.2',
      'isDefault': true,
      'sortOrder': 1,
      'remark': '正门',
    },
  ],
  'recentOrders': [
    {
      'orderId': 'SO1',
      'orderNo': 'SO20261030012',
      'billDate': '2026-10-30',
      'createdAt': '2026-10-30T09:20:00',
      'status': 'APPROVED',
      'outboundStatus': '未出库',
      'deliveryType': 'DELIVERY',
      'amount': masked ? null : '1465',
    },
  ],
  'recentReceipts': [
    {
      'receiptNo': 'RC20261028007',
      'paymentMethod': 'CASH',
      'paymentMethodText': '现金',
      'receiptAmount': masked ? null : '5000',
      'status': 'RECONCILED',
      'statusText': '已核销',
      'receiptDate': '2026-10-28',
      'createdAt': '2026-10-28T09:00:00',
    },
  ],
  'recentReturns': [
    {
      'applyNo': 'RT20261028003',
      'status': 'INBOUND',
      'statusText': '已入库',
      'amount': masked ? null : '320',
      'createdAt': '2026-10-28T10:30:00',
    },
  ],
  'frequentGoods': [
    {
      'goodsCode': 'G1',
      'goodsName': '农夫山泉 550ml*24',
      'unitName': '箱',
      'totalQty': '62',
      'averagePrice': masked ? null : '36',
      'orderCount': 5,
      'lastOrderDate': '2026-10-28',
    },
  ],
};

class _FakeDevices extends NativeDeviceService {
  String? dialedPhone;
  double? latitude;
  double? longitude;
  String? navigationLabel;

  @override
  Future<bool> dial(String phone) async {
    dialedPhone = phone;
    return true;
  }

  @override
  Future<bool> openMapNavigation({
    required double latitude,
    required double longitude,
    String label = '',
  }) async {
    this.latitude = latitude;
    this.longitude = longitude;
    navigationLabel = label;
    return true;
  }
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
    if (responses.isEmpty) throw StateError('没有预置客户响应');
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
