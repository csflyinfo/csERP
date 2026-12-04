/// 收款账户、凭证、应收分配及真实收款单模型。
/// 金额为空表示被字段权限脱敏，不能当作 0。
library;

class ReceiptAccount {
  final String fundAccountId;
  final String fundAccountCode;
  final String fundAccountName;
  final String paymentMethod;
  final String paymentMethodText;
  final String qrUrl;
  final String accountName;
  final String accountNo;
  final String instruction;
  final bool proofRequired;
  final bool cash;

  const ReceiptAccount({
    required this.fundAccountId,
    this.fundAccountCode = '',
    this.fundAccountName = '',
    this.paymentMethod = '',
    this.paymentMethodText = '',
    this.qrUrl = '',
    this.accountName = '',
    this.accountNo = '',
    this.instruction = '',
    this.proofRequired = false,
    this.cash = false,
  });

  factory ReceiptAccount.fromJson(Map<String, dynamic> j) => ReceiptAccount(
    fundAccountId: _text(j['fundAccountId']),
    fundAccountCode: _text(j['fundAccountCode']),
    fundAccountName: _text(j['fundAccountName']),
    paymentMethod: _text(j['paymentMethod']),
    paymentMethodText: _text(j['paymentMethodText']),
    qrUrl: _text(j['qrUrl']),
    accountName: _text(j['accountName']),
    accountNo: _text(j['accountNo']),
    instruction: _text(j['instruction']),
    proofRequired: j['proofRequired'] == true || j['proofRequired'] == 1,
    cash: j['cash'] == true || j['cash'] == 1 || j['paymentMethod'] == 'CASH',
  );
}

class ReceiptProof {
  final String url;
  final String objectKey;

  const ReceiptProof({required this.url, required this.objectKey});

  factory ReceiptProof.fromJson(Map<String, dynamic> j) =>
      ReceiptProof(url: _text(j['url']), objectKey: _text(j['objectKey']));

  Map<String, dynamic> toJson() => {'url': url, 'objectKey': objectKey};
}

class ReceiptAllocationInput {
  final String arNo;
  final int amountCents;

  const ReceiptAllocationInput({required this.arNo, required this.amountCents});

  Map<String, dynamic> toJson() => {
    'arNo': arNo,
    'amount': _centsText(amountCents),
  };
}

class ReceiptAllocation {
  final String arNo;
  final String sourceBill;
  final double? allocatedAmount;
  final double? unreceivedSnapshot;

  const ReceiptAllocation({
    required this.arNo,
    this.sourceBill = '',
    this.allocatedAmount,
    this.unreceivedSnapshot,
  });

  factory ReceiptAllocation.fromJson(Map<String, dynamic> j) =>
      ReceiptAllocation(
        arNo: _text(j['arNo']),
        sourceBill: _text(j['sourceBill']),
        allocatedAmount: _number(j['allocatedAmount']),
        unreceivedSnapshot: _number(j['unreceivedSnapshot']),
      );
}

class ReceiptRecord {
  final String receiptId;
  final String receiptNo;
  final String customerCode;
  final String customerName;
  final String fundAccountId;
  final String fundAccountName;
  final String paymentMethod;
  final String paymentMethodText;
  final String accountName;
  final String accountNo;
  final String qrUrl;
  final String instruction;
  final double? amount;
  final String status;
  final String statusText;
  final String auditStatus;
  final String remark;
  final String cancelReason;
  final String receiptDate;
  final String createdAt;
  final String handoverNo;
  final String confirmedAt;
  final String warehouseName;
  final List<String> arNos;
  final int proofCount;
  final List<ReceiptAllocation> allocations;
  final List<ReceiptProof> proofs;

  const ReceiptRecord({
    required this.receiptNo,
    this.receiptId = '',
    this.customerCode = '',
    this.customerName = '',
    this.fundAccountId = '',
    this.fundAccountName = '',
    this.paymentMethod = '',
    this.paymentMethodText = '',
    this.accountName = '',
    this.accountNo = '',
    this.qrUrl = '',
    this.instruction = '',
    this.amount,
    this.status = '',
    this.statusText = '',
    this.auditStatus = '',
    this.remark = '',
    this.cancelReason = '',
    this.receiptDate = '',
    this.createdAt = '',
    this.handoverNo = '',
    this.confirmedAt = '',
    this.warehouseName = '',
    this.arNos = const [],
    this.proofCount = 0,
    this.allocations = const [],
    this.proofs = const [],
  });

