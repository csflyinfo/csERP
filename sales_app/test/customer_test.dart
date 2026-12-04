import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/customer.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/customer_service.dart';
import 'package:sales_app/services/native_device_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/customers/customer_filter_sheet.dart';
import 'package:sales_app/ui/customers/customers_page.dart';

void main() {
  group('客户模型', () {
    test('数字字符串、汇总和字段脱敏空值正确解析', () {
      final page = CustomerPageData.fromJson({
        'records': [
          customerRow('C1', '张记便利店')..addAll({
            'monthOrderAmount': null,
            'arBalance': null,
            'overdueAmount': null,
            'todayOrdered': 1,
            'visitedToday': 1,
            'plannedToday': true,
          }),
        ],
        'pageNo': '1',
        'pageSize': 20,
        'total': '1',
        'summary': {
          'all': 3,
          'orderedToday': 1,
          'notOrderedToday': 2,
          'visitedToday': 1,
          'notVisitedToday': 2,
          'unlocated': 1,
        },
      });
      expect(page.total, 1);
      expect(page.pageNo, 1);
      expect(page.summary.all, 3);
      expect(page.summary.notOrderedToday, 2);
      expect(page.records.single.todayOrdered, isTrue);
      expect(page.records.single.visitedToday, isTrue);
      expect(page.records.single.plannedToday, isTrue);
      expect(page.summary.visitedToday, 1);
      expect(page.summary.notVisitedToday, 2);
      expect(page.records.single.monthOrderAmount, isNull);
      expect(page.records.single.arBalance, isNull);
      expect(page.records.single.distanceKm, 0.4);
    });

    test('高级筛选只提交非空条件并稳定排序', () {
      const selection = CustomerFilterSelection(
        territories: {'城西', '城东'},
        orderStatus: 'M_NO',
      );
      expect(selection.activeCount, 3);
      expect(selection.toJson(), {
        'territory': ['城东', '城西'],
        'orderStatus': 'M_NO',
      });
      expect(const CustomerFilterSelection().toJson(), isEmpty);
    });
  });

  group('客户查询服务', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('筛选和分页参数原样提交到真实端点', () async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final result = await CustomerService(ApiService.instance).page(
        pageNo: 2,
        pageSize: 20,
        filters: const {
          'keyword': '张记',
          'quick': 'OD',
          'sort': 'LAST',
          'territory': ['城东'],
        },
      );

      expect(result.records.single.customerCode, 'C1');
      expect(adapter.requests.single.path, '/sales/app/customer/page');
      expect(adapter.requests.single.body, {
        'pageNo': 2,
        'pageSize': 20,
        'filters': {
          'keyword': '张记',
          'quick': 'OD',
          'sort': 'LAST',
          'territory': ['城东'],
        },
      });
    });

    test('加入今日拜访只提交客户编码', () async {
      final adapter = _RecordingAdapter([
        {'existed': false, 'planDate': '2026-10-31'},
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final result = await CustomerService(
        ApiService.instance,
      ).quickAddVisit('C1');

      expect(result['existed'], isFalse);
      expect(adapter.requests.single.path, '/sales/app/visit-plan/quick-add');
      expect(adapter.requests.single.body, {'customerCode': 'C1'});
    });
  });

  group('客户列表 Widget', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    Future<void> pumpPage(
      WidgetTester tester, {
      NativeDeviceService? deviceService,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: CustomersPage(deviceService: deviceService),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('真实响应渲染客户，搜索后展示真实空态', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
        pageResponse(const [], total: 0),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('逾期 ¥40.00'), findsOneWidget);
      expect(find.text('客户列表二期接入接口'), findsNothing);

      await tester.enterText(
        find.byKey(const Key('customer-search')),
        '不存在的客户',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(find.text('没有符合条件的客户\n试试放宽筛选条件'), findsOneWidget);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[1].body['filters'], {
        'quick': 'ALL',
        'sort': 'LAST',
        'keyword': '不存在的客户',
      });
    });

    testWidgets('今日已下单快捷筛选发送 OD 并重载列表', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
        pageResponse([customerRow('C2', '惠民生活超市')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      final chip = find.byKey(const Key('customer-quick-OD'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();

      expect(find.text('惠民生活超市'), findsOneWidget);
      expect(adapter.requests.last.body['filters'], {
        'quick': 'OD',
        'sort': 'LAST',
      });
    });

    testWidgets('离我最近先单次定位，再把真实坐标交给服务端排序', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
        pageResponse([locatedCustomer('C1', '张记便利店')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final devices = _FakeCustomerDeviceService(
        fix: DeviceLocation(
          latitude: 39.1,
          longitude: 116.1,
          provider: 'gps',
          timestamp: DateTime.fromMillisecondsSinceEpoch(1793491200000),
        ),
      );
      await pumpPage(tester, deviceService: devices);

      await tester.tap(find.text('离我最近'));
      await tester.pumpAndSettle();

      expect(devices.calls, 1);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.body['filters'], {
        'quick': 'ALL',
        'sort': 'DIST',
        'latitude': 39.1,
        'longitude': 116.1,
      });
      expect(find.text('共 1 家客户 · 按距离由近到远'), findsOneWidget);
      expect(find.text('0.4km'), findsOneWidget);
    });

    testWidgets('定位拒绝时不发距离查询且保留最近下单列表', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final devices = _FakeCustomerDeviceService(
        error: const LocationPermissionException(
          permanentlyDenied: false,
          message: '定位权限被拒绝，请允许管理通使用定位',
        ),
      );
      await pumpPage(tester, deviceService: devices);

      await tester.tap(find.text('离我最近'));
      await tester.pumpAndSettle();

      expect(devices.calls, 1);
      expect(adapter.requests, hasLength(1));
      expect(find.text('共 1 家客户 · 按最近下单时间'), findsOneWidget);
      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('定位权限被拒绝，请允许管理通使用定位'), findsOneWidget);
    });

    testWidgets('首屏失败可重试，成功后替换错误态', (tester) async {
      final adapter = _RecordingAdapter([
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/customer/page'),
          type: DioExceptionType.unknown,
          message: '测试网络异常',
        ),
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      expect(find.text('测试网络异常'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('测试网络异常'), findsNothing);
    });

    testWidgets('加载更多请求第二页并追加客户', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 2),
        pageResponse([customerRow('C2', '惠民生活超市')], pageNo: 2, total: 2),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      await tester.tap(find.byKey(const Key('customer-load-more')));
      await tester.pumpAndSettle();

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.body['pageNo'], 2);
      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('惠民生活超市'), findsOneWidget);
      expect(find.text('已加载全部 2 家客户'), findsOneWidget);
    });

    testWidgets('高级筛选使用真实选项、命中数并提交组合条件', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
        {
          'territories': ['城东', '城西'],
          'channelTypes': ['流通'],
          'customerLevels': ['A'],
          'salesmen': ['张三'],
        },
        pageResponse([customerRow('C1', '张记便利店')], total: 1),
        pageResponse(const [], total: 0),
        pageResponse(const [], total: 0),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      await tester.tap(find.text('筛选'));
      await tester.pumpAndSettle();
      expect(find.text('查看结果（1）'), findsOneWidget);

      await tester.tap(find.byKey(const Key('customer-filter-option-城西')));
      await tester.pumpAndSettle();
      expect(find.text('查看结果（0）'), findsOneWidget);
      await tester.tap(find.byKey(const Key('customer-filter-apply')));
      await tester.pumpAndSettle();

      expect(adapter.requests[1].path, '/sales/app/customer/filters');
      expect(adapter.requests.last.body['filters'], {
        'quick': 'ALL',
        'sort': 'LAST',
        'territory': ['城西'],
      });
      expect(find.text('没有符合条件的客户\n试试放宽筛选条件'), findsOneWidget);
    });

    testWidgets('地图循环拉取全部门店且加入拜访调用真实接口', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1', '张记便利店')], total: 2),
        mapPageResponse([locatedCustomer('C1', '张记便利店')], total: 2),
        mapPageResponse([locatedCustomer('C2', '惠民生活超市')], pageNo: 2, total: 2),
        {'existed': false},
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpPage(tester);

      await tester.tap(find.byKey(const Key('customer-map-mode')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('customer-map')), findsOneWidget);
      expect(find.byKey(const Key('customer-map-pin-C1')), findsOneWidget);
      expect(find.byKey(const Key('customer-map-pin-C2')), findsOneWidget);
      expect(adapter.requests[1].body['pageSize'], 200);
      expect(adapter.requests[2].body['pageNo'], 2);

      await tester.tap(find.byKey(const Key('customer-map-pin-C1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('customer-map-action-加入拜访')));
      await tester.pumpAndSettle();

      expect(adapter.requests.last.path, '/sales/app/visit-plan/quick-add');
      expect(adapter.requests.last.body, {'customerCode': 'C1'});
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

Map<String, dynamic> locatedCustomer(String code, String name) =>
    customerRow(code, name)..addAll({
      'hasLocation': true,
      'longitude': code == 'C1' ? '116.100' : '116.130',
      'latitude': code == 'C1' ? '39.100' : '39.130',
      'visitedToday': code == 'C1',
    });

Map<String, dynamic> mapPageResponse(
  List<Map<String, dynamic>> records, {
  int pageNo = 1,
  required int total,
}) {
  final result = pageResponse(records, pageNo: pageNo, total: total);
  result['summary'] = {
    'all': total,
    'orderedToday': 1,
    'notOrderedToday': total - 1,
    'visitedToday': 1,
    'notVisitedToday': total - 1,
    'unlocated': 0,
  };
  return result;
}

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

class _FakeCustomerDeviceService extends NativeDeviceService {
  _FakeCustomerDeviceService({this.fix, this.error});

  final DeviceLocation? fix;
  final Object? error;
  int calls = 0;

  @override
  Future<DeviceLocation> getCurrentLocation({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    calls++;
    if (error != null) throw error!;
    return fix!;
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
