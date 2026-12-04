import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/performance.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/performance_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/performance/performance_page.dart';

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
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

  test('业绩模型：四期间、脱敏 null、环比 null、趋势与 Top5', () {
    final s = PerformanceSummary.fromJson(summaryJson());
    expect(s.period, 'MONTH');
    expect(s.periodStart, '2026-10-01');
    expect(s.periodEnd, '2026-10-31');
    expect(s.netSales, 318200);
    expect(s.signedSales, 334000);
    expect(s.returnAmount, 15800);
    expect(s.orderAmount, 465200);
    expect(s.receiptAmount, 210800);
    expect(s.arBalance, 188600);
    expect(s.overdueArBalance, 22800);
    expect(s.growthRate, 0.125);
    expect(s.previousStart, '2026-09-01');
    expect(s.trend, hasLength(6));
    expect(s.trend.first.monthLabel, '5月');
    expect(s.customerTop5, hasLength(2));
    expect(s.customerTop5.first.customerName, '张记便利店');
    expect(s.customerTop5.first.orderCount, 12);
    expect(s.goodsTop5, hasLength(2));
    expect(s.goodsTop5.first.totalQty, 860);
    expect(PerformancePeriod.options, hasLength(4));
    expect(PerformancePeriod.options.first.label, '本月');
    expect(PerformancePeriod.options[3].value, 'YEAR');
  });

  test('金额被字段权限脱敏为 null 时模型原样保留 null，不猜成 0', () {
    final s = PerformanceSummary.fromJson(
      summaryJson(
        netSales: null,
        growthRate: null,
        orderAmount: null,
        overdueArBalance: null,
        previousNetSales: 0,
      ),
    );
    expect(s.netSales, isNull);
    expect(s.growthRate, isNull);
    expect(s.orderAmount, isNull);
    expect(s.overdueArBalance, isNull);
    expect(s.previousNetSales, 0); // 上一期确为 0 时返回 0（区别于脱敏 null）
  });

  test('业绩服务按期间发真实请求体并解析响应', () async {
    final adapter = _RecordingAdapter([summaryJson()]);
    ApiService.instance.dio.httpClientAdapter = adapter;
    final service = PerformanceService(ApiService.instance);
    final s = await service.summary(period: 'QUARTER');
    expect(s.period, 'MONTH');
    expect(adapter.requests.single.path, '/sales/app/performance/summary');
    expect(adapter.requests.single.data, {'period': 'QUARTER'});
    expect(s.netSales, 318200);
  });

  testWidgets('屏28四期间切换、脱敏显示、环比徽标与 Top5', (tester) async {
    final service = _FakePerformanceService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: PerformancePage(service: service),
      ),
    );
    await _pumpAsync(tester);

    // 蓝色净销售卡 + 签收−退货 + 环比
    expect(
      tester.widget<Text>(find.byKey(const Key('performance-net-sales'))).data,
      '¥318,200',
    );
    expect(find.text('签收 ¥334,000 − 退货 ¥15,800'), findsOneWidget);
    expect(find.text('环比 +12.5%'), findsOneWidget);
    expect(find.byKey(const Key('performance-trend-chart')), findsOneWidget);

    // 原型六格必须全部来自真实汇总，不能只渲染订单额和签收额。
    final tiles = {
      '订单额': '465,200',
      '签收销售额': '334,000',
      '退货金额': '–15,800',
      '净销售额': '318,200',
      '回款金额': '210,800',
      '应收余额': '188,600',
    };
    for (final entry in tiles.entries) {
      final tile = find.byKey(Key('performance-tile-${entry.key}'));
      expect(tile, findsOneWidget);
      expect(
        find.descendant(of: tile, matching: find.text(entry.value)),
        findsOneWidget,
      );
    }
    final returnValue = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('performance-tile-退货金额')),
        matching: find.text('–15,800'),
      ),
    );
    expect(returnValue.style?.color, SalesColors.red);
    expect(returnValue.style?.fontSize, 18);
    final arValue = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('performance-tile-应收余额')),
        matching: find.text('188,600'),
      ),
    );
    expect(arValue.style?.color, SalesColors.amber);
    expect(find.text('签收 − 退货'), findsOneWidget);
    expect(find.text('已核销收款'), findsOneWidget);
    expect(find.text('含逾期 22,800'), findsOneWidget);
    expect(find.text('月均 ¥348,683.33'), findsOneWidget);
    expect(find.text('最高 10月 ¥465,200'), findsOneWidget);

    // 期间切换 → 重新请求
    await tester.tap(find.byKey(const Key('performance-period-LAST_MONTH')));
    await _pumpAsync(tester);
    expect(service.periods, ['MONTH', 'LAST_MONTH']);
    expect(find.text('环比 +12.5%'), findsOneWidget);

    // 六格增加后 Top5 位于首屏之外，滚动到可见再断言真实数据。
    await tester.scrollUntilVisible(find.text('张记便利店'), 200);
    await _pumpAsync(tester);
    expect(find.text('张记便利店'), findsOneWidget);
    expect(find.text('订单额 ¥465,200 · 12 单'), findsOneWidget);
    expect(find.textContaining('回款率'), findsNothing);
    expect(find.text('张记'), findsOneWidget);
    final avatar = find
        .ancestor(of: find.text('张记'), matching: find.byType(Container))
        .first;
    expect(tester.getSize(avatar), const Size(40, 40));
    final avatarDecoration =
        tester.widget<Container>(avatar).decoration! as BoxDecoration;
    expect(avatarDecoration.color, SalesColors.brandSoft);
    await tester.scrollUntilVisible(find.text('可乐 500ml'), 200);
    await _pumpAsync(tester);
    expect(find.text('可乐 500ml'), findsOneWidget);
    expect(find.text('¥120,400'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('环比上期为 0 显示「环比 —」，脱敏金额显示「¥—」', (tester) async {
    final service = _FakePerformanceService(
      json: summaryJson(netSales: null, growthRate: null, orderAmount: null),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: PerformancePage(service: service),
      ),
    );
    await _pumpAsync(tester);
    expect(
      tester.widget<Text>(find.byKey(const Key('performance-net-sales'))).data,
      '¥—',
    );
    expect(find.text('环比 —'), findsOneWidget);
    expect(find.text('¥—'), findsWidgets);
  });

  testWidgets('退货金额零值不伪造负号', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: PerformancePage(
          service: _FakePerformanceService(json: summaryJson(returnAmount: 0)),
        ),
      ),
    );
    await _pumpAsync(tester);

    final tile = find.byKey(const Key('performance-tile-退货金额'));
    expect(find.descendant(of: tile, matching: find.text('0')), findsOneWidget);
    expect(find.descendant(of: tile, matching: find.text('–0')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全部金额脱敏时趋势月均和最高月份不伪造成 0', (tester) async {
    final json = summaryJson(
      netSales: null,
      growthRate: null,
      orderAmount: null,
    );
    for (final key in [
      'signedSales',
      'returnAmount',
      'receiptAmount',
      'arBalance',
      'overdueArBalance',
    ]) {
      json[key] = null;
    }
    json['comparison'] = Map<String, dynamic>.from(json['comparison'] as Map)
      ..['previousNetSales'] = null;
    json['trend'] = (json['trend'] as List)
        .map(
          (row) =>
              Map<String, dynamic>.from(row as Map)..['orderAmount'] = null,
        )
        .toList();
    json['customerTop5'] = (json['customerTop5'] as List)
        .map((row) => Map<String, dynamic>.from(row as Map)..['amount'] = null)
        .toList();
    json['goodsTop5'] = (json['goodsTop5'] as List)
        .map((row) => Map<String, dynamic>.from(row as Map)..['amount'] = null)
        .toList();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: PerformancePage(service: _FakePerformanceService(json: json)),
      ),
    );
    await _pumpAsync(tester);

    await tester.scrollUntilVisible(
      find.byKey(const Key('performance-trend-chart')),
      200,
    );
    await _pumpAsync(tester);
    expect(find.text('月均 ¥—'), findsOneWidget);
    expect(find.text('最高 ¥—'), findsOneWidget);
    expect(find.text('月均 ¥0'), findsNothing);
    expect(find.textContaining('最高 10月'), findsNothing);
    expect(find.text('订单额 ¥— · 12 单'), findsOneWidget);
    expect(find.text('含逾期 ¥—'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('performance-tile-退货金额')),
        matching: find.text('¥—'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载失败展示重试，重试成功恢复数据', (tester) async {
    final service = _FakePerformanceService(
      error: DioException(
        requestOptions: RequestOptions(path: '/sales/app/performance/summary'),
        type: DioExceptionType.unknown,
        message: '网络异常',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: PerformancePage(service: service),
      ),
    );
    await _pumpAsync(tester);
    expect(find.text('网络异常'), findsOneWidget);
    service.error = null;
    await tester.tap(find.text('重试'));
    await _pumpAsync(tester);
    expect(find.text('¥318,200'), findsOneWidget);
  });
}

