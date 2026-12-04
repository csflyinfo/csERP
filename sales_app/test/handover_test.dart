import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/handover.dart';
import 'package:sales_app/models/handover_draft.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/handover_draft_store.dart';
import 'package:sales_app/services/handover_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/handover/handover_detail_page.dart';
import 'package:sales_app/ui/handover/handover_form_page.dart';
import 'package:sales_app/ui/handover/handovers_page.dart';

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

  test('交账模型使用整数分，非法精度和脱敏金额不猜成 0', () {
    expect(parseMoneyCents('3450.00'), 345000);
    expect(parseMoneyCents('-0.01'), -1);
    expect(parseMoneyCents('1.234'), isNull);
    expect(parseMoneyCents(null), isNull);
    final record = HandoverRecord.fromJson(handoverJson());
    expect(record.expectedAmountCents, 345000);
    expect(record.actualAmountCents, 345000);
    expect(record.differenceAmountCents, 0);
    expect(record.receipts.single.amountCents, 345000);
    expect(
      record.receipts.single.allocations.single.allocatedAmountCents,
      345000,
    );
    expect(moneyCentsText(-1), '-0.01');
  });

  test('交账服务发送稳定幂等键、两位小数和真实筛选详情参数', () async {
    final adapter = _RecordingAdapter([
      candidatesJson(),
      handoverJson(),
      handoverPageJson(),
      handoverJson(status: 'APPROVED'),
    ]);
    ApiService.instance.dio.httpClientAdapter = adapter;
    final service = HandoverService(ApiService.instance);
    expect((await service.candidates()).records, hasLength(2));
    final created = await service.create(
      clientRequestId: 'REQ-HANDOVER-1',
      receiptIds: const ['R1', 'R2'],
      actualAmountCents: 345000,
      remark: '今日现金',
    );
    expect(created.handoverNo, 'JZ20261030001');
    await service.page(pageNo: 2, status: 'DIFFERENCE');
    await service.detail('JZ20261030001');
    expect(adapter.requests.map((row) => row.path), [
      '/sales/app/handover/candidates',
      '/sales/app/handover/create',
      '/sales/app/handover/page',
      '/sales/app/handover/detail',
    ]);
    expect(adapter.requests[1].data, {
      'clientRequestId': 'REQ-HANDOVER-1',
      'receiptIds': ['R1', 'R2'],
      'actualAmount': '3450.00',
      'remark': '今日现金',
    });
    expect(adapter.requests[2].data, {
      'pageNo': 2,
      'pageSize': 20,
      'filters': {'status': 'DIFFERENCE'},
    });
    expect(adapter.requests[3].data, {'handoverNo': 'JZ20261030001'});
  });

  testWidgets('屏19选择、动态全额和差异联动，成功后清除同一幂等草稿', (tester) async {
    final service = _FakeHandoverService();
    final store = _FakeDraftStore();
    HandoverRecord? success;
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoverFormPage(
          service: service,
          draftStore: store,
          onSuccess: (result) => success = result,
        ),
      ),
    );
    await _pumpAsync(tester);
    expect(find.text('应交现金 · 2 笔'), findsOneWidget);
    expect(find.byKey(const Key('handover-expected-amount')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const Key('handover-expected-amount')))
          .data,
      '¥3,450.00',
    );

    await tester.tap(find.byKey(const Key('handover-receipt-R2')));
    await tester.pump();
    expect(
      tester
          .widget<Text>(find.byKey(const Key('handover-expected-amount')))
          .data,
      '¥3,200.00',
    );
    await _scrollTo(tester, const Key('handover-full-amount'));
    expect(
      tester.widget<Text>(find.byKey(const Key('handover-difference'))).data,
      '¥250.00',
    );
    await tester.tap(find.byKey(const Key('handover-full-amount')));
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const Key('handover-difference'))).data,
      '¥0.00',
    );
    await tester.enterText(
      find.byKey(const Key('handover-actual-amount')),
      '3199.99',
    );
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const Key('handover-difference'))).data,
      '− ¥0.01',
    );
    expect(find.textContaining('差异单不会自动核销'), findsWidgets);
    await tester.tap(find.byKey(const Key('handover-full-amount')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('handover-submit')));
    await _pumpAsync(tester);

    expect(success?.handoverNo, 'JZ20261030001');
    expect(service.lastCreate?['receiptIds'], ['R1']);
    expect(service.lastCreate?['actualAmountCents'], 320000);
    expect(service.lastCreate?['clientRequestId'], isNotEmpty);
    expect(
      store.savedRequestIds,
      contains(service.lastCreate?['clientRequestId']),
    );
    expect(store.clearedRequestIds, [service.lastCreate?['clientRequestId']]);
    expect(store.draft, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交冲突保留原键和选择，不把失败伪装成交账成功', (tester) async {
    final store = _FakeDraftStore(
      HandoverDraft(
        clientRequestId: 'REQ-HANDOVER-CONFLICT',
        receiptIds: const ['R1', 'R2'],
        actualAmountCents: 345000,
      ),
    );
    final service = _FakeHandoverService(
      createError: DioException(
        requestOptions: RequestOptions(path: '/sales/app/handover/create'),
        type: DioExceptionType.unknown,
        message: '请求内容不一致：同键不同载荷',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoverFormPage(service: service, draftStore: store),
      ),
    );
    await _pumpAsync(tester);
    await tester.tap(find.byKey(const Key('handover-submit')));
    await _pumpAsync(tester);
    expect(service.lastCreate?['clientRequestId'], 'REQ-HANDOVER-CONFLICT');
    expect(store.draft?.clientRequestId, 'REQ-HANDOVER-CONFLICT');
    expect(store.draft?.receiptIds, ['R1', 'R2']);
    expect(store.clearedRequestIds, isEmpty);
    expect(find.textContaining('不代表交账成功'), findsOneWidget);
  });

  testWidgets('恢复草稿含失效收款时拒绝换载荷重提，须显式重建草稿', (tester) async {
    final store = _FakeDraftStore(
      HandoverDraft(
        clientRequestId: 'REQ-HANDOVER-STALE',
        receiptIds: const ['R1', 'GONE'],
        actualAmountCents: 345000,
      ),
    );
    final service = _FakeHandoverService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoverFormPage(service: service, draftStore: store),
      ),
    );
    await _pumpAsync(tester);
    await tester.tap(find.byKey(const Key('handover-submit')));
    await _pumpAsync(tester);
    expect(service.lastCreate, isNull);
    expect(find.textContaining('不能沿用原幂等键'), findsOneWidget);
    await _scrollTo(tester, const Key('handover-reset-draft'));
    await tester.tap(find.byKey(const Key('handover-reset-draft')));
    await tester.pump();
    expect(store.draft?.clientRequestId, isNot('REQ-HANDOVER-STALE'));
    expect(store.draft?.receiptIds, ['R1', 'R2']);
  });

  testWidgets('屏20按差异筛选并打开真实记录，屏21展示确认与定向核销事实', (tester) async {
    final service = _FakeHandoverService();
    HandoverRecord? opened;
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoversPage(
          service: service,
          onOpen: (record) => opened = record,
        ),
      ),
    );
    await _pumpAsync(tester);
    expect(find.text('JZ20261030001'), findsOneWidget);
    expect(find.text('JZ20261028001'), findsOneWidget);
    await tester.drag(
      find.byKey(const Key('handovers-status-tabs')),
      const Offset(-180, 0),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('handovers-status-DIFFERENCE')));
    await _pumpAsync(tester);
    expect(service.pageStatuses, ['', 'DIFFERENCE']);
    expect(find.text('JZ20261026001'), findsOneWidget);
    expect(find.text('有差异 · 待处理'), findsOneWidget);
    await tester.tap(find.byKey(const Key('handover-row-JZ20261026001')));
    expect(opened?.handoverNo, 'JZ20261026001');

    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoverDetailPage(
          handoverNo: 'JZ20261028001',
          service: _FakeHandoverService(),
        ),
      ),
    );
    await _pumpAsync(tester);
    expect(find.text('财务已确认，收款已定向核销'), findsOneWidget);
    await _scrollTo(tester, const Key('handover-detail-note'));
    expect(find.textContaining('应收锁已解除'), findsOneWidget);
    expect(find.textContaining('已定向核销 AR1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('屏20下一页失败后保持稳定错误，只有显式重试才恢复', (tester) async {
    final service = _FakePagedHandoverService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoversPage(service: service, onOpen: (_) {}),
      ),
    );
    await _pumpAsync(tester);
    expect(service.pageRequests, [1]);

    await tester.drag(
      find.byKey(const Key('handovers-scroll')),
      const Offset(0, -10000),
    );
    await _pumpAsync(tester);

    expect(service.pageRequests, [1, 2], reason: '失败后不得由滚动监听自动重发');
    expect(find.text('重试加载下一页'), findsOneWidget);

    await tester.tap(find.text('重试加载下一页'));
    await _pumpAsync(tester);
    expect(service.pageRequests, [1, 2, 2]);
    expect(find.byKey(const Key('handover-row-JZ-PAGE-21')), findsOneWidget);
    expect(find.text('重试加载下一页'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('屏20列表说明不把历史驳回固定解释为当前仍锁应收', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoversPage(service: _FakeHandoverService(), onOpen: (_) {}),
      ),
    );
    await _pumpAsync(tester);

    expect(find.textContaining('后续核销与应收锁状态以交账详情逐笔回读为准'), findsOneWidget);
    expect(find.textContaining('应收仍保持【结算中】'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧驳回单中的收款后续核销后，不再误报应收仍锁定', (tester) async {
    final json = handoverJson(
      no: 'JZ-OLD',
      status: 'REJECTED',
      expected: '0.20',
      actual: '0.19',
      difference: '-0.01',
    );
    json['statusText'] = '已驳回';
    json['rejectReason'] = '金额不符';
    json['receipts'] = [
      {
        ...receiptJson(amount: '0.20'),
        'status': 'RECONCILED',
        'statusText': '已核销',
        'auditStatus': 'APPROVED',
        'currentHandoverNo': 'JZ-NEW',
      },
    ];
    final record = HandoverRecord.fromJson(json);
    expect(record.receipts.single.currentHandoverNo, 'JZ-NEW');

    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoverDetailPage(handoverNo: 'JZ-OLD', initial: record),
      ),
    );
    await _pumpAsync(tester);

    expect(find.textContaining('后续交账 JZ-NEW 已核销'), findsOneWidget);
    await _scrollTo(tester, const Key('handover-detail-note'));
    expect(find.textContaining('应收锁已解除'), findsOneWidget);
    expect(find.textContaining('应收仍锁定'), findsNothing);
    expect(find.textContaining('应收仍保持【结算中】'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpAsync(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _scrollTo(WidgetTester tester, Key key) async {
  await tester.scrollUntilVisible(
    find.byKey(key, skipOffstage: false),
    260,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pump();
}

Map<String, dynamic> candidatesJson() => {
  'records': [
    receiptJson(id: 'R1', no: 'RC20261030005', amount: '3200.00'),
    receiptJson(id: 'R2', no: 'RC20261030004', amount: '250.00'),
  ],
  'count': 2,
  'expectedAmount': '3450.00',
};

Map<String, dynamic> receiptJson({
  String id = 'R1',
  String no = 'RC20261030005',
  String? amount = '3450.00',
}) => {
  'receiptId': id,
  'receiptNo': no,
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'amount': amount,
  'status': 'PENDING_HANDOVER_CONFIRM',
  'statusText': '已交账·待财务确认',
  'auditStatus': 'PENDING',
  'fundAccountName': '业务员现金（本人）',
  'createdAt': '2026-10-30T10:02:00',
  'arNos': ['AR1'],
  'allocations': [
    {'arNo': 'AR1', 'sourceBill': 'FH1', 'allocatedAmount': amount},
  ],
};

Map<String, dynamic> handoverJson({
  String no = 'JZ20261030001',
  String status = 'PENDING_CONFIRM',
  String expected = '3450.00',
  String actual = '3450.00',
  String difference = '0.00',
}) => {
  'handoverId': 'H1',
  'handoverNo': no,
  'employeeId': 'E1',
  'salesmanCode': 'S001',
  'salesmanName': '张三',
  'warehouseId': 'W1',
  'warehouseName': '华东仓',
  'expectedAmount': expected,
  'actualAmount': actual,
  'differenceAmount': difference,
  'hasDifference': difference != '0.00',
  'receiptCount': 1,
  'status': status,
  'statusText': status == 'APPROVED' ? '已确认' : '待财务确认',
  'submittedAt': '2026-10-30T10:30:00',
  'confirmedAt': status == 'APPROVED' ? '2026-10-30T11:00:00' : null,
  'confirmedBy': status == 'APPROVED' ? '财务' : null,
  'receipts': [receiptJson(amount: actual)],
  'history': [
    {
      'action': 'SUBMIT',
      'operatorName': '张三',
      'createdAt': '2026-10-30T10:30:00',
    },
    if (status == 'APPROVED')
      {
        'action': 'CONFIRM',
        'operatorName': '财务',
        'createdAt': '2026-10-30T11:00:00',
      },
  ],
};

Map<String, dynamic> handoverPageJson({String status = ''}) {
  final records = status == 'DIFFERENCE'
      ? [
          handoverJson(
            no: 'JZ20261026001',
            actual: '3430.00',
            difference: '-20.00',
          ),
        ]
      : [handoverJson(), handoverJson(no: 'JZ20261028001', status: 'APPROVED')];
  return {
    'records': records,
    'pageNo': 1,
    'pageSize': 20,
    'total': records.length,
    'summary': {'all': 3, 'PENDING_CONFIRM': 2, 'APPROVED': 1, 'DIFFERENCE': 1},
  };
}

class _FakeDraftStore extends HandoverDraftStore {
  HandoverDraft? draft;
  final savedRequestIds = <String>[];
  final clearedRequestIds = <String>[];

  _FakeDraftStore([this.draft]);

  @override
  Future<HandoverDraft?> load() async => draft;

  @override
  Future<void> save(HandoverDraft value) async {
    draft = value;
    savedRequestIds.add(value.clientRequestId);
  }

  @override
  Future<void> clear(String clientRequestId) async {
    clearedRequestIds.add(clientRequestId);
    if (draft?.clientRequestId == clientRequestId) draft = null;
  }
}

class _FakePagedHandoverService extends _FakeHandoverService {
  final pageRequests = <int>[];
  bool _failNextPage = true;

  @override
  Future<HandoverPageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
  }) async {
    pageRequests.add(pageNo);
    if (pageNo == 2 && _failNextPage) {
      _failNextPage = false;
      throw DioException(
        requestOptions: RequestOptions(path: '/sales/app/handover/page'),
        type: DioExceptionType.connectionError,
      );
    }
    final records = pageNo == 1
        ? List.generate(
            20,
            (index) => handoverJson(
              no: 'JZ-PAGE-${(index + 1).toString().padLeft(2, '0')}',
            ),
          )
        : [handoverJson(no: 'JZ-PAGE-21')];
    return HandoverPageData.fromJson({
      'records': records,
      'pageNo': pageNo,
      'pageSize': 20,
      'total': 21,
      'summary': const {
        'all': 21,
        'PENDING_CONFIRM': 21,
        'APPROVED': 0,
        'DIFFERENCE': 0,
      },
    });
  }
}

class _FakeHandoverService implements HandoverService {
  final Object? createError;
  Map<String, dynamic>? lastCreate;
  final pageStatuses = <String>[];

  _FakeHandoverService({this.createError});

  @override
  Future<HandoverCandidates> candidates() async =>
      HandoverCandidates.fromJson(candidatesJson());

  @override
  Future<HandoverRecord> create({
    required String clientRequestId,
    required List<String> receiptIds,
    required int actualAmountCents,
    required String remark,
  }) async {
    lastCreate = {
      'clientRequestId': clientRequestId,
      'receiptIds': receiptIds,
      'actualAmountCents': actualAmountCents,
      'remark': remark,
    };
    if (createError != null) throw createError!;
    return HandoverRecord.fromJson(handoverJson());
  }

  @override
  Future<HandoverPageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
  }) async {
    pageStatuses.add(status);
    return HandoverPageData.fromJson(handoverPageJson(status: status));
  }

  @override
  Future<HandoverRecord> detail(String handoverNo) async =>
      HandoverRecord.fromJson(handoverJson(no: handoverNo, status: 'APPROVED'));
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
