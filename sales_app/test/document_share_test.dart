import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/handover.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/native_device_service.dart';
import 'package:sales_app/services/order_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/handover/handover_detail_page.dart';
import 'package:sales_app/ui/order/order_detail_page.dart';
import 'package:sales_app/utils/document_share_text.dart';

void main() {
  test('分享文本使用真实单据快照且不包含资金账号', () {
    final orderText = orderShareText(_order());
    expect(orderText, contains('订单号：SO-1'));
    expect(orderText, contains('订单金额：¥1,465.00'));
    expect(orderText, contains('饮用水 24瓶，¥1,465.00'));

    final handoverText = handoverShareText(_handover());
    expect(handoverText, contains('交账单号：JZ-1'));
    expect(handoverText, contains('实缴金额：¥20.00'));
    expect(handoverText, contains('SK-1 门店一 ¥20.00'));
    expect(handoverText, isNot(contains('6222000011112222')));
  });

  testWidgets('订单详情通过系统分享真实订单文本', (tester) async {
    final device = _RecordingDeviceService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: OrderDetailPage(
          orderKey: 'SO-1',
          service: _FakeOrderService(),
          deviceService: device,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('order-detail-copy-no')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('order-share-system')));
    await tester.pumpAndSettle();

    expect(device.subject, '销售订单 SO-1');
    expect(device.text, orderShareText(_order()));
  });

  testWidgets('交账详情通过系统分享真实交账文本', (tester) async {
    final device = _RecordingDeviceService();
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: HandoverDetailPage(
          handoverNo: 'JZ-1',
          initial: _handover(),
          deviceService: device,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('handover-detail-share')));
    await tester.pumpAndSettle();

    expect(device.subject, '现金交账单 JZ-1');
    expect(device.text, handoverShareText(_handover()));
  });
}

OrderDetail _order() => const OrderDetail(
  orderId: 'internal-order-id',
  orderNo: 'SO-1',
  customerCode: 'C1',
  customerName: '门店一',
  salesman: '张三',
  salesmanCode: 'S001',
  warehouse: '华东仓',
  deliveryType: 'DELIVERY',
  amount: 1465,
  status: 'APPROVED',
  progressCode: 'WAIT_SHIP',
  progressText: '待发货',
  progressDescription: '订单已审核，等待出库',
  auditUser: '主管',
  creatorName: '张三',
  address: '测试地址',
  partialAmounts: false,
  details: [
    OrderDetailLine(
      goodsCode: 'G1',
      goodsName: '饮用水',
      unitName: '瓶',
      unitLevel: 1,
      qty: 24,
      price: 61.041666,
      amount: 1465,
    ),
  ],
  timeline: [],
  allowedActions: [],
);

HandoverRecord _handover() => const HandoverRecord(
  handoverNo: 'JZ-1',
  salesmanName: '张三',
  warehouseName: '华东仓',
  expectedAmountCents: 2000,
  actualAmountCents: 2000,
  differenceAmountCents: 0,
  receiptCount: 1,
  status: 'PENDING_CONFIRM',
  statusText: '待财务确认',
  receipts: [
    HandoverReceipt(
      receiptId: 'internal-receipt-id',
      receiptNo: 'SK-1',
      customerName: '门店一',
      amountCents: 2000,
      accountNo: '6222000011112222',
    ),
  ],
);

class _FakeOrderService extends OrderService {
  _FakeOrderService() : super(ApiService.instance);

  @override
  Future<OrderDetail> detail(String orderKey) async => _order();
}

class _RecordingDeviceService extends NativeDeviceService {
  String? text;
  String? subject;

  @override
  Future<bool> shareText({required String text, String subject = ''}) async {
    this.text = text;
    this.subject = subject;
    return true;
  }
}