Future<void> _pumpAsync(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Map<String, dynamic> summaryJson({
  double? netSales = 318200,
  double? growthRate = 0.125,
  double? orderAmount = 465200,
  double? returnAmount = 15800,
  double? overdueArBalance = 22800,
  double? previousNetSales = 282800,
}) => {
  'period': 'MONTH',
  'periodStart': '2026-10-01',
  'periodEnd': '2026-10-31',
  'warehouseId': 'W1',
  'warehouseName': '华东中心仓',
  'orderAmount': orderAmount,
  'signedSales': 334000,
  'returnAmount': returnAmount,
  'netSales': netSales,
  'receiptAmount': 210800,
  'arBalance': 188600,
  'overdueArBalance': overdueArBalance,
  'comparison': {
    'previousStart': '2026-09-01',
    'previousEnd': '2026-09-30',
    'previousNetSales': previousNetSales,
    'growthRate': growthRate,
  },
  'trend': [
    {'month': '2026-05', 'orderAmount': 302000},
    {'month': '2026-06', 'orderAmount': 318800},
    {'month': '2026-07', 'orderAmount': 265400},
    {'month': '2026-08', 'orderAmount': 352600},
    {'month': '2026-09', 'orderAmount': 388100},
    {'month': '2026-10', 'orderAmount': orderAmount},
  ],
  'customerTop5': [
    {
      'customerCode': 'C001',
      'customerName': '张记便利店',
      'orderCount': 12,
      'amount': orderAmount,
    },
    {
      'customerCode': 'C002',
      'customerName': '李记超市',
      'orderCount': 8,
      'amount': 120000,
    },
  ],
  'goodsTop5': [
    {
      'goodsCode': 'G001',
      'goodsName': '可乐 500ml',
      'totalQty': 860,
      'amount': 120400,
    },
    {
      'goodsCode': 'G002',
      'goodsName': '矿泉水 550ml',
      'totalQty': 720,
      'amount': 64800,
    },
  ],
};

class _FakePerformanceService implements PerformanceService {
  Object? error;
  final List<String> periods = [];
  final Map<String, dynamic>? _json;

  _FakePerformanceService({this._json, this.error});

  @override
  Future<PerformanceSummary> summary({String period = 'MONTH'}) async {
    periods.add(period);
    if (error != null) throw error!;
    return PerformanceSummary.fromJson(_json ?? summaryJson());
  }
}

class _RecordedRequest {
  final String path;
  final dynamic data;
  const _RecordedRequest(this.path, this.data);
}

class _RecordingAdapter implements HttpClientAdapter {
  final List<Object> responses;
  final List<_RecordedRequest> requests = [];

  _RecordingAdapter(this.responses);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (responses.isEmpty) throw StateError('没有预置响应');
    requests.add(_RecordedRequest(options.path, options.data));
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
