import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/receipt.dart';
import 'package:sales_app/models/receipt_draft.dart';
import 'package:sales_app/models/receivable.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/receipt_draft_store.dart';
import 'package:sales_app/services/receipt_proof_picker.dart';
import 'package:sales_app/services/receipt_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/receipt/receipt_form_page.dart';
import 'package:sales_app/ui/receipt/receipt_success_page.dart';
import 'package:sales_app/ui/receipt/receipts_page.dart';
import 'package:sales_app/widgets/app_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late HttpClientAdapter originalAdapter;
  final tempDirectories = <Directory>[];

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    SharedPreferences.setMockInitialValues({});
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(360, 740);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  });

  tearDown(() async {
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
    for (final directory in tempDirectories) {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    }
    tempDirectories.clear();
  });

  ReceiptProofFile proofFile(String name, List<int> bytes) {
    // testWidgets 运行在 FakeAsync 中，真实异步文件 I/O 会卡住；夹具使用同步临时文件。
    final directory = Directory.systemTemp.createTempSync('receipt_test_');
    tempDirectories.add(directory);
    final file = File('${directory.path}/$name');
    file.writeAsBytesSync(bytes, flush: true);
    return ReceiptProofFile(path: file.path, name: name);
  }

  group('收款模型、草稿和本地恢复', () {
    test('金额脱敏保持 null，状态计数与分配快照按真实结构解析', () {
      final page = ReceiptPageData.fromJson({
        'records': [receiptJson(amount: null)],
        'pageNo': 2,
        'pageSize': 20,
        'total': 21,
        'summary': {'all': 21, 'PENDING_HANDOVER': 2},
      });
      expect(page.records.single.amount, isNull);
      expect(page.records.single.amount, isNot(0));
      expect(page.records.single.allocations.single.allocatedAmount, 100);
      expect(page.countOf('PENDING_HANDOVER'), 2);
      expect(page.pageNo, 2);
      expect(
        const ReceiptAllocationInput(arNo: 'AR1', amountCents: 12345).toJson(),
        {'arNo': 'AR1', 'amount': '123.45'},
      );
    });

    test('只有现金未交账和非现金待确认显示可撤销，已交账与终态均不开放', () {
      for (final status in ['PENDING_HANDOVER', 'PENDING_CONFIRM']) {
        expect(
          ReceiptRecord.fromJson(receiptJson(status: status)).cancellable,
          isTrue,
        );
      }
      for (final status in ['PENDING_HANDOVER_CONFIRM', 'RECONCILED', 'VOID']) {
        expect(
          ReceiptRecord.fromJson(receiptJson(status: status)).cancellable,
          isFalse,
        );
      }
      final voidRecord = ReceiptRecord.fromJson({
        ...receiptJson(status: 'VOID'),
        'cancelReason': '客户要求重开',
      });
      expect(voidRecord.cancelReason, '客户要求重开');
    });

    test('草稿使用稳定幂等键和整数分，同集合恢复且 JSON 往返不丢分配', () async {
      final draft = testDraft();
      expect(draft.clientRequestId, 'REQ-RECEIPT-1');
      expect(draft.totalCents, 15000);
      expect(
        draft.matches('C1', [receivable('AR2', 50), receivable('AR1', 100)]),
        isTrue,
      );
      expect(draft.matches('C1', [receivable('AR1', 100)]), isFalse);
      draft.allocationCents = [9000, 3000];
      draft.proofs = const [
        ReceiptProof(url: '/uploads/p.png', objectKey: 'SALES_APP/p.png'),
      ];
      final store = ReceiptDraftStore();
      await store.save(draft);
      final restored = await store.load();
      expect(restored, isNotNull);
      expect(restored!.clientRequestId, draft.clientRequestId);
      expect(restored.allocationCents, [9000, 3000]);
      expect(restored.totalCents, 12000);
      expect(restored.proofs.single.objectKey, 'SALES_APP/p.png');
      await store.clear('OTHER-REQUEST');
      expect(await store.load(), isNotNull);
      await store.clear(draft.clientRequestId);
      expect(await store.load(), isNull);
    });

    test('损坏草稿清除，不会当成真实收款事实', () async {
      SharedPreferences.setMockInitialValues({
        ReceiptDraftStore.storageKey: '{bad json',
      });
      expect(await ReceiptDraftStore().load(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(ReceiptDraftStore.storageKey), isFalse);
    });
  });

  group('真实收款服务请求', () {
    test('创建发送固定幂等键、两位小数总额及逐笔分配', () async {
      final adapter = _RecordingAdapter([receiptJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final result = await ReceiptService(ApiService.instance).create(
        clientRequestId: 'REQ-RECEIPT-1',
        customerCode: 'C1',
        fundAccountId: 'FA-W',
        amountCents: 12000,
        allocations: const [
          ReceiptAllocationInput(arNo: 'AR1', amountCents: 9000),
          ReceiptAllocationInput(arNo: 'AR2', amountCents: 3000),
        ],
        proofs: const [
          ReceiptProof(url: '/uploads/p.png', objectKey: 'SALES_APP/p.png'),
        ],
        remark: '现场收款',
      );
      expect(result.receiptNo, 'RC20261030005');
      expect(adapter.requests.single.path, '/sales/app/receipt/create');
      expect(adapter.requests.single.data, {
        'clientRequestId': 'REQ-RECEIPT-1',
        'customerCode': 'C1',
        'fundAccountId': 'FA-W',
        'amount': '120.00',
        'allocations': [
          {'arNo': 'AR1', 'amount': '90.00'},
          {'arNo': 'AR2', 'amount': '30.00'},
        ],
        'proofs': [
          {'url': '/uploads/p.png', 'objectKey': 'SALES_APP/p.png'},
        ],
        'remark': '现场收款',
      });
    });

    test('撤销发送稳定幂等键、单号和去除首尾空格的原因', () async {
      final adapter = _RecordingAdapter([
        {
          'receiptNo': 'RC1',
          'salesAppStatus': 'VOID',
          'cancelReason': '录错金额',
          'unlockedCount': 1,
          'alreadyCancelled': false,
        },
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final result = await ReceiptService(ApiService.instance).cancel(
        clientRequestId: 'REQ-CANCEL-1',
        receiptNo: 'RC1',
        reason: '  录错金额  ',
      );
      expect(adapter.requests.single.path, '/sales/app/receipt/cancel');
      expect(adapter.requests.single.data, {
        'clientRequestId': 'REQ-CANCEL-1',
        'receiptNo': 'RC1',
        'reason': '录错金额',
      });
      expect(result.status, 'VOID');
      expect(result.unlockedCount, 1);
      expect(result.alreadyCancelled, isFalse);
    });

    test('账户、记录筛选和详情调用对应真实端点', () async {
      final adapter = _RecordingAdapter([
        [accountJson()],
        receiptPageJson(),
        receiptJson(),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = ReceiptService(ApiService.instance);
      expect((await service.accounts()).single.paymentMethod, 'WECHAT');
      await service.page(
        pageNo: 2,
        status: 'PENDING_CONFIRM',
        keyword: ' AR1 ',
      );
      await service.detail('RC1');
      expect(adapter.requests[0].path, '/sales/app/receipt/accounts');
      expect(adapter.requests[1].path, '/sales/app/receipt/page');
      expect(adapter.requests[1].data, {
        'pageNo': 2,
        'pageSize': 20,
        'filters': {'status': 'PENDING_CONFIRM', 'keyword': 'AR1'},
      });
      expect(adapter.requests[2].path, '/sales/app/receipt/detail');
      expect(adapter.requests[2].data, {'receiptNo': 'RC1'});
    });

    test('凭证上传声明图片类型和 RECEIPT 域，必须返回真实对象元数据', () async {
      final file = proofFile('proof.png', [1, 2, 3]);
      final adapter = _RecordingAdapter([
        {'url': '/uploads/p.png', 'objectKey': 'SALES_APP/S001/RECEIPT/p.png'},
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final proof = await ReceiptService(ApiService.instance).uploadProof(file);
      expect(proof.objectKey, contains('/RECEIPT/'));
      expect(adapter.requests.single.path, '/sales/app/upload/image');
      final form = adapter.requests.single.data as FormData;
      expect(
        form.fields.any(
          (entry) => entry.key == 'bizType' && entry.value == 'RECEIPT',
        ),
        isTrue,
      );
      expect(form.files.single.value.contentType.toString(), 'image/png');
      expect(form.files.single.value.filename, 'proof.png');
      expect(form.files.single.value.length, 3);
    });

    test('空文件、超大文件、非图片和缺失对象地址均拒绝', () async {
      final adapter = _RecordingAdapter([
        {'url': '', 'objectKey': ''},
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = ReceiptService(ApiService.instance);
      final empty = proofFile('empty.png', []);
      final text = proofFile('a.txt', [1]);
      final large = proofFile(
        'large.jpg',
        List<int>.filled(5 * 1024 * 1024 + 1, 1),
      );
      final valid = proofFile('valid.jpg', [1]);
      await expectLater(
        () => service.uploadProof(empty),
        throwsFormatException,
      );
      await expectLater(() => service.uploadProof(text), throwsFormatException);
      await expectLater(
        () => service.uploadProof(large),
        throwsFormatException,
      );
      await expectLater(
        () => service.uploadProof(valid),
        throwsFormatException,
      );
      expect(adapter.requests, hasLength(1));
    });
  });

  group('屏 16 收款登记', () {
    testWidgets('账户名与收款方式同名时不重复，记录按钮保持单行', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptFormPage(
            draft: testDraft(),
            service: _FakeReceiptService(
              accountRows: [
                ReceiptAccount.fromJson({
                  ...accountJson(),
                  'fundAccountName': '微信',
                }),
              ],
            ),
            proofPicker: _FakePicker(null),
          ),
        ),
      );
      await _pumpAsync(tester);

      final chip = tester.widget<ChoiceChip>(
        find.byKey(const Key('receipt-account-FA-W')),
      );
      expect((chip.label as Text).data, '微信');
      final records = tester.widget<TextButton>(
        find.byKey(const Key('receipt-form-records')),
      );
      expect((records.child as Text).maxLines, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('总额与逐笔分配联动，凭证上传后按固定幂等键提交并清草稿', (tester) async {
      final file = proofFile('proof.png', [1, 2, 3]);
      final picker = _FakePicker(file);
      final service = _FakeReceiptService(
        accountRows: [ReceiptAccount.fromJson(accountJson())],
        createResult: ReceiptRecord.fromJson(
          receiptJson(
            amount: '120.00',
            allocations: [
              allocationJson(arNo: 'AR1', amount: '90.00'),
              allocationJson(arNo: 'AR2', amount: '30.00'),
            ],
          ),
        ),
      );
      ReceiptRecord? success;
      final draft = testDraft();
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptFormPage(
            draft: draft,
            service: service,
            proofPicker: picker,
            onSuccess: (result) => success = result,
          ),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('微信·公司微信'), findsOneWidget);
      expect(find.text('120.00'), findsNothing);
      expect(_submitButton(tester).onPressed, isNull);

      await tester.enterText(find.byKey(const Key('receipt-amount')), '120');
      await tester.pump();
      expect(_allocationText(tester, 0), '100.00');
      expect(_allocationText(tester, 1), '20.00');
      await tester.enterText(
        find.byKey(const Key('receipt-allocation-1')),
        '30',
      );
      await tester.pump();
      expect(_amountText(tester), '130.00');
      await tester.enterText(
        find.byKey(const Key('receipt-allocation-0')),
        '90',
      );
      await tester.pump();
      expect(_amountText(tester), '120.00');

      await tester.ensureVisible(
        find.byKey(const Key('receipt-proof-camera'), skipOffstage: false),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('receipt-proof-camera')));
      await _pumpAsync(tester);
      expect(picker.calls, 1);
      expect(find.byKey(const Key('receipt-proof-0')), findsOneWidget);
      expect(_submitButton(tester).onPressed, isNotNull);
      await tester.enterText(
        find.byKey(const Key('receipt-remark')),
        '两笔应收分别收款',
      );
      await tester.tap(find.byKey(const Key('receipt-submit')));
      await _pumpAsync(tester);

      expect(success?.receiptNo, 'RC20261030005');
      expect(service.lastCreate?['clientRequestId'], 'REQ-RECEIPT-1');
      expect(service.lastCreate?['amount'], '120.00');
      expect(service.lastCreate?['allocations'], [
        {'arNo': 'AR1', 'amount': '90.00'},
        {'arNo': 'AR2', 'amount': '30.00'},
      ]);
      expect(service.lastCreate?['remark'], '两笔应收分别收款');
      expect(await ReceiptDraftStore().load(), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('超额不能提交，同键内容冲突保留草稿且不伪报成功', (tester) async {
      final service = _FakeReceiptService(
        accountRows: [ReceiptAccount.fromJson(accountJson())],
        createError: DioException(
          requestOptions: RequestOptions(path: '/sales/app/receipt/create'),
          type: DioExceptionType.unknown,
          message: '相同幂等键的请求内容不一致，请核对原收款单',
        ),
      );
      ReceiptRecord? success;
      final draft = testDraft(
        proofs: const [
          ReceiptProof(url: '/uploads/p.png', objectKey: 'SALES_APP/p.png'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptFormPage(
            draft: draft,
            service: service,
            proofPicker: _FakePicker(null),
            onSuccess: (result) => success = result,
          ),
        ),
      );
      await _pumpAsync(tester);
      await tester.enterText(find.byKey(const Key('receipt-amount')), '151');
      await tester.pump();
      expect(find.text('不能超过所选应收未收合计'), findsOneWidget);
      expect(_submitButton(tester).onPressed, isNull);
      await tester.tap(find.byKey(const Key('receipt-fill-all')));
      await tester.pump();
      expect(_submitButton(tester).onPressed, isNotNull);
      await tester.tap(find.byKey(const Key('receipt-submit')));
      await _pumpAsync(tester);

      expect(success, isNull);
      expect(service.lastCreate, isNotNull);
      await tester.scrollUntilVisible(
        find.byKey(const Key('receipt-form-error'), skipOffstage: false),
        400,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('receipt-form-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pump();
      expect(find.textContaining('不代表收款成功'), findsOneWidget);
      expect(find.textContaining('收款记录'), findsWidgets);
      expect(
        (await ReceiptDraftStore().load())?.clientRequestId,
        'REQ-RECEIPT-1',
      );
      expect(service.lastCreate, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('后台未配置账户时明确空态且无法登记', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptFormPage(
            draft: testDraft(),
            service: _FakeReceiptService(accountRows: const []),
            proofPicker: _FakePicker(null),
          ),
        ),
      );
      await _pumpAsync(tester);
      expect(find.textContaining('尚未给当前业务员配置'), findsOneWidget);
      expect(_submitButton(tester).onPressed, isNull);
    });
  });

  group('屏 17～18 结果与记录', () {
    testWidgets('现金结果只显示待交账，去交账进入真实交账路由', (tester) async {
      final record = ReceiptRecord.fromJson(
        receiptJson(paymentMethod: 'CASH', status: 'PENDING_HANDOVER'),
      );
      final router = GoRouter(
        initialLocation: '/done',
        routes: [
          GoRoute(
            path: '/done',
            builder: (_, __) => ReceiptSuccessPage(result: record),
          ),
          GoRoute(
            path: '/handover',
            builder: (_, __) => const Scaffold(body: Text('交账页路由已到达')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );
      expect(find.text('已登记 · 待交账'), findsOneWidget);
      expect(find.textContaining('当前尚未完成这些步骤'), findsOneWidget);
      await tester.tap(find.byKey(const Key('receipt-done-handover')));
      await _pumpAsync(tester);
      expect(find.text('交账页路由已到达'), findsOneWidget);
      expect(find.text('现金交账尚未开放'), findsNothing);
    });

    testWidgets('记录状态筛选、真实详情、应收分配与第二页追加', (tester) async {
      final secondRecord = receiptJson(
        receiptNo: 'RC-PAGE-2',
        arNos: ['AR-PAGE-2'],
      );
      final adapter = _RecordingAdapter([
        receiptPageJson(total: 2),
        receiptPageJson(status: 'PENDING_HANDOVER', total: 1),
        receiptPageJson(records: [receiptJson()], total: 2),
        receiptJson(allocations: [allocationJson()], arNos: ['AR1']),
        {
          ...receiptPageJson(total: 2),
          'pageNo': 2,
          'records': [secondRecord],
        },
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptsPage(service: ReceiptService(ApiService.instance)),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('RC20261030005'), findsOneWidget);
      expect(find.text('已传凭证'), findsOneWidget);
      expect(find.text('AR1'), findsNothing);
      expect(find.text('待交账 1'), findsOneWidget);
      expect(find.text('待确认 1'), findsOneWidget);
      expect(find.textContaining('10-30 10:02'), findsOneWidget);
      expect(find.textContaining('10:02 提交'), findsNothing);

      await tester.tap(
        find.byKey(const Key('receipts-status-PENDING_HANDOVER')),
      );
      await _pumpAsync(tester);
      expect(adapter.requests[1].data['filters'], {
        'status': 'PENDING_HANDOVER',
      });
      await tester.tap(find.byKey(const Key('receipts-status-ALL')));
      await _pumpAsync(tester);
      await tester.tap(find.byKey(const Key('receipt-row-RC20261030005')));
      await _pumpAsync(tester);
      expect(find.text('收款详情'), findsOneWidget);
      expect(find.text('应收分配快照'), findsOneWidget);
      expect(find.text('AR1'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('仍未完成财务确认', skipOffstage: false),
        300,
        scrollable: find.descendant(
          of: find.byKey(const Key('receipt-detail-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      expect(find.textContaining('仍未完成财务确认'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close).last);
      await _pumpAsync(tester);

      await tester.tap(find.byKey(const Key('receipts-load-more')));
      await _pumpAsync(tester);
      expect(adapter.requests.last.data['pageNo'], 2);
      expect(find.text('RC-PAGE-2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('下一页失败后保留错误且仅由手动重试继续请求', (tester) async {
      final firstRecords = List.generate(
        20,
        (index) => receiptJson(receiptNo: 'RC-FIRST-$index'),
      );
      final adapter = _RecordingAdapter([
        receiptPageJson(records: firstRecords, total: 21),
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/receipt/page'),
          type: DioExceptionType.unknown,
          message: '测试下一页网络异常',
        ),
        {
          ...receiptPageJson(total: 21),
          'pageNo': 2,
          'records': [receiptJson(receiptNo: 'RC-PAGE-2')],
        },
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptsPage(service: ReceiptService(ApiService.instance)),
        ),
      );
      await _pumpAsync(tester);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const Key('receipts-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await _pumpAsync(tester);

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.data['pageNo'], 2);
      expect(find.text('测试下一页网络异常'), findsOneWidget);
      final retry = find.text('重试加载下一页');
      await tester.ensureVisible(retry);
      await _pumpAsync(tester);
      expect(adapter.requests, hasLength(2));
      await tester.tap(retry);
      await _pumpAsync(tester);

      expect(adapter.requests, hasLength(3));
      expect(adapter.requests.last.data['pageNo'], 2);
      expect(find.text('RC-PAGE-2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已核销和已作废行按原型显示状态头像与作废金额/解锁', (tester) async {
      final adapter = _RecordingAdapter([
        receiptPageJson(
          records: [
            receiptJson(
              receiptNo: 'RC-DONE',
              status: 'RECONCILED',
              amount: '10.00',
              arNos: ['AR-DONE'],
              handoverNo: 'JZ202610280001',
              confirmedAt: '2026-10-28T16:20:00',
            ),
            receiptJson(
              receiptNo: 'RC-VOID',
              paymentMethod: 'CASH',
              status: 'VOID',
              amount: '20.00',
              arNos: ['AR-VOID'],
            ),
          ],
          total: 2,
        ),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptsPage(service: ReceiptService(ApiService.instance)),
        ),
      );
      await _pumpAsync(tester);

      expect(find.text('核'), findsOneWidget);
      expect(find.text('废'), findsOneWidget);
      expect(find.text('已解锁'), findsOneWidget);
      expect(find.text('AR-VOID'), findsNothing);
      expect(find.text('AR-DONE'), findsNothing);
      expect(find.text('JZ202610280001'), findsOneWidget);
      expect(find.textContaining('10-28 已交账'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('20.00')).style?.color,
        SalesColors.ink3,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('待处理收款填原因撤销，失败同键重试并回读作废与解锁', (tester) async {
      final voidReceipt = {
        ...receiptJson(paymentMethod: 'CASH', status: 'VOID', arNos: ['AR1']),
        'statusText': '已作废',
        'auditStatus': 'CANCELLED',
        'cancelReason': '录错金额',
      };
      final adapter = _RecordingAdapter([
        receiptPageJson(
          records: [
            receiptJson(paymentMethod: 'CASH', status: 'PENDING_HANDOVER'),
          ],
        ),
        receiptJson(paymentMethod: 'CASH', status: 'PENDING_HANDOVER'),
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/receipt/cancel'),
          type: DioExceptionType.unknown,
          message: '测试撤销网络异常',
        ),
        {
          'receiptNo': 'RC20261030005',
          'salesAppStatus': 'VOID',
          'statusText': '已作废',
          'cancelReason': '录错金额',
          'unlockedCount': 1,
          'alreadyCancelled': false,
        },
        voidReceipt,
        receiptPageJson(records: [voidReceipt]),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptsPage(service: ReceiptService(ApiService.instance)),
        ),
      );
      await _pumpAsync(tester);
      await tester.tap(find.byKey(const Key('receipt-row-RC20261030005')));
      await _pumpAsync(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('receipt-detail-cancel')),
        300,
        scrollable: find.descendant(
          of: find.byKey(const Key('receipt-detail-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.byKey(const Key('receipt-detail-cancel')));
      await _pumpAsync(tester);
      await tester.tap(find.byKey(const Key('receipt-cancel-confirm')));
      await _pumpAsync(tester);
      expect(find.text('请填写撤销原因'), findsOneWidget);
      expect(adapter.requests, hasLength(2));

      await tester.enterText(
        find.byKey(const Key('receipt-cancel-reason')),
        '录错金额',
      );
      await tester.tap(find.byKey(const Key('receipt-cancel-confirm')));
      await _pumpAsync(tester);
      expect(find.text('测试撤销网络异常'), findsOneWidget);
      expect(adapter.requests, hasLength(3));

      await tester.tap(find.byKey(const Key('receipt-detail-cancel')));
      await _pumpAsync(tester);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('receipt-cancel-reason')))
            .controller!
            .text,
        '录错金额',
      );
      await tester.tap(find.byKey(const Key('receipt-cancel-confirm')));
      await _pumpAsync(tester);
      final cancelRequests = adapter.requests
          .where((row) => row.path == '/sales/app/receipt/cancel')
          .toList();
      expect(cancelRequests, hasLength(2));
      expect(cancelRequests[0].data['clientRequestId'], isNotEmpty);
      expect(
        cancelRequests[1].data['clientRequestId'],
        cancelRequests[0].data['clientRequestId'],
      );
      expect(
        cancelRequests.every((row) => row.data['reason'] == '录错金额'),
        isTrue,
      );
      expect(find.text('已作废'), findsWidgets);
      expect(find.text('录错金额'), findsWidgets);
      expect(find.textContaining('1 笔应收已解锁'), findsOneWidget);
      expect(find.byKey(const Key('receipt-detail-recreate')), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close).last);
      await _pumpAsync(tester);
      expect(adapter.requests.last.path, '/sales/app/receipt/page');
      expect(find.text('已解锁'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('作废单重新登记进入原客户应收路由，不直接改写原单', (tester) async {
      final voidReceipt = {
        ...receiptJson(status: 'VOID'),
        'statusText': '已作废',
        'auditStatus': 'CANCELLED',
        'cancelReason': '录错金额',
      };
      final adapter = _RecordingAdapter([
        receiptPageJson(records: [voidReceipt]),
        voidReceipt,
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final router = GoRouter(
        initialLocation: '/receipts',
        routes: [
          GoRoute(
            path: '/receipts',
            builder: (_, __) =>
                ReceiptsPage(service: ReceiptService(ApiService.instance)),
          ),
          GoRoute(
            path: '/receivables/:customerCode',
            builder: (_, state) => Scaffold(
              body: Text(
                '应收路由：${state.pathParameters['customerCode']} / ${state.extra}',
              ),
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
      );
      await _pumpAsync(tester);
      await tester.tap(find.byKey(const Key('receipt-row-RC20261030005')));
      await _pumpAsync(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('receipt-detail-recreate')),
        300,
        scrollable: find.descendant(
          of: find.byKey(const Key('receipt-detail-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.byKey(const Key('receipt-detail-recreate')));
      await _pumpAsync(tester);

      expect(find.text('应收路由：C1 / 张记便利店'), findsOneWidget);
      expect(find.byKey(const Key('receipt-detail-cancel')), findsNothing);
      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests.every(
          (row) => row.path != '/sales/app/receipt/create',
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('首屏失败重试与关键字筛选均重新请求', (tester) async {
      final adapter = _RecordingAdapter([
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/receipt/page'),
          type: DioExceptionType.unknown,
          message: '测试收款网络异常',
        ),
        receiptPageJson(),
        receiptPageJson(records: const []),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ReceiptsPage(service: ReceiptService(ApiService.instance)),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('测试收款网络异常'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await _pumpAsync(tester);
      await tester.tap(find.byKey(const Key('receipts-filter')));
      await _pumpAsync(tester);
      await tester.enterText(
        find.byKey(const Key('receipts-keyword-input')),
        'AR1',
      );
      await tester.tap(find.byKey(const Key('receipts-keyword-submit')));
      await _pumpAsync(tester);
      expect(adapter.requests.last.data['filters'], {'keyword': 'AR1'});
      expect(find.text('没有符合条件的收款记录'), findsOneWidget);
    });
  });
}

Future<void> _pumpAsync(WidgetTester tester) async {
  // 网络替身与 SharedPreferences 使用微任务；有界推进避免繁忙指示器让测试永久 settle。
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

AppButton _submitButton(WidgetTester tester) =>
    tester.widget<AppButton>(find.byKey(const Key('receipt-submit')));

String _amountText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('receipt-amount')))
    .controller!
    .text;

String _allocationText(WidgetTester tester, int index) => tester
    .widget<TextField>(find.byKey(Key('receipt-allocation-$index')))
    .controller!
    .text;

class _FakePicker implements ReceiptProofPicker {
  final ReceiptProofFile? file;
  int calls = 0;

  _FakePicker(this.file);

  @override
  Future<ReceiptProofFile?> pick({required bool fromCamera}) async {
    calls++;
    return file;
  }
}

ReceiptDraft testDraft({List<ReceiptProof> proofs = const []}) => ReceiptDraft(
  clientRequestId: 'REQ-RECEIPT-1',
  customerCode: 'C1',
  customerName: '张记便利店',
  receivables: const [
    ReceiptDraftAr(arNo: 'AR1', sourceBill: 'FH1', unreceivedCents: 10000),
    ReceiptDraftAr(arNo: 'AR2', sourceBill: 'FH2', unreceivedCents: 5000),
  ],
  allocationCents: [10000, 5000],
  proofs: proofs,
);

ReceivableItem receivable(String arNo, double amount) => ReceivableItem(
  arId: arNo,
  arNo: arNo,
  sourceBill: 'FH-$arNo',
  arAmount: amount,
  receivedAmount: 0,
  unreceivedAmount: amount,
  selectable: true,
);

Map<String, dynamic> accountJson() => {
  'fundAccountId': 'FA-W',
  'fundAccountCode': 'WX',
  'fundAccountName': '公司微信',
  'paymentMethod': 'WECHAT',
  'paymentMethodText': '微信',
  'qrUrl': '',
  'accountName': '公司收款户',
  'accountNo': 'wx-001',
  'instruction': '付款后上传截图',
  'proofRequired': true,
  'cash': false,
};

Map<String, dynamic> allocationJson({
  String arNo = 'AR1',
  String amount = '100.00',
}) => {
  'arNo': arNo,
  'sourceBill': 'FH-$arNo',
  'allocatedAmount': amount,
  'unreceivedSnapshot': '100.00',
};

Map<String, dynamic> receiptJson({
  String receiptNo = 'RC20261030005',
  String paymentMethod = 'WECHAT',
  String status = 'PENDING_CONFIRM',
  Object? amount = '100.00',
  List<String>? arNos,
  List<Map<String, dynamic>>? allocations,
  String handoverNo = '',
  String confirmedAt = '',
}) => {
  'receiptId': 'R1',
  'receiptNo': receiptNo,
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'fundAccountId': 'FA-W',
  'fundAccountName': '公司微信',
  'paymentMethod': paymentMethod,
  'paymentMethodText': paymentMethod == 'CASH' ? '现金' : '微信',
  'accountName': '公司收款户',
  'accountNo': 'wx-001',
  'amount': amount,
  'status': status,
  'statusText': status == 'PENDING_HANDOVER' ? '已登记·待交账' : '已登记·待财务确认',
  'auditStatus': 'PENDING',
  'receiptDate': '2026-10-30',
  'createdAt': '2026-10-30T10:02:00',
  'warehouseName': '华东中心仓',
  'arNos': arNos ?? ['AR1'],
  'proofCount': 1,
  'handoverNo': handoverNo,
  'confirmedAt': confirmedAt,
  'allocations': allocations ?? [allocationJson()],
  'proofs': const [],
};

Map<String, dynamic> receiptPageJson({
  List<Map<String, dynamic>>? records,
  String? status,
  int total = 1,
}) => {
  'records': records ?? [receiptJson(status: status ?? 'PENDING_CONFIRM')],
  'pageNo': 1,
  'pageSize': 20,
  'total': total,
  'summary': {
    'all': 2,
    'PENDING_HANDOVER': 1,
    'PENDING_CONFIRM': 1,
    'RECONCILED': 0,
    'VOID': 0,
  },
};

class _FakeReceiptService extends ReceiptService {
  final List<ReceiptAccount> accountRows;
  final ReceiptRecord? createResult;
  final Object? createError;
  Map<String, dynamic>? lastCreate;
  int uploadCalls = 0;

  _FakeReceiptService({
    required this.accountRows,
    this.createResult,
    this.createError,
  }) : super(ApiService.instance);

  @override
  Future<List<ReceiptAccount>> accounts() async => accountRows;

  @override
  Future<ReceiptProof> uploadProof(ReceiptProofFile file) async {
    uploadCalls++;
    return const ReceiptProof(
      url: '/uploads/p.png',
      objectKey: 'SALES_APP/S001/RECEIPT/p.png',
    );
  }

  @override
  Future<ReceiptRecord> create({
    required String clientRequestId,
    required String customerCode,
    required String fundAccountId,
    required int amountCents,
    required List<ReceiptAllocationInput> allocations,
    required List<ReceiptProof> proofs,
    required String remark,
  }) async {
    lastCreate = {
      'clientRequestId': clientRequestId,
      'customerCode': customerCode,
      'fundAccountId': fundAccountId,
      'amount':
          '${amountCents ~/ 100}.${(amountCents % 100).toString().padLeft(2, '0')}',
      'allocations': allocations.map((row) => row.toJson()).toList(),
      'proofs': proofs.map((row) => row.toJson()).toList(),
      'remark': remark,
    };
    if (createError != null) throw createError!;
    return createResult!;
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
