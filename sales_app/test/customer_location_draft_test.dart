import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/customer_change.dart';
import 'package:sales_app/models/customer_change_draft.dart';
import 'package:sales_app/models/customer_detail.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/customer_change_draft_store.dart';
import 'package:sales_app/services/customer_change_service.dart';
import 'package:sales_app/services/customer_service.dart';
import 'package:sales_app/services/receipt_proof_picker.dart';
import 'package:sales_app/services/visit_location_gateway.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/customer_change/customer_change_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('档案变更草稿区分未修改定位与真实定位变更', () {
    final untouched = CustomerChangeDraft.fromJson(
      _draft(contactName: '新联系人').toJson(),
    );
    expect(untouched.locationTouched, isFalse);
    expect(untouched.longitude, isNull);
    expect(untouched.latitude, isNull);

    final changed = CustomerChangeDraft.fromJson(
      _draft(locationTouched: true, longitude: 121.5, latitude: 31.25).toJson(),
    );
    expect(changed.locationTouched, isTrue);
    expect(changed.longitude, 121.5);
    expect(changed.latitude, 31.25);

    final legacyUntouched = CustomerChangeDraft.fromJson(
      {..._draft(contactName: '旧草稿联系人').toJson(), 'locationTouched': null}
        ..remove('locationTouched'),
    );
    expect(legacyUntouched.locationTouched, isFalse);
  });

  testWidgets('只改联系人的草稿冷恢复保留原定位且不提交定位字段', (tester) async {
    final service = _FakeChangeService();
    final store = _MemoryChangeStore()..draft = _draft(contactName: '新联系人');
    await _pumpChange(tester, service: service, store: store);

    expect(find.textContaining('当前档案定位：经度 121.474100'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('customer-change-submit')));

    expect(service.submissions, hasLength(1));
    expect(service.submissions.single['contactName'], '新联系人');
    expect(service.submissions.single['longitude'], isNull);
    expect(service.submissions.single['latitude'], isNull);
    expect(store.draft, isNull);
  });

  testWidgets('重新定位失败保留原坐标且仍展示真实错误', (tester) async {
    final service = _FakeChangeService();
    final gateway = _FailingLocationGateway();
    await _pumpChange(
      tester,
      service: service,
      store: _MemoryChangeStore(),
      gateway: gateway,
    );
    await tester.enterText(
      find.byKey(const Key('customer-change-contact')),
      '新联系人',
    );
    await _tap(tester, find.byKey(const Key('customer-change-relocate')));

    expect(gateway.calls, 1);
    expect(find.text('定位权限被拒绝'), findsOneWidget);
    expect(find.textContaining('当前档案定位：经度 121.474100'), findsOneWidget);

    await _tap(tester, find.byKey(const Key('customer-change-submit')));
    expect(service.submissions.single['contactName'], '新联系人');
    expect(service.submissions.single['longitude'], isNull);
    expect(service.submissions.single['latitude'], isNull);
  });

  testWidgets('原档案无定位且只填说明时不发送空变更申请', (tester) async {
    final service = _FakeChangeService();
    await _pumpChange(
      tester,
      service: service,
      store: _MemoryChangeStore(),
      detail: _detail(longitude: null, latitude: null),
    );
    await tester.enterText(
      find.byKey(const Key('customer-change-reason')),
      '仅补充说明',
    );
    await _tap(tester, find.byKey(const Key('customer-change-submit')));

    expect(service.submissions, isEmpty);
    expect(find.text('请至少提交一项可修改字段'), findsOneWidget);
  });

  testWidgets('相机权限拒绝显示真实错误且保留原表单', (tester) async {
    final picker = _DenyProofPicker();
    await _pumpChange(
      tester,
      service: _FakeChangeService(),
      store: _MemoryChangeStore(),
      proofPicker: picker,
    );
    await tester.enterText(
      find.byKey(const Key('customer-change-contact')),
      '拒绝后仍保留的联系人',
    );

    await _tap(tester, find.text('拍照'));

    expect(picker.calls, 1);
    expect(find.textContaining('相机权限被拒绝'), findsOneWidget);
    expect(find.text('拒绝后仍保留的联系人'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('档案变更读取客户详情原门店照片并允许清除', (tester) async {
    final service = _FakeChangeService();
    await _pumpChange(
      tester,
      service: service,
      store: _MemoryChangeStore(),
      detail: _detail(storePhotoUrl: '/api/uploads/SALES_APP/original.jpg'),
    );

    expect(find.text('当前照片已就绪'), findsOneWidget);
    expect(find.text('档案暂无门店照片'), findsNothing);
    expect(find.text('清除'), findsOneWidget);
  });
}

CustomerChangeDraft _draft({
  String? contactName,
  bool locationTouched = false,
  double? longitude,
  double? latitude,
}) => CustomerChangeDraft(
  clientRequestId: 'CHANGE-RID-1',
  customerCode: 'C1',
  contactName: contactName,
  mobile: null,
  locationTouched: locationTouched,
  longitude: longitude,
  latitude: latitude,
  storePhotoUrl: null,
  storePhotoObjectKey: null,
  addresses: null,
  reason: null,
);

CustomerDetail _detail({
  double? longitude = 121.4741,
  double? latitude = 31.2305,
  String? storePhotoUrl,
}) => CustomerDetail(
  customerId: 'CID1',
  customerCode: 'C1',
  customerName: '张记便利店',
  contactName: '原联系人',
  mobile: '13800000000',
  longitude: longitude,
  latitude: latitude,
  storePhotoUrl: storePhotoUrl,
  creditControlled: false,
);

Future<void> _pumpChange(
  WidgetTester tester, {
  required _FakeChangeService service,
  required _MemoryChangeStore store,
  CustomerDetail? detail,
  VisitLocationGateway? gateway,
  ReceiptProofPicker? proofPicker,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: SalesTheme.light,
      home: CustomerChangePage(
        customerCode: 'C1',
        service: service,
        draftStore: store,
        customerService: _FakeCustomerService(detail ?? _detail()),
        proofPicker: proofPicker,
        locationGateway: gateway,
      ),
    ),
  );
  await tester.pumpAndSettle();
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

class _FakeCustomerService extends CustomerService {
  _FakeCustomerService(this.detailValue) : super(ApiService.instance);

  final CustomerDetail detailValue;

  @override
  Future<CustomerDetail> detail(String customerCode) async => detailValue;
}

class _FakeChangeService extends CustomerChangeService {
  _FakeChangeService() : super(ApiService.instance);

  final List<Map<String, dynamic>> submissions = [];

  @override
  Future<CustomerChangeSubmitResult> submit({
    required String clientRequestId,
    required String customerCode,
    String? contactName,
    String? mobile,
    double? longitude,
    double? latitude,
    String? storePhotoUrl,
    String? storePhotoObjectKey,
    List<CustomerChangeAddress>? addresses,
    String? reason,
  }) async {
    submissions.add({
      'clientRequestId': clientRequestId,
      'customerCode': customerCode,
      'contactName': contactName,
      'mobile': mobile,
      'longitude': longitude,
      'latitude': latitude,
      'storePhotoUrl': storePhotoUrl,
      'storePhotoObjectKey': storePhotoObjectKey,
      'addresses': addresses,
      'reason': reason,
    });
    return const CustomerChangeSubmitResult(
      applyId: 'CA1',
      customerCode: 'C1',
      status: 'PENDING',
      baseHash: 'HASH1',
    );
  }
}

class _MemoryChangeStore extends CustomerChangeDraftStore {
  CustomerChangeDraft? draft;

  @override
  Future<CustomerChangeDraft?> load() async => draft;

  @override
  Future<void> save(CustomerChangeDraft value) async => draft = value;

  @override
  Future<void> clear(String clientRequestId) async {
    if (draft?.clientRequestId == clientRequestId) draft = null;
  }
}

class _DenyProofPicker implements ReceiptProofPicker {
  int calls = 0;

  @override
  Future<ReceiptProofFile?> pick({required bool fromCamera}) async {
    calls++;
    throw const FormatException('相机权限被拒绝，请到系统设置中允许管理通使用相机');
  }
}

class _FailingLocationGateway implements VisitLocationGateway {
  int calls = 0;

  @override
  Future<VisitLocation> locate() async {
    calls++;
    throw const VisitLocationException(
      VisitLocationFailure.permissionDenied,
      '定位权限被拒绝',
    );
  }
}
