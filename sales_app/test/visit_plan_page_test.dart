import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/visit_plan.dart';
import 'package:sales_app/services/visit_plan_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/visit/visit_plan_page.dart';

/// 轻拜访计划页交互缺口回归：
/// 1) 后台代建（ADMIN）只锁编辑，本人签到仍允许；
/// 2) 拜访中明细凭真实 recordId 提供「继续离店」入口；
/// 3) 已完成明细凭真实 recordId 提供「查看详情」入口（不伪造数据）；
/// 4) 从签到/离店流程返回本页时静默刷新；
/// 5) 签到只写当天计划，未来日期待拜访明细不提供签到入口；
/// 6) 离店成功整栈回计划后，顶部返回在根路由回工作台；
/// 7) 消息深链按真实 planId 选中计划，不以消息文案猜日期。
void main() {
  testWidgets('根路由拜访计划的顶部返回可回工作台', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-03',
            source: 'SELF',
            remark: '',
            items: [],
          ),
        ],
      ),
    );
    await _pump(tester, _router(service));

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();

    expect(find.text('工作台首页'), findsOneWidget);
    expect(find.text('拜访计划'), findsNothing);
  });

  testWidgets('消息深链按 planId 选中对应的后台代建日期', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-03',
            planId: 'VP-TODAY',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI-TODAY',
                customerCode: 'C1',
                customerName: '今日门店',
                address: '',
                plannedAt: '',
                status: 'PENDING',
                source: 'SELF',
                remark: '',
              ),
            ],
          ),
          VisitPlanDay(date: '2026-11-04', source: null, remark: '', items: []),
          VisitPlanDay(
            date: '2026-11-05',
            planId: 'VP-ADMIN',
            source: 'ADMIN',
            remark: '后台消息计划',
            items: [
              VisitPlanItem(
                itemId: 'PI-ADMIN',
                customerCode: 'C2',
                customerName: '消息关联门店',
                address: '',
                plannedAt: '09:30',
                status: 'PENDING',
                source: 'ADMIN',
                remark: '后台代建明细',
              ),
            ],
          ),
        ],
      ),
    );
    await _pump(
      tester,
      _router(service, initialLocation: '/visit/plan?planId=VP-ADMIN'),
    );

    expect(find.text('消息关联门店'), findsOneWidget);
    expect(find.text('今日门店'), findsNothing);
    expect(find.textContaining('该日计划由后台代建'), findsOneWidget);
    expect(find.textContaining('后台消息计划'), findsOneWidget);
    expect(find.textContaining('未找到关联'), findsNothing);
  });

  testWidgets('消息关联计划不在七天窗口时明确提示', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-03',
            planId: 'VP-TODAY',
            source: 'SELF',
            remark: '',
            items: [],
          ),
        ],
      ),
    );
    await _pump(
      tester,
      _router(service, initialLocation: '/visit/plan?planId=VP-MISSING'),
    );

    expect(find.textContaining('未找到关联的拜访计划'), findsOneWidget);
    expect(find.text('当天暂无拜访计划'), findsOneWidget);
  });

  testWidgets('后台代建计划的待拜访明细仍可本人签到', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'ADMIN',
            remark: '后台安排',
            items: [
              VisitPlanItem(
                itemId: 'PI1',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '09:00',
                status: 'PENDING',
                source: 'ADMIN',
                remark: '',
              ),
            ],
          ),
        ],
      ),
    );
    final router = _router(service);
    await _pump(tester, router);

    expect(find.textContaining('该日计划由后台代建'), findsOneWidget);
    expect(find.text('签到'), findsOneWidget);

    await tester.tap(find.text('签到'));
    await tester.pumpAndSettle();

    expect(find.text('签到页 C1'), findsOneWidget);
  });

  testWidgets('自建计划待拜访明细显示签到按钮', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI1',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '09:00',
                status: 'PENDING',
                source: 'SELF',
                remark: '',
              ),
            ],
          ),
        ],
      ),
    );
    await _pump(tester, _router(service));
    expect(find.text('签到'), findsOneWidget);
  });

  testWidgets('未来日期的待拜访明细不提供当天签到入口', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [],
          ),
          VisitPlanDay(
            date: '2026-11-02',
            source: 'SELF',
            remark: '明日计划',
            items: [
              VisitPlanItem(
                itemId: 'PI-FUTURE',
                customerCode: 'C2',
                customerName: '明日门店',
                address: '',
                plannedAt: '09:00',
                status: 'PENDING',
                source: 'SELF',
                remark: '',
              ),
            ],
          ),
        ],
      ),
    );
    await _pump(tester, _router(service));

    await tester.tap(find.byKey(const Key('visit-plan-day-1')));
    await tester.pumpAndSettle();

    expect(find.text('明日门店'), findsOneWidget);
    expect(find.text('待拜访'), findsOneWidget);
    expect(find.text('签到'), findsNothing);
    expect(find.text('签到页 C2'), findsNothing);
  });

  testWidgets('拜访中明细凭真实记录号提供继续离店入口', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI2',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '',
                status: 'VISITING',
                source: 'SELF',
                remark: '',
                recordId: 'VR-CONTINUE-1',
              ),
            ],
          ),
        ],
      ),
    );
    final router = _router(service);
    await _pump(tester, router);

    expect(find.text('继续离店'), findsOneWidget);
    await tester.tap(find.text('继续离店'));
    await tester.pumpAndSettle();

    expect(find.text('离店页 VR-CONTINUE-1 C1 门店一'), findsOneWidget);
  });

  testWidgets('拜访中明细无记录号时保持提示不猜测跳转', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI2',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '',
                status: 'VISITING',
                source: 'SELF',
                remark: '',
              ),
            ],
          ),
        ],
      ),
    );
    await _pump(tester, _router(service));

    expect(find.text('已签到，等待完成离店'), findsOneWidget);
    expect(find.text('继续离店'), findsNothing);
  });

  testWidgets('已完成明细凭真实记录号提供查看详情入口', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI3',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '',
                status: 'COMPLETED',
                source: 'SELF',
                remark: '',
                recordId: 'VR-DONE-1',
              ),
            ],
          ),
        ],
      ),
    );
    final router = _router(service);
    await _pump(tester, router);

    expect(find.text('查看详情'), findsOneWidget);
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();

    expect(find.text('详情页 VR-DONE-1'), findsOneWidget);
  });

  testWidgets('从签到流程返回计划页时自动刷新', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI1',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '09:00',
                status: 'PENDING',
                source: 'SELF',
                remark: '',
              ),
            ],
          ),
        ],
      ),
    );
    final router = _router(service);
    await _pump(tester, router);
    expect(service.listCalls, 1);

    // 进入签到（页面停留期间不重复加载），再返回计划页 → 触发静默刷新
    await tester.tap(find.text('签到'));
    await tester.pumpAndSettle();
    expect(find.text('签到页 C1'), findsOneWidget);
    expect(service.listCalls, 1);

    router.pop();
    await tester.pumpAndSettle();
    expect(service.listCalls, 2);
  });

  testWidgets('从离店流程返回计划页时自动刷新', (tester) async {
    final service = _FakePlanService(
      const VisitPlansData(
        days: [
          VisitPlanDay(
            date: '2026-11-01',
            source: 'SELF',
            remark: '',
            items: [
              VisitPlanItem(
                itemId: 'PI2',
                customerCode: 'C1',
                customerName: '门店一',
                address: '',
                plannedAt: '',
                status: 'VISITING',
                source: 'SELF',
                remark: '',
                recordId: 'VR-CONTINUE-2',
              ),
            ],
          ),
        ],
      ),
    );
    final router = _router(service);
    await _pump(tester, router);
    expect(service.listCalls, 1);

    await tester.tap(find.text('继续离店'));
    await tester.pumpAndSettle();
    expect(find.text('离店页 VR-CONTINUE-2 C1 门店一'), findsOneWidget);

    router.pop();
    await tester.pumpAndSettle();
    expect(service.listCalls, 2);
  });
}

