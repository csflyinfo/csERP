import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/return.dart';
import 'package:sales_app/models/return_bill_draft.dart';
import 'package:sales_app/models/return_draft.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/return_bill_draft_store.dart';
import 'package:sales_app/services/return_draft_store.dart';
import 'package:sales_app/services/return_service.dart';
import 'package:sales_app/state/return_session.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/return/return_bill_form_page.dart';
import 'package:sales_app/ui/return/return_detail_page.dart';
import 'package:sales_app/ui/return/return_goods_confirm_page.dart';
import 'package:sales_app/ui/return/return_goods_page.dart';
import 'package:sales_app/ui/return/return_list_page.dart';
import 'package:sales_app/ui/return/return_records_page.dart';
import 'package:sales_app/widgets/app_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------- 响应构造 ----------

Map<String, dynamic> outboundRow({
  String no = 'SO20261030001',
  bool canReturn = true,
  String disabledReason = '',
  int ageDays = 3,
}) => {
  'outboundNo': no,
  'billDate': '2026-10-30',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'warehouse': '华东中心仓',
  'totalAmount': '360.00',
  'goodsSummary': '农夫山泉 等 2 项',
  'itemCount': '2',
  'canReturn': canReturn,
  'disabledReason': disabledReason,
  'sourceAgeDays': '$ageDays',
};

Map<String, dynamic> outboundPageJson(
  List<Map<String, dynamic>> records, {
  int pageNo = 1,
  int total = 1,
}) => {'records': records, 'pageNo': pageNo, 'pageSize': 20, 'total': total};

Map<String, dynamic> outboundItem({
  String id = 'OD1',
  String code = 'G1',
  String name = '农夫山泉 550ml*24',
  double? price = 36,
  double returnable = 2,
}) => {
  'sourceDetailId': id,
  'goodsCode': code,
  'goodsName': name,
  'spec': '550ml*24',
  'unitName': '箱',
  'unitLevel': '1',
  'convertQty': '24',
  'originalQty': '3',
  'returnedQty': '1',
  'returnableQty': '$returnable',
  'price': price,
  'amount': price == null ? null : '${price * 2}',
  'batchNo': 'B01',
  'productionDate': '2026-10-01',
};

Map<String, dynamic> outboundDetailJson({
  List<Map<String, dynamic>>? items,
  int ageDays = 3,
}) => {
  'outboundNo': 'SO20261030001',
  'billDate': '2026-10-30',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'warehouse': '华东中心仓',
  'totalAmount': '360.00',
  'sourceAgeDays': '$ageDays',
  'items': items ?? [outboundItem()],
};

Map<String, dynamic> returnGoodsRow({
  String code = 'G1',
  String name = '农夫山泉 550ml*24',
  double? price = 36,
  bool twoUnits = false,
}) => {
  'goodsCode': code,
  'goodsName': name,
  'spec': '550ml*24',
  'barcode': '69001',
  'categoryCode': 'CAT1',
  'categoryName': '饮料',
  'brand': '农夫山泉',
  'stockDisplay': '库存 62 箱',
  'units': [
    {
      'unitLevel': '1',
      'unitName': '箱',
      'convertQty': '24',
      'price': price,
      'barcode': '69001',
    },
    if (twoUnits)
      {
        'unitLevel': '2',
        'unitName': '瓶',
        'convertQty': '1',
        'price': '1.5',
        'barcode': '6900101',
      },
  ],
};

Map<String, dynamic> goodsPageJson(
  List<Map<String, dynamic>> records, {
  int pageNo = 1,
  int total = 1,
}) => {'records': records, 'pageNo': pageNo, 'pageSize': 20, 'total': total};

Map<String, dynamic> returnRow({
  String applyNo = 'RT20261101001',
  String status = 'PENDING',
  String mode = 'BY_BILL',
}) => {
  'applyNo': applyNo,
  'returnMode': mode,
  'status': status,
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'qty': '2',
  'amount': '72',
  'returnQty': null,
  'returnAmount': null,
  'inboundQty': null,
  'inboundAmount': null,
  'createdAt': '2026-11-01T10:00:00',
  'exceptionFlag': false,
  'exceptionReason': '',
};

Map<String, dynamic> recordsPageJson(
  List<Map<String, dynamic>> records, {
  int pageNo = 1,
  int total = 1,
  Map<String, int> statusCounts = const {'PENDING': 2, 'APPROVED': 1},
}) => {
  'records': records,
  'pageNo': pageNo,
  'pageSize': 20,
  'total': total,
  'summary': {'statusCounts': statusCounts},
};

Map<String, dynamic> returnDetailJson({
  String status = 'PENDING',
  List<Map<String, dynamic>>? allowedActions,
  String mode = 'BY_BILL',
  double? amount = 72,
  String priceAdjustReason = '',
}) => {
  'applyNo': 'RT20261101001',
  'returnMode': mode,
  'status': status,
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'qty': '2',
  'amount': amount,
  'returnQty': null,
  'returnAmount': null,
  'inboundQty': null,
  'inboundAmount': null,
  'createdAt': '2026-11-01T10:00:00',
  'exceptionFlag': false,
  'exceptionReason': '',
  'warehouse': '华东中心仓',
  'returnReason': '临期',
  'remark': '请尽快处理',
  'sourceOutboundNo': 'SO20261030001',
  'creatorName': '张建国',
  'creatorCode': 'YG1024',
  'items': [
    {
      'sourceDetailId': 'OD1',
      'goodsCode': 'G1',
      'goodsName': '农夫山泉 550ml*24',
      'spec': '550ml*24',
      'unitName': '箱',
      'unitLevel': '1',
      'qty': '2',
      'price': '36',
      'amount': '72',
      'lineReason': '',
      'priceAdjustReason': priceAdjustReason,
      'batchNo': 'B01',
      'productionDate': '2026-10-01',
    },
  ],
  'timeline': [
    {
      'code': 'CREATE',
      'title': '提交申请',
      'subtitle': '张建国',
      'time': '2026-11-01 10:00',
      'state': 'done',
    },
    {
      'code': 'APPROVE',
      'title': '审核通过',
      'subtitle': '李主管',
      'time': '',
      'state': 'pending',
    },
  ],
  'allowedActions':
      allowedActions ??
      [
        {'code': 'CANCEL', 'enabled': true, 'reason': ''},
      ],
};

