import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/models/customer_apply.dart';
import 'package:sales_app/models/customer_apply_draft.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/customer_apply_draft_store.dart';
import 'package:sales_app/services/customer_apply_service.dart';
import 'package:sales_app/services/receipt_proof_picker.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/customer_apply/customer_apply_page.dart';

void main() {
  testWidgets('恢复的相对门店照片按当前 API 源预览并携带同源令牌', (tester) async {
    ApiService.instance.setToken('widget-test-token');
    addTearDown(ApiService.instance.clearToken);
    final store = _MemoryApplyStore(_draft());
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: CustomerApplyPage(
          service: _FakeApplyService(),
          draftStore: store,
          proofPicker: _FakeProofPicker(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('customer-apply-photo')),
      350,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('customer-apply-form')),
            matching: find.byType(Scrollable),
          )
          .first,
    );

    final image = tester.widget<Image>(
      find.byKey(const Key('customer-apply-photo')),
    );
    final provider = image.image as NetworkImage;
    final api = Uri.parse(AppConfig.apiBase);
    final origin = Uri(scheme: api.scheme, host: api.host, port: api.port);
    final contextPath = api.path.endsWith('/')
        ? api.path.substring(0, api.path.length - 1)
        : api.path;
    expect(
      provider.url,
      origin
          .resolve('$contextPath/uploads/SALES_APP/S001/CUSTOMER/store.jpg')
          .toString(),
    );
    expect(provider.headers?['Authorization'], 'Bearer widget-test-token');
  });

  testWidgets('390px 视口已有门店照片时操作按钮不横向溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: CustomerApplyPage(
          service: _FakeApplyService(),
          draftStore: _MemoryApplyStore(_draft()),
          proofPicker: _FakeProofPicker(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('重拍'),
      350,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('customer-apply-form')),
            matching: find.byType(Scrollable),
          )
          .first,
    );

    expect(find.text('重拍'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相机权限拒绝显示真实错误且不进入上传', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picker = _FakeProofPicker()
      ..error = const FormatException('相机权限被拒绝，请到系统设置中允许管理通使用相机');
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: CustomerApplyPage(
          service: _FakeApplyService(),
          draftStore: _MemoryApplyStore(null),
          proofPicker: picker,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _tap(tester, find.text('拍照'));

    expect(picker.calls, 1);
    expect(find.textContaining('相机权限被拒绝'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交申请调用业务服务而不是相册，成功后显示真实申请号', (tester) async {
    final service = _FakeApplyService();
    final store = _MemoryApplyStore(_draft());
    final picker = _FakeProofPicker();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: CustomerApplyPage(
          service: service,
          draftStore: store,
          proofPicker: picker,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final submit = find.text('提交申请');
    await tester.scrollUntilVisible(
      submit,
      350,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('customer-apply-form')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(service.submitCalls, 1);
    expect(service.lastRequestId, 'apply-request-1');
    expect(picker.calls, 0);
    expect(store.clearedIds, ['apply-request-1']);
    expect(find.text('申请已提交'), findsOneWidget);
    expect(find.text('CAPP202611010001'), findsOneWidget);
    expect(find.text('提交申请'), findsNothing);
  });
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      300,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

CustomerApplyDraft _draft() => const CustomerApplyDraft(
  clientRequestId: 'apply-request-1',
  customerName: '测试新店',
  contactName: '店主',
  mobile: '13900000103',
  detailAddress: '测试路 1 号',
  channelType: '流通',
  estimatedLevel: '重点',
  longitude: 121.475,
  latitude: 31.2314,
  storePhotoUrl: '/uploads/SALES_APP/S001/CUSTOMER/store.jpg',
  storePhotoObjectKey: 'SALES_APP/S001/CUSTOMER/store.jpg',
);

class _FakeApplyService extends CustomerApplyService {
  _FakeApplyService() : super(ApiService.instance);

  int submitCalls = 0;
  String? lastRequestId;

  @override
  Future<CustomerApplySubmitResult> submit({
    required String clientRequestId,
    required String customerName,
    required String contactName,
    required String mobile,
    required String detailAddress,
    required String channelType,
    required String estimatedLevel,
    required double? longitude,
    required double? latitude,
    required String storePhotoUrl,
    required String storePhotoObjectKey,
  }) async {
    submitCalls++;
    lastRequestId = clientRequestId;
    return CustomerApplySubmitResult(
      applyId: 'CA1',
      applyNo: 'CAPP202611010001',
      status: 'PENDING',
      customerName: customerName,
      createdAt: '2026-11-01 12:40:00',
    );
  }
}

class _MemoryApplyStore extends CustomerApplyDraftStore {
  _MemoryApplyStore(this.draft);

  CustomerApplyDraft? draft;
  final List<String> clearedIds = [];

  @override
  Future<CustomerApplyDraft?> load() async => draft;

  @override
  Future<void> save(CustomerApplyDraft value) async => draft = value;

  @override
  Future<void> clear(String clientRequestId) async {
    clearedIds.add(clientRequestId);
    if (draft?.clientRequestId == clientRequestId) draft = null;
  }
}

class _FakeProofPicker implements ReceiptProofPicker {
  int calls = 0;
  FormatException? error;

  @override
  Future<ReceiptProofFile?> pick({required bool fromCamera}) async {
    calls++;
    if (error != null) throw error!;
    return null;
  }
}
