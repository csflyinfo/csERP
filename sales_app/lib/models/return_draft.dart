/// 按品退货（BY_GOODS）草稿：clientRequestId 幂等键 + 退货购物车。
///
/// 草稿独立于开单草稿（OrderDraft）：键不同、存储 key 不同，
/// 销售会话与退货会话互不覆盖。价格快照允许为 null（脱敏），
/// 提交前未调整价格的行由服务端按默认价裁决。
library;

class ReturnDraftLine {
  final String goodsCode;
  final String goodsName;
  final String spec;
  final String unitName;
  final int unitLevel;
  final double convertQty;
  final double? price; // 服务端快照价；用户调整后为调整价
  final String? priceAdjustReason;
  final String? lineReason;
  final double qty;

  const ReturnDraftLine({
    required this.goodsCode,
    this.goodsName = '',
    this.spec = '',
    this.unitName = '',
    this.unitLevel = 1,
    this.convertQty = 1,
    this.price,
    this.priceAdjustReason,
    this.lineReason,
    required this.qty,
  });

  Map<String, dynamic> toJson() => {
    'goodsCode': goodsCode,
    'goodsName': goodsName,
    'spec': spec,
    'unitName': unitName,
    'unitLevel': unitLevel,
    'convertQty': convertQty,
    'price': price,
    'priceAdjustReason': priceAdjustReason,
    'lineReason': lineReason,
    'qty': qty,
  };

  factory ReturnDraftLine.fromJson(Map<String, dynamic> j) => ReturnDraftLine(
    goodsCode: _text(j['goodsCode']),
    goodsName: _text(j['goodsName']),
    spec: _text(j['spec']),
    unitName: _text(j['unitName']),
    unitLevel: _int(j['unitLevel']),
    convertQty: _number(j['convertQty']) ?? 1,
    price: _number(j['price']),
    priceAdjustReason: _nullableText(j['priceAdjustReason']),
    lineReason: _nullableText(j['lineReason']),
    qty: _number(j['qty']) ?? 0,
  );
}

class ReturnDraft {
  final String clientRequestId;
  final String customerCode;
  final String customerName;
  final String customerLevel;
  final String warehouse;
  final String returnReason;
  final List<ReturnDraftLine> lines;
  final String updatedAt;

  const ReturnDraft({
    required this.clientRequestId,
    required this.customerCode,
    this.customerName = '',
    this.customerLevel = '',
    this.warehouse = '',
    this.returnReason = '',
    this.lines = const [],
    this.updatedAt = '',
  });

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'customerCode': customerCode,
    'customerName': customerName,
    'customerLevel': customerLevel,
    'warehouse': warehouse,
    'returnReason': returnReason,
    'lines': lines.map((l) => l.toJson()).toList(growable: false),
    'updatedAt': updatedAt,
  };

  factory ReturnDraft.fromJson(Map<String, dynamic> j) {
    final raw = j['lines'];
    return ReturnDraft(
      clientRequestId: j['clientRequestId']?.toString() ?? '',
      customerCode: j['customerCode']?.toString() ?? '',
      customerName: j['customerName']?.toString() ?? '',
      customerLevel: j['customerLevel']?.toString() ?? '',
      warehouse: j['warehouse']?.toString() ?? '',
      returnReason: j['returnReason']?.toString() ?? '',
      lines: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      ReturnDraftLine.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const <ReturnDraftLine>[],
      updatedAt: j['updatedAt']?.toString() ?? '',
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
  return int.tryParse(value?.toString() ?? '') ?? 1;
}