// ---------- 测试工具 ----------

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    await ReturnSession.instance.abandon();
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
  });

  /// 加高测试画布：退货各屏内容较长，避免 ListView 懒构建导致
  /// 底部卡片（预计退款/合计/说明）不在树中。
  Future<void> pumpApp(WidgetTester tester, GoRouter router) async {
    await TestWidgetsFlutterBinding.instance.setSurfaceSize(
      const Size(800, 2000),
    );
    addTearDown(() async {
      await TestWidgetsFlutterBinding.instance.setSurfaceSize(null);
    });
    await tester.pumpWidget(
      MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
    );
  }

  ReturnService newService() => ReturnService(ApiService.instance);

  group('屏22 选择来源发货单', () {
    GoRouter listRouter({ReturnEntryCustomer? entry}) => GoRouter(
      initialLocation: '/returns',
      routes: [
        GoRoute(
          path: '/returns',
          builder: (context, state) =>
              ReturnListPage(service: newService(), entry: entry),
        ),
        GoRoute(
          path: '/return/by-order/:outboundNo',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('按单表单占位'))),
        ),
        GoRoute(
          path: '/return/records',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('进度占位'))),
        ),
        GoRoute(
          path: '/return/goods',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('按品占位'))),
        ),
        GoRoute(
          path: '/return/customer',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('选客占位'))),
        ),
      ],
    );

    Future<_RecordingAdapter> pumpList(
      WidgetTester tester, {
      ReturnEntryCustomer? entry,
      required List<Object> responses,
    }) async {
      final adapter = _RecordingAdapter(responses);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, listRouter(entry: entry));
      await tester.pumpAndSettle();
      return adapter;
    }

    const entry = ReturnEntryCustomer(
      customerCode: 'C1',
      customerName: '张记便利店',
      customerLevel: 'A',
    );

    testWidgets('客户360直达：按客户过滤的可退/不可退单与清晰禁用原因', (tester) async {
      final adapter = await pumpList(
        tester,
        entry: entry,
        responses: [
          outboundPageJson([
            outboundRow(no: 'SO1'),
            outboundRow(no: 'SO2', canReturn: false, disabledReason: '已全部退完'),
            outboundRow(
              no: 'SO3',
              canReturn: false,
              ageDays: 31,
              disabledReason: '已超30天退货窗口',
            ),
          ], total: 3),
        ],
      );

      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('可退 2 项'), findsOneWidget);
      expect(find.text('已全部退完'), findsOneWidget);
      expect(find.text('超期'), findsOneWidget);
      // 真实请求带客户过滤
      final req = adapter.requests.first;
      expect(req.path, '/sales/app/return/outbound/page');
      expect(req.body['customerCode'], 'C1');
      expect(req.body['pageNo'], 1);

      // 可退单点击 → 屏23
      await tester.tap(find.byKey(const Key('return-outbound-SO1')));
      await tester.pumpAndSettle();
      expect(find.text('按单表单占位'), findsOneWidget);
    });

    testWidgets('不可退单不可点击进入表单', (tester) async {
      await pumpList(
        tester,
        entry: entry,
        responses: [
          outboundPageJson([
            outboundRow(no: 'SO2', canReturn: false, disabledReason: '全部退完'),
          ], total: 1),
        ],
      );

      await tester.tap(find.byKey(const Key('return-outbound-SO2')));
      await tester.pumpAndSettle();
      expect(find.text('按单表单占位'), findsNothing);
      expect(find.text('全部退完'), findsOneWidget);
    });

    testWidgets('进度入口 → 退货进度页', (tester) async {
      await pumpList(
        tester,
        entry: entry,
        responses: [
          outboundPageJson([outboundRow()], total: 1),
        ],
      );
      await tester.tap(find.byKey(const Key('return-progress-entry')));
      await tester.pumpAndSettle();
      expect(find.text('进度占位'), findsOneWidget);
    });

    testWidgets('按品切换：独立退货会话启动并进选品页', (tester) async {
      await pumpList(
        tester,
        entry: entry,
        responses: [
          outboundPageJson([outboundRow()], total: 1),
        ],
      );

      await tester.tap(find.byKey(const Key('return-mode-GOODS')));
      await tester.pumpAndSettle();

      expect(find.text('按品占位'), findsOneWidget);
      expect(ReturnSession.instance.active, isTrue);
      expect(ReturnSession.instance.customerCode, 'C1');
      expect(ReturnSession.instance.customerName, '张记便利店');
    });

    testWidgets('无客户：先选客户再加载发货单', (tester) async {
      final adapter = _RecordingAdapter([
        outboundPageJson([outboundRow()], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, listRouter(entry: null));
      await tester.pumpAndSettle();

      // 未选客户：不请求发货单，显示选择卡片
      expect(adapter.requests, isEmpty);
      expect(find.byKey(const Key('return-customer-empty')), findsOneWidget);

      // 点卡片进真实客户选择页
      await tester.tap(find.byKey(const Key('return-customer-empty')));
      await tester.pumpAndSettle();
      expect(find.text('选客占位'), findsOneWidget);
    });

    testWidgets('首屏失败可重试；空态展示', (tester) async {
      final adapter = _RecordingAdapter([
        DioException(
          requestOptions: RequestOptions(
            path: '/sales/app/return/outbound/page',
          ),
          type: DioExceptionType.unknown,
          message: '测试网络异常',
        ),
        outboundPageJson([outboundRow()], total: 1),
        outboundPageJson([], total: 0),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, listRouter(entry: entry));
      await tester.pumpAndSettle();
      expect(find.text('测试网络异常'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('可退 2 项'), findsOneWidget);
    });

    testWidgets('真实分页：加载更多发第 2 页请求', (tester) async {
      final adapter = await pumpList(
        tester,
        entry: entry,
        responses: [
          outboundPageJson([outboundRow(no: 'SO1')], pageNo: 1, total: 25),
          outboundPageJson([outboundRow(no: 'SO2')], pageNo: 2, total: 25),
        ],
      );

      expect(find.text('已加载全部 25 张发货单'), findsNothing);
      await tester.tap(find.byKey(const Key('return-outbound-load-more')));
      await tester.pumpAndSettle();

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.body['pageNo'], 2);
      expect(find.text('SO2'), findsOneWidget);
    });
  });

  group('屏23 按单退货表单', () {
    GoRouter billRouter() => GoRouter(
      initialLocation: '/return/by-order/SO20261030001',
      routes: [
        GoRoute(
          path: '/return/by-order/:outboundNo',
          builder: (context, state) => ReturnBillFormPage(
            service: newService(),
            outboundNo: state.pathParameters['outboundNo'] ?? '',
          ),
        ),
        GoRoute(
          path: '/return/:applyNo',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('详情占位'))),
        ),
      ],
    );

    Future<_RecordingAdapter> pumpBill(
      WidgetTester tester, {
      List<Object>? responses,
      Map<String, dynamic>? detail,
    }) async {
      await ReturnBillDraftStore.instance.loadFromDisk();
      final adapter = _RecordingAdapter([
        detail ?? outboundDetailJson(),
        ...?responses,
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, billRouter());
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('渲染来源明细与整数分预计退款，步进限制在可退量内', (tester) async {
      await pumpBill(
        tester,
        detail: outboundDetailJson(
          items: [
            outboundItem(id: 'OD1', price: 36, returnable: 2),
            outboundItem(id: 'OD2', code: 'G9', price: null, returnable: 5),
          ],
        ),
      );

      expect(find.text('SO20261030001'), findsOneWidget);
      expect(find.text('可退 2箱'), findsWidgets);
      // 初始 0 数量：预计退款 —
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '—',
      );

      // OD1 +1 → 36.00（整数分 3600）
      await tester.tap(find.byKey(const Key('return-bill-plus-OD1')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '¥36.00',
      );
      await tester.tap(find.byKey(const Key('return-bill-plus-OD1')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '¥72.00',
      );
      // 已达可退上限：+ 禁用
      await tester.tap(find.byKey(const Key('return-bill-plus-OD1')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '¥72.00',
      );
      // - 回退
      await tester.tap(find.byKey(const Key('return-bill-minus-OD1')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '¥36.00',
      );
      // 无价行加入：总金额 → —（不伪 0）
      await tester.tap(find.byKey(const Key('return-bill-plus-OD2')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '—',
      );
    });

    testWidgets('行小计按整数分展示（回归：不得放大 100 倍）', (tester) async {
      await pumpBill(
        tester,
        detail: outboundDetailJson(
          items: [outboundItem(id: 'OD1', price: 36, returnable: 2)],
        ),
      );

      // 单价 36 元 → 1 件小计 3600 分 → ¥36
      // （回归：曾误用 formatMoneyCompact 把整数分按元解释，显示 ¥3,600）
      await tester.tap(find.byKey(const Key('return-bill-plus-OD1')));
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('return-bill-amount-OD1')))
            .data,
        '小计 ¥36',
      );

      // 2 件 → 7200 分 → ¥72（而非 ¥7,200）
      await tester.tap(find.byKey(const Key('return-bill-plus-OD1')));
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('return-bill-amount-OD1')))
            .data,
        '小计 ¥72',
      );
    });

    testWidgets('数量输入超限钳制；提交真实载荷且成功才清同键草稿', (tester) async {
      final adapter = await pumpBill(tester, responses: [returnDetailJson()]);

      await tester.enterText(
        find.byKey(const Key('return-bill-qty-OD1')),
        '99',
      );
      await tester.pump();
      // 服务端最终裁决，客户端钳制到可退上限
      expect(
        tester.widget<Text>(find.byKey(const Key('return-bill-refund'))).data,
        '¥72.00',
      );

      await tester.tap(find.byKey(const Key('return-bill-reason-临期')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('return-bill-remark')),
        '请尽快处理',
      );
      await tester.tap(find.byKey(const Key('return-bill-submit')));
      await tester.pumpAndSettle();

      final req = adapter.requests.last;
      expect(req.path, '/sales/app/return/create');
      final rid = ReturnBillDraftStore.instance.current?.clientRequestId;
      expect(req.body['clientRequestId'], isNotEmpty);
      expect(req.body['returnMode'], 'BY_BILL');
      expect(req.body['customerCode'], 'C1');
      expect(req.body['sourceOutboundNo'], 'SO20261030001');
      expect(req.body['returnReason'], '临期');
      expect(req.body['remark'], '请尽快处理');
      expect(req.body['items'], [
        {'sourceDetailId': 'OD1', 'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);
      // 成功：清同键草稿并进真实详情
      expect(ReturnBillDraftStore.instance.current, isNull);
      expect(find.text('详情占位'), findsOneWidget);
      expect(rid, isNull);
    });

    testWidgets('未选原因不提交；失败保留同键草稿，重试成功同一幂等键', (tester) async {
      final adapter = await pumpBill(
        tester,
        responses: [
          DioException(
            requestOptions: RequestOptions(path: '/sales/app/return/create'),
            type: DioExceptionType.unknown,
            message: '弱网失败',
          ),
          returnDetailJson(),
        ],
      );

      await tester.tap(find.byKey(const Key('return-bill-plus-OD1')));
      await tester.pump();
      // 未选原因：拦截提示，不发请求
      await tester.tap(find.byKey(const Key('return-bill-submit')));
      await tester.pump();
      expect(find.text('请选择退货原因'), findsOneWidget);
      expect(
        adapter.requests.where((r) => r.path.contains('/create')),
        isEmpty,
      );

      // 等第一条 toast 过期，避免下一条排队不可见
      await tester.pump(const Duration(seconds: 3));

      // 选原因 → 失败：草稿保留同键（toast 在 settle 前断言，避免超时消失）
      await tester.tap(find.byKey(const Key('return-bill-reason-临期')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('return-bill-submit')));
      await tester.pump();
      // dio 内部用零延时 Timer 发请求，需 elapse 时间推进才会真正发出并失败
      await tester.pump(const Duration(milliseconds: 200));
      // 首条「请选择退货原因」仍在退场动画中，失败提示会排队：
      // settle 排干动画后排队提示才真正上屏
      await tester.pumpAndSettle();
      expect(find.text('弱网失败'), findsOneWidget);
      expect(ReturnBillDraftStore.instance.current, isNotNull);
      final rid = ReturnBillDraftStore.instance.current!.clientRequestId;
      expect(rid, isNotEmpty);
      expect(find.text('详情占位'), findsNothing);

      // 重试：同一幂等键，不双单
      await tester.tap(find.byKey(const Key('return-bill-submit')));
      await tester.pumpAndSettle();
      final creates = adapter.requests
          .where((r) => r.path == '/sales/app/return/create')
          .toList();
      expect(creates, hasLength(2));
      expect(creates[0].body['clientRequestId'], rid);
      expect(creates[1].body['clientRequestId'], rid);
      expect(ReturnBillDraftStore.instance.current, isNull);
      expect(find.text('详情占位'), findsOneWidget);
    });

    testWidgets('本单草稿恢复：原幂等键续用', (tester) async {
      await ReturnBillDraftStore.instance.save(
        const ReturnBillDraft(
          clientRequestId: 'pre-rid',
          outboundNo: 'SO20261030001',
          customerCode: 'C1',
          returnReason: '临期',
          remark: '',
          lines: [
            ReturnBillDraftLine(
              sourceDetailId: 'OD1',
              goodsCode: 'G1',
              unitLevel: 1,
              qty: 1,
            ),
          ],
        ),
      );
      final adapter = await pumpBill(tester, responses: [returnDetailJson()]);

      // 草稿数量恢复为 1，原因选中
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('return-bill-qty-OD1')))
            .controller!
            .text,
        '1',
      );
      await tester.tap(find.byKey(const Key('return-bill-submit')));
      await tester.pumpAndSettle();
      final create = adapter.requests
          .where((r) => r.path == '/sales/app/return/create')
          .single;
      expect(create.body['clientRequestId'], 'pre-rid');
      expect(create.body['items'], [
        {'sourceDetailId': 'OD1', 'goodsCode': 'G1', 'unitLevel': 1, 'qty': 1},
      ]);
    });
  });

  group('屏24 退货详情', () {
    GoRouter detailRouter() => GoRouter(
      initialLocation: '/return/RT20261101001',
      routes: [
        GoRoute(
          path: '/return/:applyNo',
          builder: (context, state) => ReturnDetailPage(
            service: newService(),
            applyNo: state.pathParameters['applyNo'] ?? '',
          ),
        ),
      ],
    );

    Future<_RecordingAdapter> pumpDetail(
      WidgetTester tester, {
      required Map<String, dynamic> detail,
      List<Object>? responses,
    }) async {
      final adapter = _RecordingAdapter([detail, ...?responses]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, detailRouter());
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('真实状态/金额/时间线/明细/来源单/提交人渲染', (tester) async {
      await pumpDetail(tester, detail: returnDetailJson());

      expect(find.text('待审核'), findsOneWidget);
      expect(find.text('按单退货'), findsOneWidget);
      expect(find.text('RT20261101001'), findsOneWidget);
      expect(find.text('张记便利店（C1）'), findsOneWidget);
      expect(find.text('提交人：张建国（YG1024）'), findsOneWidget);
      expect(find.text('来源发货单'), findsOneWidget);
      expect(find.text('SO20261030001'), findsOneWidget);
      // 金额：申请金额 72（头部金额卡 + 明细行金额）；待审不得伪装成已退。
      expect(find.text('72'), findsNWidgets(2));
      expect(find.text('应退数量'), findsOneWidget);
      expect(find.text('已退数量'), findsNothing);
      // 时间线
      expect(find.text('提交申请'), findsOneWidget);
      expect(find.text('审核通过'), findsOneWidget);
      // 扣销售说明（真实入库才冲减）
      expect(find.text('实际入库后才冲减对应销售/应收，撤回或驳回不影响销售。'), findsOneWidget);
      // PENDING + CANCEL 允许 → 撤回按钮
      expect(find.byKey(const Key('return-cancel-button')), findsOneWidget);
    });

    testWidgets('按品退货详情展示服务端改价原因', (tester) async {
      await pumpDetail(
        tester,
        detail: returnDetailJson(mode: 'BY_GOODS', priceAdjustReason: '临期降价'),
      );

      expect(find.text('按品退货'), findsOneWidget);
      expect(find.text('改价原因：临期降价'), findsOneWidget);
    });

    testWidgets('撤回：确认后真实 cancel 并刷新，不允许本地伪改', (tester) async {
      final adapter = await pumpDetail(
        tester,
        detail: returnDetailJson(),
        responses: [
          returnDetailJson(status: 'CANCELLED', allowedActions: const []),
        ],
      );

      await tester.tap(find.byKey(const Key('return-cancel-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('return-cancel-confirm')));
      await tester.pump();
      // dio 内部零延时 Timer 需要 elapse 时间推进才会发出请求
      await tester.pump(const Duration(milliseconds: 200));

      final req = adapter.requests.last;
      expect(req.path, '/sales/app/return/cancel');
      expect(req.body, {'applyNo': 'RT20261101001'});
      // 撤回成功提示 + 刷新为服务端返回的真实状态
      expect(find.text('已撤回'), findsWidgets);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('return-cancel-button')), findsNothing);
    });

    testWidgets('非 PENDING 或动作禁用：不显示撤回按钮', (tester) async {
      await pumpDetail(
        tester,
        detail: returnDetailJson(
          status: 'APPROVED',
          allowedActions: [
            {'code': 'CANCEL', 'enabled': false, 'reason': '已审核不可撤回'},
          ],
        ),
      );
      expect(find.byKey(const Key('return-cancel-button')), findsNothing);
    });
  });

  group('退货进度', () {
    GoRouter recordsRouter() => GoRouter(
      initialLocation: '/return/records',
      routes: [
        GoRoute(
          path: '/return/records',
          builder: (context, state) => ReturnRecordsPage(service: newService()),
        ),
        GoRoute(
          path: '/return/:applyNo',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('详情占位'))),
        ),
      ],
    );

    Future<_RecordingAdapter> pumpRecords(
      WidgetTester tester, {
      List<Object>? responses,
    }) async {
      final adapter = _RecordingAdapter([
        recordsPageJson(
          [returnRow()],
          statusCounts: {'PENDING': 2, 'APPROVED': 1},
          // total 大于行数才有加载更多入口，否则 footer 直接显示已加载全部
          total: 25,
        ),
        ...?responses,
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, recordsRouter());
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('状态计数/模式筛选发真实请求，行点击进详情', (tester) async {
      final adapter = await pumpRecords(
        tester,
        responses: [
          recordsPageJson([returnRow()]),
          recordsPageJson([returnRow(status: 'APPROVED')]),
          recordsPageJson([returnRow()]),
        ],
      );

      expect(find.text('全部 3'), findsOneWidget);
      expect(find.text('待审核 2'), findsOneWidget);
      expect(find.text('审核通过 1'), findsOneWidget);
      expect(find.text('RT20261101001'), findsOneWidget);
      expect(
        adapter.requests.map((request) => request.path),
        everyElement('/sales/app/return/page'),
      );

      // 模式筛选（行内也含「按单退货」文案，必须按 chip 键点选）
      await tester.tap(find.byKey(const Key('return-record-mode-BY_BILL')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters'], {'returnMode': 'BY_BILL'});

      // 状态筛选（计数徽标仍在）
      await tester.tap(find.byKey(const Key('return-record-status-PENDING')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters'], {
        'returnMode': 'BY_BILL',
        'status': 'PENDING',
      });

      // 行点击 → 真实详情
      await tester.tap(find.byKey(const Key('return-record-RT20261101001')));
      await tester.pumpAndSettle();
      expect(find.text('详情占位'), findsOneWidget);
    });

    testWidgets('分页加载更多', (tester) async {
      final adapter = await pumpRecords(
        tester,
        responses: [
          recordsPageJson([returnRow(applyNo: 'RT2')], pageNo: 2, total: 25),
        ],
      );
      await tester.tap(find.byKey(const Key('return-record-load-more')));
      await tester.pumpAndSettle();
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.body['pageNo'], 2);
      expect(find.text('RT2'), findsOneWidget);
    });
  });

  group('屏37 按品退货选品', () {
    GoRouter goodsRouter() => GoRouter(
      initialLocation: '/return/goods',
      routes: [
        GoRoute(
          path: '/return/goods',
          builder: (context, state) => ReturnGoodsPage(service: newService()),
        ),
        GoRoute(
          path: '/return/goods/confirm',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('确认占位'))),
        ),
        GoRoute(
          path: '/return/customer',
          builder: (context, state) => Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('选客占位')),
          ),
        ),
      ],
    );

    Future<_RecordingAdapter> pumpGoods(
      WidgetTester tester, {
      required List<Object> responses,
    }) async {
      await ReturnDraftStore.instance.loadFromDisk();
      final adapter = _RecordingAdapter(responses, autoGoodsFilters: true);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, goodsRouter());
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('会话已建直接加载商品、多单位价格和 HID 扫码入口', (tester) async {
      ReturnSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        warehouse: '华东中心仓',
      );
      final adapter = await pumpGoods(
        tester,
        responses: [
          goodsPageJson([
            returnGoodsRow(twoUnits: true),
            returnGoodsRow(code: 'G9', price: null),
          ], total: 2),
        ],
      );

      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('库存 62 箱'), findsNWidgets(2));
      expect(find.text('箱 ¥36'), findsOneWidget);
      expect(find.text('瓶 ¥1.50'), findsOneWidget);
      expect(find.text('箱 —'), findsOneWidget);
      // 商品与完整筛选项分别请求；扫码接 HID/手工编码而非相机。
      final pageRequests = adapter.requests
          .where((request) => request.path == '/sales/app/return/goods/page')
          .toList();
      expect(pageRequests, hasLength(1));
      expect(pageRequests.single.body['filters'], {'customerCode': 'C1'});
      expect(
        adapter.requests.any(
          (request) => request.path == '/sales/app/return/goods/filters',
        ),
        isTrue,
      );
      expect(find.byKey(const Key('return-goods-scan')), findsOneWidget);

      // 未加购也保留原型底栏，确认按钮禁用。
      expect(find.byKey(const Key('return-goods-cart-bar')), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('return-goods-confirm')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('独立 RCART：规格面板多单位加购联动购物车', (tester) async {
      ReturnSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        warehouse: '华东中心仓',
      );
      await pumpGoods(
        tester,
        responses: [
          goodsPageJson([returnGoodsRow(twoUnits: true)], total: 1),
        ],
      );

      await tester.tap(find.byKey(const Key('return-goods-G1')));
      await tester.pumpAndSettle();
      // 多单位面板（单位名各一个；列表行的「箱 ¥36」是整体文本不参与匹配）
      expect(find.text('箱'), findsOneWidget);
      expect(find.text('瓶'), findsOneWidget);

      // 箱 +2 加入
      await tester.tap(find.byKey(const Key('return-goods-unit-plus-G1-1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('return-goods-unit-plus-G1-1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('return-goods-add-G1-1')));
      await tester.pump();

      // 瓶 +1 加入
      await tester.tap(find.byKey(const Key('return-goods-unit-plus-G1-2')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('return-goods-add-G1-2')));
      await tester.pump();

      expect(ReturnSession.instance.lineCount, 2);
      expect(ReturnSession.instance.totalPieces, 3.0);
      // 整数分合计：36×2 + 1.5×1 = 7350
      expect(ReturnSession.instance.totalAmountCents, 7350);

      // 关闭面板 → 购物车底栏（独立于 OrderSession）
      await tester.tap(find.text('加入退货单'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('return-goods-cart-bar')), findsOneWidget);
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('return-goods-cart-amount')))
            .data,
        '合计 ¥73.50',
      );

      // 去确认 → 屏38 路由
      await tester.tap(find.byKey(const Key('return-goods-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('确认占位'), findsOneWidget);
    });

    testWidgets('库存分段与分类/品牌筛选发真实请求', (tester) async {
      ReturnSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      final adapter = await pumpGoods(
        tester,
        responses: [
          goodsPageJson([
            returnGoodsRow(),
            returnGoodsRow(code: 'G2', name: '可口可乐', price: 3.5),
          ], total: 2),
          goodsPageJson([returnGoodsRow()], total: 1),
          goodsPageJson([returnGoodsRow()], total: 1),
          goodsPageJson([returnGoodsRow()], total: 1),
          goodsPageJson([returnGoodsRow()], total: 1),
        ],
      );

      // 分类树来自独立 filters，父类默认展开。
      expect(find.byKey(const Key('return-goods-category-饮料')), findsOneWidget);
      expect(
        find.byKey(const Key('return-goods-category-包装水')),
        findsOneWidget,
      );

      // 有货 → inStock true
      await tester.tap(find.byKey(const Key('return-goods-stock-true')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters']['inStock'], isTrue);

      // 无货 → inStock false
      await tester.tap(find.byKey(const Key('return-goods-stock-false')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters']['inStock'], isFalse);

      // 父分类 → 自身及后代 categoryNames，无货条件保留。
      await tester.tap(find.byKey(const Key('return-goods-category-饮料')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters']['categoryNames'], [
        '饮料',
        '包装水',
        '碳酸饮料',
      ]);
      expect(adapter.requests.last.body['filters']['inStock'], isFalse);

      // 品牌树 → brandNames 数组。
      await tester.tap(find.byKey(const Key('return-goods-tree-BRAND')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('return-goods-brand-农夫山泉')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters']['brandNames'], ['农夫山泉']);
    });

    testWidgets('退货扫码入口用 HID/手工单位条码发起真实查询', (tester) async {
      ReturnSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      final adapter = await pumpGoods(
        tester,
        responses: [
          goodsPageJson([returnGoodsRow()], total: 1),
          goodsPageJson([returnGoodsRow()], total: 1),
        ],
      );

      await tester.tap(find.byKey(const Key('return-goods-scan')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('barcode-scan-input')),
        '6900101',
      );
      await tester.tap(find.byKey(const Key('barcode-scan-submit')));
      await tester.pumpAndSettle();

      expect(adapter.requests.last.path, '/sales/app/return/goods/page');
      expect(adapter.requests.last.body['filters']['keyword'], '6900101');
      expect(find.text('扫描退货商品条码'), findsNothing);
    });

    testWidgets('搜索重发请求（keyword）', (tester) async {
      ReturnSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      final adapter = await pumpGoods(
        tester,
        responses: [
          goodsPageJson([returnGoodsRow()], total: 1),
          goodsPageJson([returnGoodsRow(code: 'G9')], total: 1),
        ],
      );
      await tester.enterText(
        find.byKey(const Key('return-goods-search')),
        '农夫',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.body['filters']['keyword'], '农夫');
    });

    testWidgets('无会话且无草稿：先走真实客户选择', (tester) async {
      await pumpGoods(
        tester,
        responses: [
          goodsPageJson([returnGoodsRow()], total: 1),
        ],
      );
      // 启动即进客户选择页
      expect(find.text('选客占位'), findsOneWidget);
      // 返回未选择 → 错误视图可再进选择
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('请先选择退货客户'), findsOneWidget);
      await tester.tap(find.text('选择客户'));
      await tester.pumpAndSettle();
      expect(find.text('选客占位'), findsOneWidget);
    });

    testWidgets('草稿恢复：保留幂等键与购物车', (tester) async {
      await ReturnDraftStore.instance.save(
        ReturnDraft(
          clientRequestId: 'draft-rid',
          customerCode: 'C1',
          customerName: '张记便利店',
          warehouse: '华东中心仓',
          returnReason: '破损',
          lines: [
            ReturnDraftLine(
              goodsCode: 'G1',
              goodsName: '农夫山泉 550ml*24',
              spec: '550ml*24',
              unitName: '箱',
              unitLevel: 1,
              convertQty: 24,
              price: 36,
              qty: 2,
            ),
          ],
          updatedAt: DateTime.now().toIso8601String(),
        ),
      );
      final adapter = await pumpGoods(
        tester,
        responses: [
          goodsPageJson([returnGoodsRow()], total: 1),
        ],
      );

      expect(find.text('草稿恢复'), findsOneWidget);
      expect(ReturnSession.instance.clientRequestId, 'draft-rid');
      expect(ReturnSession.instance.totalPieces, 2.0);
      expect(find.byKey(const Key('return-goods-cart-bar')), findsOneWidget);
      expect(find.text('已选 1 项'), findsOneWidget);
      final pageRequest = adapter.requests.singleWhere(
        (request) => request.path == '/sales/app/return/goods/page',
      );
      expect(pageRequest.body['filters'], {'customerCode': 'C1'});
      expect(find.text('请先选择客户'), findsNothing);
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
    });
  });

  group('屏38 按品退货确认', () {
    GoRouter confirmRouter() => GoRouter(
      initialLocation: '/return/goods/confirm',
      routes: [
        GoRoute(
          path: '/return/goods/confirm',
          builder: (context, state) =>
              ReturnGoodsConfirmPage(service: newService()),
        ),
        GoRoute(
          path: '/return/goods',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('选品占位'))),
        ),
        GoRoute(
          path: '/return/:applyNo',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('详情占位'))),
        ),
      ],
    );

    void seedSession() {
      ReturnSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        warehouse: '华东中心仓',
      );
      final g1 = ReturnGoodsItem.fromJson(returnGoodsRow(twoUnits: true));
      final g9 = ReturnGoodsItem.fromJson(
        returnGoodsRow(code: 'G9', price: null),
      );
      ReturnSession.instance.add(g1, g1.mainUnit, 2); // 36 × 2
      ReturnSession.instance.add(g9, g9.mainUnit, 1); // 无价
    }

    Future<_RecordingAdapter> pumpConfirm(
      WidgetTester tester, {
      required List<Object> responses,
    }) async {
      await ReturnDraftStore.instance.loadFromDisk();
      final adapter = _RecordingAdapter(responses);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await pumpApp(tester, confirmRouter());
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('渲染客户/登录仓/行数量/默认价；脱敏价显示 — 且金额为 —', (tester) async {
      seedSession();
      await pumpConfirm(tester, responses: [returnDetailJson()]);

      expect(find.text('张记便利店（C1）'), findsOneWidget);
      expect(find.text('自提到仓'), findsOneWidget);
      expect(find.text('华东中心仓'), findsOneWidget);
      // 行数量
      expect(find.text('× 2'), findsOneWidget);
      expect(find.text('× 1'), findsOneWidget);
      // 默认价与脱敏价
      expect(find.text('默认价 ¥36'), findsOneWidget);
      expect(find.text('默认价 —'), findsOneWidget);
      // 合计：含脱敏行 → —
      expect(
        tester
            .widget<Text>(find.byKey(const Key('return-goods-confirm-amount')))
            .data,
        '—',
      );
      // 整单原因未选时提交仍可用（原因拦截在点击时提示）
      final submit = tester.widget<AppButton>(
        find.byKey(const Key('return-goods-confirm-submit')),
      );
      expect(submit.onPressed, isNotNull);
    });

    testWidgets('行金额按整数分展示（回归：不得放大 100 倍）', (tester) async {
      ReturnSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        warehouse: '华东中心仓',
      );
      final g1 = ReturnGoodsItem.fromJson(returnGoodsRow(twoUnits: true));
      ReturnSession.instance.add(g1, g1.mainUnit, 2); // 36 × 2 = 7200 分
      await pumpConfirm(tester, responses: [returnDetailJson()]);

      // 回归：曾误用 formatMoneyCompact 把整数分按元解释，显示 7,200
      expect(
        tester
            .widget<Text>(
              find.byKey(const Key('return-goods-confirm-line-amount-G1-1')),
            )
            .data,
        '72',
      );

      // 改价 12.50：12.50 × 2 = 2500 分 → 25（而非 2,500）
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-price-G1-1')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('return-goods-confirm-price-input')),
        '12.50',
      );
      await tester.enterText(
        find.byKey(const Key('return-goods-confirm-price-reason')),
        '临期降价',
      );
      await tester.tap(find.byKey(const Key('return-goods-confirm-price-ok')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(
              find.byKey(const Key('return-goods-confirm-line-amount-G1-1')),
            )
            .data,
        '25',
      );
    });

    testWidgets('改价必须真实输入且原因必填；成功后金额整数分联动', (tester) async {
      seedSession();
      final adapter = await pumpConfirm(
        tester,
        responses: [returnDetailJson()],
      );

      await tester.tap(
        find.byKey(const Key('return-goods-confirm-price-G1-1')),
      );
      await tester.pumpAndSettle();
      // 空原因确认 → 拦截
      await tester.enterText(
        find.byKey(const Key('return-goods-confirm-price-input')),
        '12.50',
      );
      await tester.tap(find.byKey(const Key('return-goods-confirm-price-ok')));
      await tester.pump();
      expect(find.text('调整原因必填'), findsOneWidget);
      expect(ReturnSession.instance.lines.first.price, 36);

      // 填原因确认
      await tester.enterText(
        find.byKey(const Key('return-goods-confirm-price-reason')),
        '临期降价',
      );
      await tester.tap(find.byKey(const Key('return-goods-confirm-price-ok')));
      await tester.pumpAndSettle();

      expect(find.text('调整价 ¥12.50'), findsOneWidget);
      expect(find.text('调整原因：临期降价'), findsOneWidget);
      final line = ReturnSession.instance.lines.first;
      expect(line.price, 12.50);
      expect(line.priceAdjusted, isTrue);
      // 金额仍为 —（G9 无价行拖底）
      expect(
        tester
            .widget<Text>(find.byKey(const Key('return-goods-confirm-amount')))
            .data,
        '—',
      );
      expect(adapter.requests, isEmpty);
    });

    testWidgets('行/整单原因真实进载荷；成功才清会话与同键草稿并进详情', (tester) async {
      seedSession();
      final rid = ReturnSession.instance.clientRequestId!;
      final adapter = await pumpConfirm(
        tester,
        responses: [returnDetailJson()],
      );

      // 行原因（G1 破损）
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-line-reason-G1-1-破损')),
      );
      await tester.pump();
      // 整单原因
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-order-reason-质量问题')),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('return-goods-confirm-submit')));
      await tester.pumpAndSettle();

      final req = adapter.requests.last;
      expect(req.path, '/sales/app/return/create');
      expect(req.body['clientRequestId'], rid);
      expect(req.body['returnMode'], 'BY_GOODS');
      expect(req.body['customerCode'], 'C1');
      expect(req.body['returnReason'], '质量问题');
      expect(req.body['items'], [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2, 'lineReason': '破损'},
        {'goodsCode': 'G9', 'unitLevel': 1, 'qty': 1},
      ]);

      // 成功：会话结束、草稿清除、进详情
      expect(ReturnSession.instance.active, isFalse);
      expect(ReturnDraftStore.instance.current, isNull);
      expect(find.text('详情占位'), findsOneWidget);
    });

    testWidgets('改价与行原因进入请求载荷；金额按整数分', (tester) async {
      ReturnSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        warehouse: '华东中心仓',
      );
      final g1 = ReturnGoodsItem.fromJson(returnGoodsRow(twoUnits: true));
      ReturnSession.instance.add(g1, g1.mainUnit, 2);
      final rid = ReturnSession.instance.clientRequestId!;
      final adapter = await pumpConfirm(
        tester,
        responses: [returnDetailJson()],
      );

      // 改价 12.50 + 行原因 破损 + 整单原因 临期
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-price-G1-1')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('return-goods-confirm-price-input')),
        '12.50',
      );
      await tester.enterText(
        find.byKey(const Key('return-goods-confirm-price-reason')),
        '临期降价',
      );
      await tester.tap(find.byKey(const Key('return-goods-confirm-price-ok')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-line-reason-G1-1-破损')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-order-reason-临期')),
      );
      await tester.pump();

      // 金额：12.50 × 2 = 2500 分 → ¥25.00
      expect(
        tester
            .widget<Text>(find.byKey(const Key('return-goods-confirm-amount')))
            .data,
        '¥25.00',
      );

      await tester.tap(find.byKey(const Key('return-goods-confirm-submit')));
      await tester.pumpAndSettle();
      final req = adapter.requests.last;
      expect(req.body['clientRequestId'], rid);
      expect(req.body['items'], [
        {
          'goodsCode': 'G1',
          'unitLevel': 1,
          'qty': 2,
          'price': '12.50',
          'priceAdjustReason': '临期降价',
          'lineReason': '破损',
        },
      ]);
      expect(ReturnSession.instance.active, isFalse);
      expect(ReturnDraftStore.instance.current, isNull);
    });

    testWidgets('整单原因必填：未选拦截不发请求', (tester) async {
      seedSession();
      final adapter = await pumpConfirm(
        tester,
        responses: [returnDetailJson()],
      );
      await tester.tap(find.byKey(const Key('return-goods-confirm-submit')));
      await tester.pump();
      expect(find.text('请选择整单退货原因'), findsOneWidget);
      expect(adapter.requests, isEmpty);
      expect(ReturnSession.instance.active, isTrue);
    });

    testWidgets('提交失败：保留会话与同键草稿可重试，不双单', (tester) async {
      seedSession();
      final rid = ReturnSession.instance.clientRequestId!;
      final adapter = await pumpConfirm(
        tester,
        responses: [
          DioException(
            requestOptions: RequestOptions(path: '/sales/app/return/create'),
            type: DioExceptionType.unknown,
            message: '弱网失败',
          ),
          returnDetailJson(),
        ],
      );
      await tester.tap(
        find.byKey(const Key('return-goods-confirm-order-reason-破损')),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('return-goods-confirm-submit')));
      await tester.pump();
      // dio 内部零延时 Timer 需要 elapse 时间推进才会真正发出并失败
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('弱网失败'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('详情占位'), findsNothing);
      expect(ReturnSession.instance.active, isTrue);
      expect(ReturnSession.instance.clientRequestId, rid);
      expect(ReturnDraftStore.instance.current?.clientRequestId, rid);

      await tester.tap(find.byKey(const Key('return-goods-confirm-submit')));
      await tester.pumpAndSettle();
      final creates = adapter.requests
          .where((r) => r.path == '/sales/app/return/create')
          .toList();
      expect(creates, hasLength(2));
      expect(creates[0].body['clientRequestId'], rid);
      expect(creates[1].body['clientRequestId'], rid);
      expect(find.text('详情占位'), findsOneWidget);
    });

    testWidgets('会话已结束时给出提示而非崩溃', (tester) async {
      await pumpConfirm(tester, responses: []);
      expect(find.textContaining('退货会话已结束'), findsOneWidget);
    });
  });
}

// ---------- 录制适配器 ----------

class _RecordedRequest {
  final String path;
  final Map<String, dynamic> body;

  const _RecordedRequest(this.path, this.body);
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.responses, {this.autoGoodsFilters = false});

  final List<Object> responses;
  final bool autoGoodsFilters;
  final List<_RecordedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final data = options.data;
    requests.add(
      _RecordedRequest(
        options.path,
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
      ),
    );
    final Object next;
    if (autoGoodsFilters && options.path == '/sales/app/return/goods/filters') {
      next = const {
        'categories': ['饮料', '包装水', '碳酸饮料'],
        'brands': ['农夫山泉', '可口可乐'],
        'categoryTree': [
          {
            'categoryName': '饮料',
            'children': [
              {'categoryName': '包装水'},
              {'categoryName': '碳酸饮料'},
            ],
          },
        ],
      };
    } else {
      if (responses.isEmpty) throw StateError('没有预置响应');
      next = responses.removeAt(0);
    }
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