  bool get cash => paymentMethod == 'CASH';
  bool get pending =>
      status == 'PENDING_HANDOVER' || status == 'PENDING_CONFIRM';

  /// 已交账现金不在此列，须先由财务驳回；最终权限和状态仍由服务端复核。
  bool get cancellable => pending;

  factory ReceiptRecord.fromJson(Map<String, dynamic> j) => ReceiptRecord(
    receiptId: _text(j['receiptId']),
    receiptNo: _text(j['receiptNo']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    fundAccountId: _text(j['fundAccountId']),
    fundAccountName: _text(j['fundAccountName']),
    paymentMethod: _text(j['paymentMethod']),
    paymentMethodText: _text(j['paymentMethodText']),
    accountName: _text(j['accountName']),
    accountNo: _text(j['accountNo']),
    qrUrl: _text(j['qrUrl']),
    instruction: _text(j['instruction']),
    amount: _number(j['amount']),
    status: _text(j['status']),
    statusText: _text(j['statusText']),
    auditStatus: _text(j['auditStatus']),
    remark: _text(j['remark']),
    cancelReason: _text(j['cancelReason']),
    receiptDate: _text(j['receiptDate']),
    createdAt: _text(j['createdAt']),
    handoverNo: _text(j['handoverNo']),
    confirmedAt: _text(j['confirmedAt']),
    warehouseName: _text(j['warehouseName']),
    arNos: j['arNos'] is List
        ? (j['arNos'] as List).map(_text).where((s) => s.isNotEmpty).toList()
        : const [],
    proofCount: _int(j['proofCount']),
    allocations: _mapList(j['allocations'], ReceiptAllocation.fromJson),
    proofs: _mapList(j['proofs'], ReceiptProof.fromJson),
  );
}

class ReceiptCancellationResult {
  final String receiptNo;
  final String status;
  final String cancelReason;
  final int unlockedCount;
  final bool alreadyCancelled;

  const ReceiptCancellationResult({
    required this.receiptNo,
    required this.status,
    this.cancelReason = '',
    this.unlockedCount = 0,
    this.alreadyCancelled = false,
  });

  factory ReceiptCancellationResult.fromJson(Map<String, dynamic> j) =>
      ReceiptCancellationResult(
        receiptNo: _text(j['receiptNo']),
        status: _text(j['salesAppStatus']),
        cancelReason: _text(j['cancelReason']),
        unlockedCount: _int(j['unlockedCount']),
        alreadyCancelled: j['alreadyCancelled'] == true,
      );
}

class ReceiptPageData {
  final List<ReceiptRecord> records;
  final int pageNo;
  final int pageSize;
  final int total;
  final Map<String, int> statusCounts;

  const ReceiptPageData({
    required this.records,
    this.pageNo = 1,
    this.pageSize = 20,
    this.total = 0,
    this.statusCounts = const {},
  });

  int countOf(String status) => statusCounts[status] ?? 0;

  factory ReceiptPageData.fromJson(Map<String, dynamic> j) {
    final summary = j['summary'];
    final counts = <String, int>{};
    if (summary is Map) {
      for (final entry in summary.entries) {
        counts[entry.key.toString()] = _int(entry.value);
      }
    }
    return ReceiptPageData(
      records: _mapList(j['records'], ReceiptRecord.fromJson),
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
      statusCounts: counts,
    );
  }
}

String _centsText(int cents) {
  final sign = cents < 0 ? '-' : '';
  final abs = cents.abs();
  return '$sign${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

List<T> _mapList<T>(Object? raw, T Function(Map<String, dynamic>) convert) =>
    raw is List
    ? raw
          .whereType<Map>()
          .map((row) => convert(Map<String, dynamic>.from(row)))
          .toList(growable: false)
    : const [];

String _text(Object? value) => value?.toString() ?? '';
double? _number(Object? value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
}

int _int(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
