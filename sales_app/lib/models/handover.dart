/// 现金交账、收款快照与状态历史。金额统一使用整数分，避免金融请求经过 double。
library;

class HandoverAllocation {
  final String arNo;
  final String sourceBill;
  final int? allocatedAmountCents;

  const HandoverAllocation({
    required this.arNo,
    this.sourceBill = '',
    this.allocatedAmountCents,
  });

  factory HandoverAllocation.fromJson(Map<String, dynamic> j) =>
      HandoverAllocation(
        arNo: _text(j['arNo']),
        sourceBill: _text(j['sourceBill']),
        allocatedAmountCents: parseMoneyCents(j['allocatedAmount']),
      );
}

class HandoverReceipt {
  final String receiptId;
  final String receiptNo;
  final String customerCode;
  final String customerName;
  final int? amountCents;
  final String status;
  final String statusText;
  final String auditStatus;
  final String currentHandoverNo;
  final String fundAccountName;
  final String accountName;
  final String accountNo;
  final String remark;
  final String createdAt;
  final List<String> arNos;
  final List<HandoverAllocation> allocations;

  const HandoverReceipt({
    required this.receiptId,
    required this.receiptNo,
    this.customerCode = '',
    this.customerName = '',
    this.amountCents,
    this.status = '',
    this.statusText = '',
    this.auditStatus = '',
    this.currentHandoverNo = '',
    this.fundAccountName = '',
    this.accountName = '',
    this.accountNo = '',
    this.remark = '',
    this.createdAt = '',
    this.arNos = const [],
    this.allocations = const [],
  });

  factory HandoverReceipt.fromJson(Map<String, dynamic> j) => HandoverReceipt(
    receiptId: _text(j['receiptId']),
    receiptNo: _text(j['receiptNo']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    amountCents: parseMoneyCents(j['amount']),
    status: _text(j['status']),
    statusText: _text(j['statusText']),
    auditStatus: _text(j['auditStatus']),
    currentHandoverNo: _text(j['currentHandoverNo']),
    fundAccountName: _text(j['fundAccountName']),
    accountName: _text(j['accountName']),
    accountNo: _text(j['accountNo']),
    remark: _text(j['remark']),
    createdAt: _text(j['createdAt']),
    arNos: j['arNos'] is List
        ? (j['arNos'] as List)
              .map(_text)
              .where((value) => value.isNotEmpty)
              .toList(growable: false)
        : const [],
    allocations: _mapList(j['allocations'], HandoverAllocation.fromJson),
  );
}

class HandoverCandidates {
  final List<HandoverReceipt> records;
  final int? expectedAmountCents;

  const HandoverCandidates({
    required this.records,
    required this.expectedAmountCents,
  });

  factory HandoverCandidates.fromJson(Map<String, dynamic> j) =>
      HandoverCandidates(
        records: _mapList(j['records'], HandoverReceipt.fromJson),
        expectedAmountCents: parseMoneyCents(j['expectedAmount']),
      );
}

class HandoverHistory {
  final String action;
  final String fromStatus;
  final String toStatus;
  final String operatorName;
  final String remark;
  final String createdAt;

  const HandoverHistory({
    required this.action,
    this.fromStatus = '',
    this.toStatus = '',
    this.operatorName = '',
    this.remark = '',
    this.createdAt = '',
  });

  factory HandoverHistory.fromJson(Map<String, dynamic> j) => HandoverHistory(
    action: _text(j['action']),
    fromStatus: _text(j['fromStatus']),
    toStatus: _text(j['toStatus']),
    operatorName: _text(j['operatorName']),
    remark: _text(j['remark']),
    createdAt: _text(j['createdAt']),
  );
}

class HandoverRecord {
  final String handoverId;
  final String handoverNo;
  final String employeeId;
  final String salesmanCode;
  final String salesmanName;
  final String warehouseId;
  final String warehouseName;
  final int? expectedAmountCents;
  final int? actualAmountCents;
  final int? differenceAmountCents;
  final bool hasDifference;
  final int receiptCount;
  final String status;
  final String statusText;
  final String remark;
  final String financeRemark;
  final String rejectReason;
  final String confirmedBy;
  final String confirmedAt;
  final String submittedAt;
  final List<HandoverReceipt> receipts;
  final List<HandoverHistory> history;

