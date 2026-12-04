import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/receivable.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/receivable_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/receipt/receivables_page.dart';
import 'package:sales_app/widgets/app_button.dart';

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(360, 740);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  });
  tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

  group('应收模型与真实请求', () {
    test('锁状态、金额空值和汇总按类型解析', () {
      final page = ReceivablePageData.fromJson(receivablePageJson());
      expect(page.records, hasLength(3));
      expect(page.summary.totalUnreceived, 19200);
      expect(page.summary.overdueCount, 1);
      expect(page.records[0].selectable, isTrue);
      expect(page.records[0].settleStatus, 'NORMAL');
      expect(page.records[1].settling, isTrue);
      expect(page.records[1].settlingReceiptNo, 'SK-LOCK-1');
      expect(page.records[1].selectable, isFalse);
      expect(page.records[1].disabledReason, contains('不能重复收款'));
      expect(page.records[2].unreceivedAmount, isNull);
    });

    test('缺失嵌套集合使用安全默认值', () {
      final page = ReceivablePageData.fromJson(const {
        'records': null,
        'summary': null,
      });
      expect(page.records, isEmpty);
      expect(page.summary.receivableCount, 0);
      expect(page.summary.totalUnreceived, isNull);
    });

    test('分页、客户、关键字和仅逾期条件发送到真实端点', () async {
      final adapter = _RecordingAdapter([receivablePageJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = ReceivableService(ApiService.instance);
      final result = await service.page(
        customerCode: 'C1',
        pageNo: 2,
        pageSize: 20,
        keyword: ' AR1 ',
        overdueOnly: true,
      );
      expect(result.records.first.arNo, 'AR20260925003');
      expect(adapter.requests.single.path, '/sales/app/ar/page');
      expect(adapter.requests.single.body, {
        'pageNo': 2,
        'pageSize': 20,
        'filters': {
          'customerCode': 'C1',
          'keyword': 'AR1',
          'overdueOnly': true,
        },
      });
    });

    test('非 Map 响应抛出格式异常', () {
      final adapter = _RecordingAdapter(['bad']);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = ReceivableService(ApiService.instance);
      expect(
        () => service.page(customerCode: 'C1', pageNo: 1),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('待收应收页面', () {
    testWidgets('真实汇总、锁单置灰、正常单勾选和已选金额联动', (tester) async {
      await _pumpReceivables(tester);

      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('¥19,200.00'), findsOneWidget);
      expect(find.text('结算中'), findsOneWidget);
      expect(find.textContaining('SK-LOCK-1'), findsOneWidget);
      expect(find.text('¥0.00'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('ar-row-AR20260925003')));
      await tester.tap(find.byKey(const Key('ar-row-AR20260925003')));
      await tester.pump();
      expect(find.text('已选 1 笔 · 未收'), findsOneWidget);
      expect(find.text('¥3,200.00'), findsWidgets);

      await tester.ensureVisible(find.byKey(const Key('ar-row-AR20261012006')));
      await tester.tap(find.byKey(const Key('ar-row-AR20261012006')));
      await tester.pump();
      expect(find.text('已选 1 笔 · 未收'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('receivables-next')))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('全选已加载只选可选单，不选 SETTLING 或空金额单', (tester) async {
      await _pumpReceivables(tester);
      await tester.tap(find.byKey(const Key('receivables-select-all')));
      await tester.pump();

      // AR1 可选，AR2 锁定，AR3 虽可选但金额脱敏；合计必须显示 — 而非漏算后伪造金额。
      expect(find.text('已选 2 笔 · 未收'), findsOneWidget);
      expect(find.text('¥—'), findsWidgets);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(find.byIcon(Icons.check_box), findsNWidgets(2));
    });

    testWidgets('关键字和仅逾期筛选重新请求并清空旧选择', (tester) async {
      final adapter = await _pumpReceivables(
        tester,
        extraResponses: [receivablePageJson(), receivablePageJson()],
      );
      await tester.tap(find.byKey(const Key('receivables-select-all')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('receivables-keyword')),
        'AR1',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(adapter.requests[1].body['filters'], {
        'customerCode': 'C1',
        'keyword': 'AR1',
      });
      expect(find.text('已选 0 笔 · 未收'), findsOneWidget);

      await tester.tap(find.byKey(const Key('receivables-overdue-only')));
      await tester.pumpAndSettle();
      expect(adapter.requests[2].body['filters'], {
        'customerCode': 'C1',
        'keyword': 'AR1',
        'overdueOnly': true,
      });
    });

    testWidgets('滚动触发第二页真实追加，首屏失败可重试', (tester) async {
      final second = {
        ...receivablePageJson(),
        'records': [receivableJson(arNo: 'AR-PAGE-2', selectable: true)],
        'pageNo': 2,
        'total': 4,
      };
      final adapter = _RecordingAdapter([
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/ar/page'),
          type: DioExceptionType.unknown,
          message: '测试应收网络异常',
        ),
        {...receivablePageJson(), 'total': 4},
        second,
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceivablesPage(
            customerCode: 'C1',
            service: ReceivableService(ApiService.instance),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('测试应收网络异常'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const Key('receivables-scroll')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();

      expect(adapter.requests.last.body['pageNo'], 2);
      expect(find.text('AR-PAGE-2'), findsOneWidget);
    });

    testWidgets('客户码支持 HID/手工输入并经真实接口重新定位应收', (tester) async {
      final adapter = await _pumpReceivables(
        tester,
        extraResponses: [receivablePageJson()],
      );
      await tester.tap(find.byKey(const Key('receivables-scan-customer')));
      await tester.pumpAndSettle();
      expect(find.text('扫描客户码'), findsOneWidget);
      expect(find.textContaining('当前版本不调用相机'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('customer-code-scan-input')),
        ' C1 ',
      );
      await tester.tap(find.byKey(const Key('customer-code-scan-submit')));
      await tester.pumpAndSettle();

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.body['filters'], {'customerCode': 'C1'});
      expect(find.text('扫描客户码'), findsNothing);
      expect(find.text('张记便利店'), findsOneWidget);
    });

    testWidgets('客户码核验失败保留弹层并显示真实错误', (tester) async {
      await _pumpReceivables(
        tester,
        extraResponses: [
          DioException(
            requestOptions: RequestOptions(path: '/sales/app/ar/page'),
            type: DioExceptionType.unknown,
            message: '客户不存在或不属于当前业务员',
          ),
        ],
      );
      await tester.tap(find.byKey(const Key('receivables-scan-customer')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('customer-code-scan-input')),
        'C-NOT-MINE',
      );
      await tester.tap(find.byKey(const Key('customer-code-scan-submit')));
      await tester.pumpAndSettle();

      expect(find.text('扫描客户码'), findsOneWidget);
      expect(find.textContaining('客户不存在或不属于当前业务员'), findsOneWidget);
    });
  });
}

Future<_RecordingAdapter> _pumpReceivables(
  WidgetTester tester, {
  List<Object>? extraResponses,
}) async {
  final adapter = _RecordingAdapter([receivablePageJson(), ...?extraResponses]);
  ApiService.instance.dio.httpClientAdapter = adapter;
  await tester.pumpWidget(
    MaterialApp(
      theme: SalesTheme.light,
      home: ReceivablesPage(
        customerCode: 'C1',
        service: ReceivableService(ApiService.instance),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

Map<String, dynamic> receivableJson({
  required String arNo,
  String settleStatus = 'NORMAL',
  String? settlingReceiptNo,
  bool settling = false,
  bool selectable = true,
  Object? unreceivedAmount = '3200.00',
  bool overdue = false,
  int overdueDays = 0,
  String disabledReason = '',
}) => {
  'arId': arNo,
  'arNo': arNo,
  'sourceBill': 'FH-$arNo',
  'arAmount': unreceivedAmount,
  'receivedAmount': '0.00',
  'unreceivedAmount': unreceivedAmount,
  'dueDate': overdue ? '2026-09-26' : '2026-11-10',
  'billDate': overdue ? '2026-09-25' : '2026-10-12',
  'overdue': overdue,
  'overdueDays': overdueDays,
  'settleStatus': settleStatus,
  'settlingReceiptNo': settlingReceiptNo,
  'settling': settling,
  'selectable': selectable,
  'disabledReason': disabledReason,
};

Map<String, dynamic> receivablePageJson() => {
  'records': [
    receivableJson(arNo: 'AR20260925003', overdue: true, overdueDays: 35),
    receivableJson(
      arNo: 'AR20261012006',
      unreceivedAmount: '6000.00',
      settleStatus: 'SETTLING',
      settlingReceiptNo: 'SK-LOCK-1',
      settling: true,
      selectable: false,
      disabledReason: '该应收正在由收款单 SK-LOCK-1 结算，不能重复收款',
    ),
    receivableJson(arNo: 'AR20261028002', unreceivedAmount: null),
  ],
  'pageNo': 1,
  'pageSize': 20,
  'total': 3,
  'summary': {
    'customerCode': 'C1',
    'customerName': '张记便利店',
    'contactName': '张老板',
    'warehouseName': '华东中心仓',
    'receivableCount': 3,
    'totalUnreceived': '19200.00',
    'overdueCount': 1,
    'overdueAmount': '3200.00',
    'partialAmounts': false,
  },
};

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
