import '../models/handover.dart';
import '../models/order.dart';
import 'money.dart';

/// 外发内容只取当前用户已可见的服务端单据快照，不包含内部主键、
/// 资金账号、审批凭据或其他客户信息。
String orderShareText(OrderDetail order) {
  final lines = <String>[
    '管理通销售订单',
    '订单号：${order.orderNo}',
    '客户：${order.customerName}',
    '状态：${order.progressText}',
    '订单金额：${order.amount == null ? '—' : formatMoneySymbol(order.amount!)}',
    '配送方式：${order.deliveryText}',
  ];
  if (order.details.isNotEmpty) {
    lines.add('商品明细：');
    for (final line in order.details) {
      lines.add(
        '- ${line.goodsName} ${formatQty(line.qty)}${line.unitName}'
        '${line.amount == null ? '' : '，${formatMoneySymbol(line.amount!)}'}',
      );
    }
  }
  return lines.join('\n');
}

String handoverShareText(HandoverRecord handover) {
  final lines = <String>[
    '管理通现金交账单',
    '交账单号：${handover.handoverNo}',
    '状态：${handover.statusText}',
    '业务员：${handover.salesmanName}',
    if (handover.warehouseName.isNotEmpty) '仓库：${handover.warehouseName}',
    '应交金额：${_cents(handover.expectedAmountCents)}',
    '实缴金额：${_cents(handover.actualAmountCents)}',
    if (handover.differenceAmountCents != null)
      '差异金额：${_cents(handover.differenceAmountCents)}',
  ];
  if (handover.receipts.isNotEmpty) {
    lines.add('收款明细：');
    for (final receipt in handover.receipts) {
      lines.add(
        '- ${receipt.receiptNo} ${receipt.customerName} '
        '${_cents(receipt.amountCents)}',
      );
    }
  }
  return lines.join('\n');
}

String _cents(int? value) =>
    value == null ? '—' : formatMoneyCentsSymbol(value);
