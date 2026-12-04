import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/visit_checkout_draft.dart';
import 'package:sales_app/models/visit_record.dart';
import 'package:sales_app/services/receipt_proof_picker.dart';
import 'package:sales_app/services/visit_checkout_draft_store.dart';
import 'package:sales_app/services/visit_location_gateway.dart';
import 'package:sales_app/services/visit_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/visit/visit_result_page.dart';

/// 轻拜访离店成功页「返回计划」应回真实计划页（/visit/plan），
/// 而不是错误地回到工作台（/home）。
void main() {
  testWidgets('相机权限拒绝显示真实错误且不产生离店副作用', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picker = _DenyProofPicker();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: VisitResultPage(
          recordId: 'VR-1',
          customerCode: 'C1',
          customerName: '门店一',
          service: _FakeVisitService(),
          draftStore: _MemoryCheckoutStore(),
          locationGateway: _FakeLocationGateway(),
          proofPicker: picker,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _tap(tester, find.text('拍照'));

    expect(picker.calls, 1);
    expect(find.textContaining('相机权限被拒绝'), findsOneWidget);
    expect(find.text('本次拜访已完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('离店成功页「返回计划」回到真实计划页', (tester) async {
    final router = GoRouter(
      initialLocation: '/visit/result',
      routes: [
        GoRoute(
          path: '/visit/result',
          builder: (_, __) => VisitResultPage(
            recordId: 'VR-1',
            customerCode: 'C1',
            customerName: '门店一',
            service: _FakeVisitService(),
            draftStore: _MemoryCheckoutStore(),
            locationGateway: _FakeLocationGateway(),
          ),
        ),
        GoRoute(
          path: '/visit/plan',
          builder: (_, __) => const Scaffold(body: Text('真实计划页')),
        ),
        GoRoute(
          path: '/home',
          builder: (_, __) => const Scaffold(body: Text('工作台')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(routerConfig: router, theme: SalesTheme.light),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('visit-result-COMMUNICATION')));
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('visit-checkout-submit')));
    expect(find.text('本次拜访已完成'), findsOneWidget);

    await tester.tap(find.text('返回计划'));
    await tester.pumpAndSettle();

    expect(router.routerDelegate.currentConfiguration.uri.path, '/visit/plan');
    expect(find.text('真实计划页'), findsOneWidget);
  });
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      250,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

const _location = VisitLocation(
  longitude: 121.4741,
  latitude: 31.2305,
  accuracy: 8.5,
  referenceTime: '2026-11-01T10:03:00+08:00',
);

class _DenyProofPicker implements ReceiptProofPicker {
  int calls = 0;

  @override
  Future<ReceiptProofFile?> pick({required bool fromCamera}) async {
    calls++;
    throw const FormatException('相机权限被拒绝，请到系统设置中允许管理通使用相机');
  }
}

class _FakeLocationGateway implements VisitLocationGateway {
  @override
  Future<VisitLocation> locate() async => _location;
}

class _FakeVisitService implements VisitService {
  @override
  Future<VisitCheckoutResult> checkout({
    required String clientRequestId,
    required String recordId,
    required List<String> results,
    String orderNo = '',
    String receiptNo = '',
    String applyNo = '',
    String communication = '',
    List<VisitPhoto> photos = const [],
    required double longitude,
    required double latitude,
    double? accuracy,
    required String referenceTime,
  }) async {
    return VisitCheckoutResult(
      recordId: recordId,
      status: 'COMPLETED',
      checkinTime: '2026-11-01 09:00:00',
      leaveTime: '2026-11-01 10:05:00',
      results: results.join(','),
      validVisit: true,
    );
  }

  @override
  Future<VisitCheckinResult> checkin({
    required String clientRequestId,
    required String customerCode,
    double? longitude,
    double? latitude,
    double? accuracy,
    String referenceTime = '',
  }) {
    throw UnimplementedError();
  }

  @override
  Future<VisitRecordsData> records({required String period}) {
    throw UnimplementedError();
  }

  @override
  Future<VisitRecordDetail> detail(String recordId) {
    throw UnimplementedError();
  }
}

class _MemoryCheckoutStore extends VisitCheckoutDraftStore {
  @override
  Future<VisitCheckoutDraft?> load() async => null;

  @override
  Future<void> save(VisitCheckoutDraft value) async {}

  @override
  Future<void> clear(String clientRequestId) async {}
}
