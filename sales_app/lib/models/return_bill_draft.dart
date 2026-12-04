/// 按单退货（BY_BILL）草稿：稳定 clientRequestId + 各行退货数量。
///
/// 与开单/按品退货草稿完全独立（不同 key、不同模型）：
/// 提交成功才清同键草稿；失败固定同键重试不会双单。
/// 明细快照不入草稿，恢复时按 sourceDetailId 回填到真实明细行上。
library;

class ReturnBillDraftLine {
  final String sourceDetailId;
  final String goodsCode;
  final int unitLevel;
  final double qty;

  const ReturnBillDraftLine({
    required this.sourceDetailId,
    required this.goodsCode,
    this.unitLevel = 1,
    this.qty = 0,
  });

  Map<String, dynamic> toJson() => {
    'sourceDetailId': sourceDetailId,
    'goodsCode': goodsCode,
    'unitLevel': unitLevel,
    'qty': qty,
  };

  factory ReturnBillDraftLine.fromJson(Map<String, dynamic> j) =>
      ReturnBillDraftLine(
        sourceDetailId: j['sourceDetailId']?.toString() ?? '',
        goodsCode: j['goodsCode']?.toString() ?? '',
        unitLevel: _int(j['unitLevel']),
        qty: _number(j['qty']) ?? 0,
      );
}

class ReturnBillDraft {
  final String clientRequestId;
  final String outboundNo;
  final String customerCode;
  final String customerName;
  final String returnReason;
  final String remark;
  final List<ReturnBillDraftLine> lines;
  final String updatedAt;

  const ReturnBillDraft({
    required this.clientRequestId,
    required this.outboundNo,
    required this.customerCode,
    this.customerName = '',
    this.returnReason = '',
    this.remark = '',
    this.lines = const [],
    this.updatedAt = '',
  });

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'outboundNo': outboundNo,
    'customerCode': customerCode,
    'customerName': customerName,
    'returnReason': returnReason,
    'remark': remark,
    'lines': lines.map((l) => l.toJson()).toList(growable: false),
    'updatedAt': updatedAt,
  };

  factory ReturnBillDraft.fromJson(Map<String, dynamic> j) {
    final raw = j['lines'];
    return ReturnBillDraft(
      clientRequestId: j['clientRequestId']?.toString() ?? '',
      outboundNo: j['outboundNo']?.toString() ?? '',
      customerCode: j['customerCode']?.toString() ?? '',
      customerName: j['customerName']?.toString() ?? '',
      returnReason: j['returnReason']?.toString() ?? '',
      remark: j['remark']?.toString() ?? '',
      lines: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => ReturnBillDraftLine.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : const <ReturnBillDraftLine>[],
      updatedAt: j['updatedAt']?.toString() ?? '',
    );
  }

  double? qtyOf(String sourceDetailId) {
    for (final l in lines) {
      if (l.sourceDetailId == sourceDetailId) return l.qty;
    }
    return null;
  }
}

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String && value.isNotEmpty) return double.tryParse(value);
  return null;
}

int _int(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 1;
}
