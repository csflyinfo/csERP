import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/customer.dart';
import 'package:sales_app/models/customer_detail.dart';
import 'package:sales_app/models/visit_plan.dart';
import 'package:sales_app/models/visit_plan_draft.dart';
import 'package:sales_app/services/customer_service.dart';
import 'package:sales_app/services/visit_plan_draft_store.dart';
import 'package:sales_app/services/visit_plan_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/visit/visit_plan_edit_page.dart';

void main() {
  testWidgets('顺序保存只提交待拜访明细并保留持久化幂等键', (tester) async {
    final service = _FakePlanService(_plans());
    final store = _MemoryDraftStore();

    await _pumpEditor(tester, service: service, store: store);
    expect(find.text('已完成门店'), findsNothing);
    await tester.tap(find.byKey(const Key('visit-plan-edit-up-C2')));
    await tester.enterText(
      find.byKey(const Key('visit-plan-edit-remark')),
      '上午先拜访重点门店',
    );
    await tester.tap(find.byKey(const Key('visit-plan-edit-save')));
    await tester.pumpAndSettle();

    expect(service.savedDates, ['2026-11-01']);
    expect(service.savedIds.single, isNotEmpty);
    expect(service.savedItems.single.map((item) => item.customerCode), [
      'C2',
      'C1',
    ]);
    expect(service.savedRemarks.single, '上午先拜访重点门店');
    expect(store.clearedDates, ['2026-11-01']);
  });

  testWidgets('保存失败保留同键草稿，重试不生成另一笔计划', (tester) async {
    final service = _FakePlanService(_plans())..saveError = StateError('弱网失败');
    final store = _MemoryDraftStore()
      ..drafts['2026-11-01'] = const VisitPlanDraft(
        date: '2026-11-01',
        customerCodes: ['C1'],
        remark: '保留草稿',
        clientRequestId: 'RID-STABLE-1',
      );
    var result = false;

    await _pumpEditor(
      tester,
      service: service,
      store: store,
      onSaved: () => result = true,
    );
    await tester.tap(find.byKey(const Key('visit-plan-edit-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('弱网失败'), findsOneWidget);
    expect(store.drafts['2026-11-01']?.clientRequestId, 'RID-STABLE-1');

    await tester.tap(find.byKey(const Key('visit-plan-edit-save')));
    await tester.pumpAndSettle();
    expect(service.savedIds, ['RID-STABLE-1', 'RID-STABLE-1']);

    service.saveError = null;
    await tester.tap(find.byKey(const Key('visit-plan-edit-save')));
    await tester.pumpAndSettle();
    expect(service.savedIds.last, 'RID-STABLE-1');
    expect(result, isTrue);
    expect(store.drafts.containsKey('2026-11-01'), isFalse);
  });

  testWidgets('新建计划未添加门店时拦截，不调用保存或显示空计划成功', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: null,
            remark: '',
            items: [],
          ),
        ],
      ),
    );
    final store = _MemoryDraftStore();
    var result = false;

    await _pumpEditor(
      tester,
      service: service,
      store: store,
      onSaved: () => result = true,
    );
    await tester.tap(find.byKey(const Key('visit-plan-edit-save')));
    await tester.pumpAndSettle();

    expect(find.text('请至少添加一家拜访门店'), findsOneWidget);
    expect(service.savedIds, isEmpty);
    expect(result, isFalse);
    expect(store.clearedDates, isEmpty);
    expect(find.byKey(const Key('visit-plan-edit-save')), findsOneWidget);
  });

  testWidgets('后台代建计划只读，不显示添加或保存入口', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'ADMIN',
            remark: '后台安排',
            items: [
              VisitPlanItem(
                itemId: 'P1',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '',
                status: 'PENDING',
                source: 'ADMIN',
                remark: '',
              ),
            ],
          ),
        ],
      ),
    );

    await _pumpEditor(tester, service: service, store: _MemoryDraftStore());

    expect(find.textContaining('该日计划由后台代建'), findsOneWidget);
    expect(find.byKey(const Key('visit-plan-edit-add')), findsNothing);
    expect(find.byKey(const Key('visit-plan-edit-save')), findsNothing);
    expect(service.savedIds, isEmpty);
  });
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required _FakePlanService service,
  required _MemoryDraftStore store,
  VoidCallback? onSaved,
}) async {
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
        path: '/home',
        builder: (context, _) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final saved = await context.push<bool>('/edit');
              if (saved == true) onSaved?.call();
            },
            child: const Text('打开编辑'),
          ),
        ),
      ),
      GoRoute(
        path: '/edit',
        builder: (_, __) => VisitPlanEditPage(
          service: service,
          customerService: _FakeCustomerService(),
          draftStore: store,
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    MaterialApp.router(routerConfig: router, theme: SalesTheme.light),
  );
  await tester.tap(find.text('打开编辑'));
  await tester.pumpAndSettle();
}

