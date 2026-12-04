import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/visit_record.dart';
import 'package:sales_app/services/visit_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/visit/visit_record_detail_page.dart';
import 'package:sales_app/ui/visit/visit_records_page.dart';

/// 拜访结果详情（只读）：真实数据展示、加载失败可重试；
/// 拜访记录行点击进入真实详情路由。
void main() {
  testWidgets('详情页展示服务端真实数据', (tester) async {
    final service = _FakeDetailService(_completedDetail());
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: VisitRecordDetailPage(recordId: 'VR-1', service: service),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('门店一'), findsOneWidget);
    expect(find.text('客户编码：C1'), findsOneWidget);
    expect(find.text('拜访编号：VR-1'), findsOneWidget);
    expect(find.text('有效拜访'), findsOneWidget);
    expect(find.text('开了订单'), findsOneWidget);
    expect(find.text('沟通了陈列与促销'), findsOneWidget);
    expect(find.text('SO-CHK-1'), findsOneWidget);
    expect(find.text('2026-11-01 09:00:00'), findsOneWidget);
  });

  testWidgets('详情页仅打卡记录展示不计有效说明', (tester) async {
    final service = _FakeDetailService(
      const VisitRecordDetail(
        recordId: 'VR-2',
        customerCode: 'C1',
        customerName: '门店一',
        checkinTime: '2026-11-01 08:30:00',
        leaveTime: '',
        status: 'VISITING',
        resultsRaw: '',
        communication: '',
        validVisit: false,
        planSource: 'SELF',
        refOrderNo: '',
        refReceiptNo: '',
        refApplyNo: '',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: VisitRecordDetailPage(recordId: 'VR-2', service: service),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('仅打卡'), findsOneWidget);
    expect(find.text('拜访结果'), findsNothing);
  });

  testWidgets('详情加载失败展示错误并可重试', (tester) async {
    final service = _FakeDetailService(_completedDetail())
      ..error = StateError('弱网失败');
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: VisitRecordDetailPage(recordId: 'VR-1', service: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('弱网失败'), findsOneWidget);

    service.error = null;
    await tester.tap(find.textContaining('重试'));
    await tester.pumpAndSettle();
    expect(find.text('有效拜访'), findsOneWidget);
  });

  testWidgets('拜访记录行点击进入真实详情路由', (tester) async {
    final router = GoRouter(
      initialLocation: '/visit/records',
      routes: [
        GoRoute(
          path: '/visit/records',
          builder: (_, __) => VisitRecordsPage(service: _FakeRecordsService()),
        ),
        GoRoute(
          path: '/visit/record/:recordId',
          builder: (_, state) =>
              Scaffold(body: Text('详情页 ${state.pathParameters['recordId']}')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(routerConfig: router, theme: SalesTheme.light),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('visit-record-row-VR-1')));
    await tester.pumpAndSettle();

    expect(find.text('详情页 VR-1'), findsOneWidget);
  });
}

VisitRecordDetail _completedDetail() => const VisitRecordDetail(
  recordId: 'VR-1',
  customerCode: 'C1',
  customerName: '门店一',
  checkinTime: '2026-11-01 09:00:00',
  leaveTime: '2026-11-01 10:05:00',
  status: 'COMPLETED',
  resultsRaw: 'ORDER,COMMUNICATION',
  communication: '沟通了陈列与促销',
  validVisit: true,
  planSource: 'SELF',
  refOrderNo: 'SO-CHK-1',
  refReceiptNo: '',
  refApplyNo: '',
  checkinLocation: VisitRecordLocation(
    longitude: 121.4737,
    latitude: 31.2304,
    accuracy: 10,
    referenceTime: '2026-10-31 09:00:12',
  ),
  leaveLocation: VisitRecordLocation(
    longitude: 121.4741,
    latitude: 31.2305,
    accuracy: 8.5,
    referenceTime: '2026-11-01T10:03:00+08:00',
  ),
);

class _FakeDetailService implements VisitService {
  final VisitRecordDetail data;
  Object? error;

  _FakeDetailService(this.data);

  @override
  Future<VisitRecordDetail> detail(String recordId) async {
    if (error != null) throw error!;
    return data;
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
  }) {
    throw UnimplementedError();
  }

  @override
  Future<VisitRecordsData> records({required String period}) {
    throw UnimplementedError();
  }
}

class _FakeRecordsService implements VisitService {
  @override
  Future<VisitRecordsData> records({required String period}) async {
    return const VisitRecordsData(
      period: 'THIS_WEEK',
      from: '2026-10-27 00:00:00',
      records: [
        VisitRecordItem(
          recordId: 'VR-1',
          customerCode: 'C1',
          customerName: '门店一',
          checkinTime: '2026-11-01 09:00:00',
          leaveTime: '2026-11-01 10:05:00',
          status: 'COMPLETED',
          resultsRaw: 'ORDER',
          communication: '',
          planSource: 'SELF',
          validVisit: true,
          photoCount: 1,
        ),
      ],
      stats: VisitRecordsStats(
        validCount: 1,
        checkinOnlyCount: 0,
        plannedCount: 1,
        completedCount: 1,
        completionRate: 100,
      ),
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
  }) {
    throw UnimplementedError();
  }

  @override
  Future<VisitRecordDetail> detail(String recordId) {
    throw UnimplementedError();
  }
}
