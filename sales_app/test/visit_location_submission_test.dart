import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/visit_checkin_draft.dart';
import 'package:sales_app/models/visit_checkout_draft.dart';
import 'package:sales_app/models/visit_record.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/visit_checkin_draft_store.dart';
import 'package:sales_app/services/visit_checkout_draft_store.dart';
import 'package:sales_app/services/visit_location_gateway.dart';
import 'package:sales_app/services/visit_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/visit/visit_checkin_page.dart';
import 'package:sales_app/ui/visit/visit_result_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VisitService.checkout', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('离店请求包含真实定位坐标精度和原生采集时间', () async {
      final adapter = _RecordingAdapter();
      ApiService.instance.dio.httpClientAdapter = adapter;

      await VisitService(ApiService.instance).checkout(
        clientRequestId: 'CHECKOUT-RID-1',
        recordId: 'VR1',
        results: const ['COMMUNICATION'],
        communication: '已沟通陈列',
        longitude: 121.4741,
        latitude: 31.2305,
        accuracy: 8.5,
        referenceTime: '2026-11-01T10:03:00+08:00',
      );

      final request = adapter.requests.single;
      expect(request.path, '/sales/app/visit/checkout');
      expect(request.data['clientRequestId'], 'CHECKOUT-RID-1');
      expect(request.data['location'], {
        'longitude': 121.4741,
        'latitude': 31.2305,
        'accuracy': 8.5,
        'referenceTime': '2026-11-01T10:03:00+08:00',
      });
    });
  });

  testWidgets('离店定位失败时不调用服务端', (tester) async {
    final service = _FakeVisitService();
    final gateway = _FakeLocationGateway(
      error: const VisitLocationException(
        VisitLocationFailure.permissionDenied,
        '定位权限被拒绝',
      ),
    );
    await _pumpCheckout(tester, service: service, gateway: gateway);
    await tester.tap(find.byKey(const Key('visit-result-COMMUNICATION')));
    await _tap(tester, const Key('visit-checkout-submit'));

    expect(gateway.calls, 1);
    expect(service.checkoutRequests, isEmpty);
    await tester.fling(
      find.byKey(const Key('visit-result-form')),
      const Offset(0, 1200),
      3000,
    );
    await tester.pumpAndSettle();
    expect(find.text('定位权限被拒绝'), findsOneWidget);
  });

  testWidgets('离店服务失败重试复用同键同定位，成功后才清草稿', (tester) async {
    final service = _FakeVisitService()..checkoutError = StateError('弱网失败');
    final gateway = _FakeLocationGateway(
      locations: const [_locationOne, _locationTwo],
    );
    final store = _MemoryCheckoutStore();
    await _pumpCheckout(
      tester,
      service: service,
      gateway: gateway,
      store: store,
    );
    await tester.tap(find.byKey(const Key('visit-result-COMMUNICATION')));
    await _tap(tester, const Key('visit-checkout-submit'));

    expect(service.checkoutRequests, hasLength(1));
    expect(store.draft?.longitude, _locationOne.longitude);
    expect(store.draft?.referenceTime, _locationOne.referenceTime);

    service.checkoutError = null;
    await _tap(tester, const Key('visit-checkout-submit'));

    expect(gateway.calls, 1);
    expect(service.checkoutRequests, hasLength(2));
    expect(
      service.checkoutRequests[1]['clientRequestId'],
      service.checkoutRequests[0]['clientRequestId'],
    );
    expect(service.checkoutRequests[1]['longitude'], _locationOne.longitude);
    expect(service.checkoutRequests[1]['latitude'], _locationOne.latitude);
    expect(
      service.checkoutRequests[1]['referenceTime'],
      _locationOne.referenceTime,
    );
    expect(store.draft, isNull);
    expect(store.clearedIds, isNotEmpty);
    expect(find.text('本次拜访已完成'), findsOneWidget);
  });

  testWidgets('离店草稿冷恢复保留定位且无需重新定位', (tester) async {
    final service = _FakeVisitService();
    final gateway = _FakeLocationGateway(locations: const [_locationTwo]);
    final store = _MemoryCheckoutStore()
      ..draft = VisitCheckoutDraft(
        clientRequestId: 'CHECKOUT-COLD-1',
        recordId: 'VR1',
        customerCode: 'C1',
        customerName: '门店一',
        results: const ['COMMUNICATION'],
        orderNo: '',
        receiptNo: '',
        applyNo: '',
        communication: '恢复沟通记录',
        photos: const [],
        longitude: _locationOne.longitude,
        latitude: _locationOne.latitude,
        accuracy: _locationOne.accuracy,
        referenceTime: _locationOne.referenceTime,
      );
    await _pumpCheckout(
      tester,
      service: service,
      gateway: gateway,
      store: store,
    );
    await _tap(tester, const Key('visit-checkout-submit'));

    expect(gateway.calls, 0);
    expect(
      service.checkoutRequests.single['clientRequestId'],
      'CHECKOUT-COLD-1',
    );
    expect(
      service.checkoutRequests.single['longitude'],
      _locationOne.longitude,
    );
    expect(
      service.checkoutRequests.single['referenceTime'],
      _locationOne.referenceTime,
    );
    expect(store.draft, isNull);
  });

  testWidgets('签到服务失败重试复用同键同定位', (tester) async {
    final service = _FakeVisitService()..checkinError = StateError('弱网失败');
    final gateway = _FakeLocationGateway(
      locations: const [_locationOne, _locationTwo],
    );
    final store = _MemoryCheckinStore();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: VisitCheckinPage(
          customerCode: 'C1',
          customerName: '门店一',
          service: service,
          draftStore: store,
          locationGateway: gateway,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, const Key('visit-checkin-submit'));
    expect(store.draft?.clientRequestId, isNotEmpty);
    expect(store.draft?.longitude, _locationOne.longitude);

    service.checkinError = null;
    await _tap(tester, const Key('visit-checkin-submit'));

    expect(gateway.calls, 1);
    expect(service.checkinRequests, hasLength(2));
    expect(
      service.checkinRequests[1]['clientRequestId'],
      service.checkinRequests[0]['clientRequestId'],
    );
    expect(service.checkinRequests[1]['longitude'], _locationOne.longitude);
    expect(
      service.checkinRequests[1]['referenceTime'],
      _locationOne.referenceTime,
    );
    expect(store.draft, isNull);
    expect(find.text('签到成功'), findsOneWidget);
  });
}