GoRouter _router(
  VisitPlanService service, {
  String initialLocation = '/visit/plan',
}) {
  return GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Text('工作台首页')),
      ),
      GoRoute(
        path: '/visit/plan',
        builder: (_, state) => VisitPlanPage(
          service: service,
          initialPlanId: state.uri.queryParameters['planId'],
        ),
      ),
      GoRoute(
        path: '/visit/checkin',
        builder: (_, state) => Scaffold(
          body: Text('签到页 ${state.uri.queryParameters['customerCode']}'),
        ),
      ),
      GoRoute(
        path: '/visit/result',
        builder: (_, state) => Scaffold(
          body: Text(
            '离店页 ${state.uri.queryParameters['recordId']} '
            '${state.uri.queryParameters['customerCode']} '
            '${state.uri.queryParameters['customerName']}',
          ),
        ),
      ),
      GoRoute(
        path: '/visit/record/:recordId',
        builder: (_, state) =>
            Scaffold(body: Text('详情页 ${state.pathParameters['recordId']}')),
      ),
    ],
  );
}

Future<void> _pump(WidgetTester tester, GoRouter router) async {
  await tester.pumpWidget(
    MaterialApp.router(routerConfig: router, theme: SalesTheme.light),
  );
  await tester.pumpAndSettle();
}

class _FakePlanService implements VisitPlanService {
  final VisitPlansData data;
  int listCalls = 0;

  _FakePlanService(this.data);

  @override
  Future<VisitPlansData> list() async {
    listCalls++;
    return data;
  }

  @override
  Future<VisitPlanSaveResult> save({
    required String clientRequestId,
    required String date,
    required List<VisitPlanItemInput> items,
    String remark = '',
  }) {
    throw UnimplementedError();
  }

  @override
  Future<VisitPlanQuickAddResult> quickAdd({
    required String clientRequestId,
    required String customerCode,
  }) {
    throw UnimplementedError();
  }
}
