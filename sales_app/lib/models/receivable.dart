/// 收款前应收选择模型（/sales/app/ar/page）。
/// 金额为 null 表示字段或商品数据权限未授予，不能当作 0。
library;

class ReceivableItem {
  final String arId;
  final String arNo;
  final String sourceBill;
  final double? arAmount;
  final double? receivedAmount;
  final double? unreceivedAmount;
  final String? dueDate;
  final String? billDate;
  final bool overdue;
  final int overdueDays;
  final String settleStatus;
  final String? settlingReceiptNo;
  final bool settling;
  final bool selectable;
  final String disabledReason;

  const ReceivableItem({
    required this.arId,
    required this.arNo,
    required this.sourceBill,
    this.arAmount,
    this.receivedAmount,
    this.unreceivedAmount,
    this.dueDate,
    this.billDate,
    this.overdue = false,
    this.overdueDays = 0,
    this.settleStatus = 'NORMAL',
    this.settlingReceiptNo,
    this.settling = false,
    this.selectable = true,
    this.disabledReason = '',
  });

  factory ReceivableItem.fromJson(Map<String, dynamic> j) => ReceivableItem(
    arId: _text(j['arId']),
    arNo: _text(j['arNo']),
    sourceBill: _text(j['sourceBill']),
    arAmount: _number(j['arAmount']),
    receivedAmount: _number(j['receivedAmount']),
    unreceivedAmount: _number(j['unreceivedAmount']),
    dueDate: _nullableText(j['dueDate']),
    billDate: _nullableText(j['billDate']),
    overdue: j['overdue'] == true || j['overdue'] == 1,
    overdueDays: _int(j['overdueDays']),
    settleStatus: _text(j['settleStatus']).isEmpty
        ? 'NORMAL'
        : _text(j['settleStatus']),
    settlingReceiptNo: _nullableText(j['settlingReceiptNo']),
    settling: j['settling'] == true || j['settling'] == 1,
    selectable: j['selectable'] == true || j['selectable'] == 1,
    disabledReason: _text(j['disabledReason']),
  );
}

class ReceivableSummary {
  final String customerCode;
  final String customerName;
  final String contactName;
  final String warehouseName;
  final int receivableCount;
  final double? totalUnreceived;
  final int overdueCount;
  final double? overdueAmount;
  final bool partialAmounts;

  const ReceivableSummary({
    this.customerCode = '',
    this.customerName = '',
    this.contactName = '',
    this.warehouseName = '',
    this.receivableCount = 0,
    this.totalUnreceived,
    this.overdueCount = 0,
    this.overdueAmount,
    this.partialAmounts = false,
  });

  factory ReceivableSummary.fromJson(Map<String, dynamic> j) =>
      ReceivableSummary(
        customerCode: _text(j['customerCode']),
        customerName: _text(j['customerName']),
        contactName: _text(j['contactName']),
        warehouseName: _text(j['warehouseName']),
        receivableCount: _int(j['receivableCount']),
        totalUnreceived: _number(j['totalUnreceived']),
        overdueCount: _int(j['overdueCount']),
        overdueAmount: _number(j['overdueAmount']),
        partialAmounts: j['partialAmounts'] == true || j['partialAmounts'] == 1,
      );
}

class ReceivablePageData {
  final List<ReceivableItem> records;
  final int pageNo;
  final int pageSize;
  final int total;
  final ReceivableSummary summary;

  const ReceivablePageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
    required this.summary,
  });

  factory ReceivablePageData.fromJson(Map<String, dynamic> j) {
    final rawRecords = j['records'];
    final rawSummary = j['summary'];
    return ReceivablePageData(
      records: rawRecords is List
          ? rawRecords
                .whereType<Map>()
                .map(
                  (row) =>
                      ReceivableItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
      summary: rawSummary is Map
          ? ReceivableSummary.fromJson(Map<String, dynamic>.from(rawSummary))
          : const ReceivableSummary(),
    );
  }
}

String _text(Object? value) => value?.toString() ?? '';

String? _nullableText(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String && value.isNotEmpty) return double.tryParse(value);
  return null;
}

int _int(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