const _locationOne = VisitLocation(
  longitude: 121.4741,
  latitude: 31.2305,
  accuracy: 8.5,
  referenceTime: '2026-11-01T10:03:00+08:00',
);

const _locationTwo = VisitLocation(
  longitude: 121.5,
  latitude: 31.3,
  accuracy: 20,
  referenceTime: '2026-11-01T10:04:00+08:00',
);

Future<void> _pumpCheckout(
  WidgetTester tester, {
  required _FakeVisitService service,
  required _FakeLocationGateway gateway,
  _MemoryCheckoutStore? store,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: SalesTheme.light,
      home: VisitResultPage(
        recordId: 'VR1',
        customerCode: 'C1',
        customerName: '门店一',
        service: service,
        draftStore: store ?? _MemoryCheckoutStore(),
        locationGateway: gateway,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Key key) async {
  final target = find.byKey(key);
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

class _FakeLocationGateway implements VisitLocationGateway {
  final List<VisitLocation> locations;
  final Object? error;
  int calls = 0;

  _FakeLocationGateway({this.locations = const [_locationOne], this.error});

  @override
  Future<VisitLocation> locate() async {
    calls++;
    if (error != null) throw error!;
    return locations[calls > locations.length
        ? locations.length - 1
        : calls - 1];
  }
}

class _FakeVisitService implements VisitService {
  Object? checkoutError;
  Object? checkinError;
  final List<Map<String, Object?>> checkoutRequests = [];
  final List<Map<String, Object?>> checkinRequests = [];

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
    checkoutRequests.add({
      'clientRequestId': clientRequestId,
      'recordId': recordId,
      'longitude': longitude,
      'latitude': latitude,
      'accuracy': accuracy,
      'referenceTime': referenceTime,
    });
    if (checkoutError != null) throw checkoutError!;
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
  }) async {
    checkinRequests.add({
      'clientRequestId': clientRequestId,
      'customerCode': customerCode,
      'longitude': longitude,
      'latitude': latitude,
      'accuracy': accuracy,
      'referenceTime': referenceTime,
    });
    if (checkinError != null) throw checkinError!;
    return VisitCheckinResult(
      recordId: 'VR1',
      customerCode: customerCode,
      customerName: '门店一',
      checkinTime: '2026-11-01 09:00:00',
      status: 'VISITING',
      repeated: false,
    );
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
  VisitCheckoutDraft? draft;
  final List<String> clearedIds = [];

  @override
  Future<VisitCheckoutDraft?> load() async => draft;

  @override
  Future<void> save(VisitCheckoutDraft value) async => draft = value;

  @override
  Future<void> clear(String clientRequestId) async {
    clearedIds.add(clientRequestId);
    if (draft?.clientRequestId == clientRequestId) draft = null;
  }
}

class _MemoryCheckinStore extends VisitCheckinDraftStore {
  VisitCheckinDraft? draft;

  @override
  Future<VisitCheckinDraft?> load() async => draft;

  @override
  Future<void> save(VisitCheckinDraft value) async => draft = value;

  @override
  Future<void> clear(String clientRequestId) async {
    if (draft?.clientRequestId == clientRequestId) draft = null;
  }
}

class _RecordedRequest {
  final String path;
  final Map<String, dynamic> data;

  const _RecordedRequest(this.path, this.data);
}

class _RecordingAdapter implements HttpClientAdapter {
  final List<_RecordedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(
      _RecordedRequest(
        options.path,
        Map<String, dynamic>.from(options.data as Map),
      ),
    );
    return ResponseBody.fromString(
      jsonEncode({
        'code': 0,
        'message': 'success',
        'data': {
          'recordId': 'VR1',
          'status': 'COMPLETED',
          'checkinTime': '2026-11-01 09:00:00',
          'leaveTime': '2026-11-01 10:05:00',
          'results': 'COMMUNICATION',
          'validVisit': true,
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