  const HandoverRecord({
    required this.handoverNo,
    this.handoverId = '',
    this.employeeId = '',
    this.salesmanCode = '',
    this.salesmanName = '',
    this.warehouseId = '',
    this.warehouseName = '',
    this.expectedAmountCents,
    this.actualAmountCents,
    this.differenceAmountCents,
    this.hasDifference = false,
    this.receiptCount = 0,
    this.status = '',
    this.statusText = '',
    this.remark = '',
    this.financeRemark = '',
    this.rejectReason = '',
    this.confirmedBy = '',
    this.confirmedAt = '',
    this.submittedAt = '',
    this.receipts = const [],
    this.history = const [],
  });

  factory HandoverRecord.fromJson(Map<String, dynamic> j) {
    final difference = parseMoneyCents(j['differenceAmount']);
    return HandoverRecord(
      handoverId: _text(j['handoverId']),
      handoverNo: _text(j['handoverNo']),
      employeeId: _text(j['employeeId']),
      salesmanCode: _text(j['salesmanCode']),
      salesmanName: _text(j['salesmanName']),
      warehouseId: _text(j['warehouseId']),
      warehouseName: _text(j['warehouseName']),
      expectedAmountCents: parseMoneyCents(j['expectedAmount']),
      actualAmountCents: parseMoneyCents(j['actualAmount']),
      differenceAmountCents: difference,
      hasDifference: j['hasDifference'] == true || (difference ?? 0) != 0,
      receiptCount: _int(j['receiptCount']),
      status: _text(j['status']),
      statusText: _text(j['statusText']),
      remark: _text(j['remark']),
      financeRemark: _text(j['financeRemark']),
      rejectReason: _text(j['rejectReason']),
      confirmedBy: _text(j['confirmedBy']),
      confirmedAt: _text(j['confirmedAt']),
      submittedAt: _text(j['submittedAt']),
      receipts: _mapList(j['receipts'], HandoverReceipt.fromJson),
      history: _mapList(j['history'], HandoverHistory.fromJson),
    );
  }
}

class HandoverPageData {
  final List<HandoverRecord> records;
  final int pageNo;
  final int pageSize;
  final int total;
  final Map<String, int> statusCounts;

  const HandoverPageData({
    required this.records,
    this.pageNo = 1,
    this.pageSize = 20,
    this.total = 0,
    this.statusCounts = const {},
  });

  factory HandoverPageData.fromJson(Map<String, dynamic> j) {
    final counts = <String, int>{};
    if (j['summary'] is Map) {
      for (final entry in (j['summary'] as Map).entries) {
        counts[entry.key.toString()] = _int(entry.value);
      }
    }
    return HandoverPageData(
      records: _mapList(j['records'], HandoverRecord.fromJson),
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
      statusCounts: counts,
    );
  }
}

/// 将后端十进制元金额解析为整数分；非法或超过两位小数时不猜测金额。
int? parseMoneyCents(Object? raw) {
  if (raw == null) return null;
  final text = raw.toString().trim();
  final match = RegExp(r'^(-?)(\d+)(?:\.(\d{1,2}))?$').firstMatch(text);
  if (match == null) return null;
  final whole = int.tryParse(match.group(2)!);
  if (whole == null) return null;
  final fraction = (match.group(3) ?? '').padRight(2, '0');
  final cents = whole * 100 + (fraction.isEmpty ? 0 : int.parse(fraction));
  return match.group(1) == '-' ? -cents : cents;
}

String moneyCentsText(int cents) {
  final abs = cents.abs();
  return '${cents < 0 ? '-' : ''}${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

List<T> _mapList<T>(Object? raw, T Function(Map<String, dynamic>) convert) =>
    raw is List
    ? raw
          .whereType<Map>()
          .map((row) => convert(Map<String, dynamic>.from(row)))
          .toList(growable: false)
    : const [];

String _text(Object? value) => value?.toString() ?? '';
int _int(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
