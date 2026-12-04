import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/customer_change.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/customer_change_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/customer_change/customer_change_list_page.dart';

void main() {
  testWidgets('档案变更详情准确说明审核通过回写与驳回撤回不修改', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: CustomerChangeListPage(service: _FakeCustomerChangeService()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('customer-change-row-CA-APPROVED')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        '审核通过前客户档案仍按原值正常交易；审核通过后按变更内容回写，已驳回/已撤回不会修改正式档案。',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('不代表档案被修改'), findsNothing);
  });
}

class _FakeCustomerChangeService extends CustomerChangeService {
  _FakeCustomerChangeService() : super(ApiService.instance);

  static const _item = CustomerChangeListItem(
    applyId: 'CA-APPROVED',
    customerCode: 'K000001',
    customerName: '测试门店',
    status: 'APPROVED',
    reason: '',
    auditReason: '',
    summary: '联系人变更',
    auditedBy: '审核员',
    auditedAt: '2026-11-03 07:34:03',
    cancelledAt: '',
    createdAt: '2026-11-03 07:26:43',
  );

  @override
  Future<CustomerChangePageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
  }) async => const CustomerChangePageData(
    records: [_item],
    pageNo: 1,
    pageSize: 20,
    total: 1,
  );

  @override
  Future<CustomerChangeDetail> detail(String applyId) async =>
      const CustomerChangeDetail(
        applyId: 'CA-APPROVED',
        customerCode: 'K000001',
        customerName: '测试门店',
        status: 'APPROVED',
        reason: '',
        auditReason: '',
        baseHash: 'hash',
        auditedBy: '审核员',
        auditedAt: '2026-11-03 07:34:03',
        cancelledAt: '',
        createdAt: '2026-11-03 07:26:43',
        diff: [
          CustomerChangeDiffItem(field: '联系人', before: '旧联系人', after: '新联系人'),
        ],
      );
}