VisitPlansData _plans() => const VisitPlansData(
  days: [
    VisitPlanDay(
      date: '2026-11-01',
      source: 'SELF',
      remark: '',
      items: [
        VisitPlanItem(
          itemId: 'P1',
          customerCode: 'C1',
          customerName: '门店一',
          address: '',
          plannedAt: '09:00',
          status: 'PENDING',
          source: 'SELF',
          remark: '',
        ),
        VisitPlanItem(
          itemId: 'P2',
          customerCode: 'C2',
          customerName: '门店二',
          address: '',
          plannedAt: '10:00',
          status: 'PENDING',
          source: 'SELF',
          remark: '',
        ),
        VisitPlanItem(
          itemId: 'P3',
          customerCode: 'C3',
          customerName: '已完成门店',
          address: '',
          plannedAt: '',
          status: 'COMPLETED',
          source: 'SELF',
          remark: '',
        ),
      ],
    ),
  ],
);

class _FakePlanService implements VisitPlanService {
  final VisitPlansData data;
  Object? saveError;
  final List<String> savedIds = [];
  final List<String> savedDates = [];
  final List<String> savedRemarks = [];
  final List<List<VisitPlanItemInput>> savedItems = [];

  _FakePlanService(this.data);

  @override
  Future<VisitPlansData> list() async => data;

  @override
  Future<VisitPlanSaveResult> save({
    required String clientRequestId,
    required String date,
    required List<VisitPlanItemInput> items,
    String remark = '',
  }) async {
    savedIds.add(clientRequestId);
    savedDates.add(date);
    savedRemarks.add(remark);
    savedItems.add(items);
    if (saveError != null) throw saveError!;
    return VisitPlanSaveResult(
      date: date,
      itemCount: items.length,
      savedItems: const [],
    );
  }

  @override
  Future<VisitPlanQuickAddResult> quickAdd({
    required String clientRequestId,
    required String customerCode,
  }) {
    throw UnimplementedError();
  }
}

class _MemoryDraftStore extends VisitPlanDraftStore {
  final Map<String, VisitPlanDraft> drafts = {};
  final List<String> clearedDates = [];

  @override
  Future<VisitPlanDraft?> load(String date) async => drafts[date];

  @override
  Future<void> save(VisitPlanDraft draft) async {
    drafts[draft.date] = draft;
  }

  @override
  Future<void> clear(String date) async {
    drafts.remove(date);
    clearedDates.add(date);
  }
}

class _FakeCustomerService implements CustomerService {
  @override
  Future<CustomerDetail> detail(String customerCode) async => CustomerDetail(
    customerId: customerCode,
    customerCode: customerCode,
    customerName: '门店 $customerCode',
    creditControlled: false,
  );

  @override
  Future<CustomerPageData> page({
    required int pageNo,
    int pageSize = 20,
    Map<String, dynamic> filters = const {},
  }) {
    throw UnimplementedError();
  }

  @override
  Future<CustomerFilterOptions> filterOptions() {
    throw UnimplementedError();
  }

  @override
  Future<Map<String, dynamic>> quickAddVisit(String customerCode) {
    throw UnimplementedError();
  }
}
