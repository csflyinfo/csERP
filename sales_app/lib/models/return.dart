/// 退货切片模型（/sales/app/return/**）。
///
/// 契约要点（与后端并行开发，按接口契约实现）：
/// - 金额字段无字段权限时脱敏为 null，界面一律显示「—」，绝不当作 0；
/// - 超退由服务端最终裁决，客户端只做行级上限拦截；
/// - 提交必须在线：clientRequestId 稳定幂等键，成功才清同键草稿。
library;

/// 可退发货单列表行（/sales/app/return/outbound/page）。
class ReturnOutboundListItem {
  final String outboundNo;
  final String billDate;
  final String customerCode;
  final String customerName;
  final String warehouse;
  final double? totalAmount;
  final String goodsSummary;
  final int itemCount;
  final bool canReturn;
  final String disabledReason;
  final int sourceAgeDays;

  const ReturnOutboundListItem({
    required this.outboundNo,
    required this.billDate,
    required this.customerCode,
    required this.customerName,
    required this.warehouse,
    this.totalAmount,
    this.goodsSummary = '',
    this.itemCount = 0,
    this.canReturn = false,
    this.disabledReason = '',
    this.sourceAgeDays = 0,
  });

  factory ReturnOutboundListItem.fromJson(Map<String, dynamic> j) =>
      ReturnOutboundListItem(
        outboundNo: _text(j['outboundNo']),
        billDate: _text(j['billDate']),
        customerCode: _text(j['customerCode']),
        customerName: _text(j['customerName']),
        warehouse: _text(j['warehouse']),
        totalAmount: _number(j['totalAmount']),
        goodsSummary: _text(j['goodsSummary']),
        itemCount: _int(j['itemCount']),
        canReturn: j['canReturn'] == true || j['canReturn'] == 1,
        disabledReason: _text(j['disabledReason']),
        sourceAgeDays: _int(j['sourceAgeDays']),
      );

  /// 超 30 天退货窗口（服务端 canReturn 已裁决；此处仅作展示徽标判断）。
  bool get overAgeLimit => sourceAgeDays > 30;

  /// 卡片徽标：可退 → 绿色「可退 N 项」；不可退 → 灰「超期」或禁用原因。
  String get badgeText {
    if (canReturn) {
      return '可退 $itemCount 项';
    }
    if (overAgeLimit) return '超期';
    if (disabledReason.isNotEmpty) return disabledReason;
    return '不可退';
  }
}

class ReturnOutboundPageData {
  final List<ReturnOutboundListItem> records;
  final int pageNo;
  final int pageSize;
  final int total;

  const ReturnOutboundPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
  });

  factory ReturnOutboundPageData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    return ReturnOutboundPageData(
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => ReturnOutboundListItem.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : const <ReturnOutboundListItem>[],
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
    );
  }
}

/// 发货单可退明细行（/sales/app/return/outbound/detail）。
/// 单位/换算/价格均为出库时快照：退货数量按该行单位 0~returnableQty。
class ReturnOutboundItem {
  final String sourceDetailId;
  final String goodsCode;
  final String goodsName;
  final String spec;
  final String unitName;
  final int unitLevel;
  final double convertQty;
  final double originalQty;
  final double returnedQty;
  final double returnableQty;
  final double? price;
  final double? amount;
  final String batchNo;
  final String productionDate;

  const ReturnOutboundItem({
    required this.sourceDetailId,
    required this.goodsCode,
    required this.goodsName,
    this.spec = '',
    this.unitName = '',
    this.unitLevel = 1,
    this.convertQty = 1,
    this.originalQty = 0,
    this.returnedQty = 0,
    this.returnableQty = 0,
    this.price,
    this.amount,
    this.batchNo = '',
    this.productionDate = '',
  });

  factory ReturnOutboundItem.fromJson(Map<String, dynamic> j) =>
      ReturnOutboundItem(
        sourceDetailId: _text(j['sourceDetailId']),
        goodsCode: _text(j['goodsCode']),
        goodsName: _text(j['goodsName']),
        spec: _text(j['spec']),
        unitName: _text(j['unitName']),
        unitLevel: _int(j['unitLevel']),
        convertQty: _number(j['convertQty']) ?? 1,
        originalQty: _number(j['originalQty']) ?? 0,
        returnedQty: _number(j['returnedQty']) ?? 0,
        returnableQty: _number(j['returnableQty']) ?? 0,
        price: _number(j['price']),
        amount: _number(j['amount']),
        batchNo: _text(j['batchNo']),
        productionDate: _text(j['productionDate']),
      );
}

class ReturnOutboundDetail {
  final String outboundNo;
  final String billDate;
  final String customerCode;
  final String customerName;
  final String warehouse;
  final double? totalAmount;
  final int sourceAgeDays;
  final List<ReturnOutboundItem> items;

  const ReturnOutboundDetail({
    required this.outboundNo,
    this.billDate = '',
    this.customerCode = '',
    this.customerName = '',
    this.warehouse = '',
    this.totalAmount,
    this.sourceAgeDays = 0,
    this.items = const [],
  });

  factory ReturnOutboundDetail.fromJson(Map<String, dynamic> j) {
    final raw = j['items'];
    return ReturnOutboundDetail(
      outboundNo: _text(j['outboundNo']),
      billDate: _text(j['billDate']),
      customerCode: _text(j['customerCode']),
      customerName: _text(j['customerName']),
      warehouse: _text(j['warehouse']),
      totalAmount: _number(j['totalAmount']),
      sourceAgeDays: _int(j['sourceAgeDays']),
      items: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => ReturnOutboundItem.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : const <ReturnOutboundItem>[],
    );
  }

  /// 仍有可退数量的行（屏23 只允许这些行调量）。
  List<ReturnOutboundItem> get returnableItems =>
      items.where((i) => i.returnableQty > 0).toList(growable: false);

  int get returnableCount => returnableItems.length;
}

/// 按品退货商品行（/sales/app/return/goods/page）。
class ReturnGoodsUnit {
  final int unitLevel;
  final String unitName;
  final double convertQty;
  final double? price; // 脱敏 null 显示 —；不伪 0
  final String barcode;

  const ReturnGoodsUnit({
    this.unitLevel = 1,
    this.unitName = '',
    this.convertQty = 1,
    this.price,
    this.barcode = '',
  });

  factory ReturnGoodsUnit.fromJson(Map<String, dynamic> j) => ReturnGoodsUnit(
    unitLevel: _int(j['unitLevel']),
    unitName: _text(j['unitName']),
    convertQty: _number(j['convertQty']) ?? 1,
    price: _number(j['price']),
    barcode: _text(j['barcode']),
  );
}

class ReturnGoodsItem {
  final String goodsCode;
  final String goodsName;
  final String spec;
  final String barcode;
  final String categoryCode;
  final String categoryName;
  final String brand;
  final String stockDisplay; // 服务端文本（如「库存 62 箱」/「—」），仅展示
  final String? lastOrderedAt;
  final bool hasSold;
  final bool hasReturned;
  final List<ReturnGoodsUnit> units;

  const ReturnGoodsItem({
    required this.goodsCode,
    required this.goodsName,
    this.spec = '',
    this.barcode = '',
    this.categoryCode = '',
    this.categoryName = '',
    this.brand = '',
    this.stockDisplay = '',
    this.lastOrderedAt,
    this.hasSold = false,
    this.hasReturned = false,
    this.units = const [],
  });

  factory ReturnGoodsItem.fromJson(Map<String, dynamic> j) {
    final raw = j['units'];
    return ReturnGoodsItem(
      goodsCode: _text(j['goodsCode']),
      goodsName: _text(j['goodsName']),
      spec: _text(j['spec']),
      barcode: _text(j['barcode']),
      categoryCode: _text(j['categoryCode']),
      categoryName: _text(j['categoryName']),
      brand: _text(j['brand']),
      stockDisplay: _text(j['stockDisplay']),
      lastOrderedAt: _text(j['lastOrderedAt']).isEmpty
          ? null
          : _text(j['lastOrderedAt']),
      hasSold: j['hasSold'] == true || j['hasSold'] == 1,
      hasReturned: j['hasReturned'] == true || j['hasReturned'] == 1,
      units: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      ReturnGoodsUnit.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const <ReturnGoodsUnit>[],
    );
  }

  ReturnGoodsUnit get mainUnit =>
      units.isEmpty ? const ReturnGoodsUnit() : units.first;

  bool get multiUnit => units.length > 1;

  ReturnGoodsUnit? unitOf(int unitLevel) {
    for (final u in units) {
      if (u.unitLevel == unitLevel) return u;
    }
    return null;
  }
}

class ReturnGoodsPageData {
  final List<ReturnGoodsItem> records;
  final int pageNo;
  final int pageSize;
  final int total;

  const ReturnGoodsPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
  });

  factory ReturnGoodsPageData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    return ReturnGoodsPageData(
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      ReturnGoodsItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const <ReturnGoodsItem>[],
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
    );
  }
}

/// 退货申请列表行（/sales/app/return/page）。
class ReturnListRow {
  final String applyNo;
  final String returnMode; // BY_BILL / BY_GOODS
  final String status;
  final String customerCode;
  final String customerName;
  final double? qty;
  final double? amount;
  final double? returnQty;
  final double? returnAmount;
  final double? inboundQty;
  final double? inboundAmount;
  final String createdAt;
  final bool exceptionFlag;
  final String exceptionReason;

  const ReturnListRow({
    required this.applyNo,
    required this.returnMode,
    required this.status,
    required this.customerCode,
    required this.customerName,
    this.qty,
    this.amount,
    this.returnQty,
    this.returnAmount,
    this.inboundQty,
    this.inboundAmount,
    this.createdAt = '',
    this.exceptionFlag = false,
    this.exceptionReason = '',
  });

  factory ReturnListRow.fromJson(Map<String, dynamic> j) => ReturnListRow(
    applyNo: _text(j['applyNo']),
    returnMode: _text(j['returnMode']),
    status: _text(j['status']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    qty: _number(j['qty']),
    amount: _number(j['amount']),
    returnQty: _number(j['returnQty']),
    returnAmount: _number(j['returnAmount']),
    inboundQty: _number(j['inboundQty']),
    inboundAmount: _number(j['inboundAmount']),
    createdAt: _text(j['createdAt']),
    exceptionFlag: j['exceptionFlag'] == true || j['exceptionFlag'] == 1,
    exceptionReason: _text(j['exceptionReason']),
  );

  String get modeText => returnModeText(returnMode);

  String get statusText => returnStatusText(status);
}

/// 退货分页：状态计数位于 PageResult.summary.statusCounts。
class ReturnPageData {
  final List<ReturnListRow> records;
  final int pageNo;
  final int pageSize;
  final int total;
  final Map<String, int> statusCounts;

  const ReturnPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
    this.statusCounts = const {},
  });

  factory ReturnPageData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    final counts = <String, int>{};
    final rawSummary = j['summary'];
    final summary = rawSummary is Map ? rawSummary : const <String, dynamic>{};
    final rawCounts = summary['statusCounts'];
    if (rawCounts is Map) {
      for (final entry in rawCounts.entries) {
        counts[entry.key.toString()] = _int(entry.value);
      }
    }
    return ReturnPageData(
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      ReturnListRow.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const <ReturnListRow>[],
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
      statusCounts: Map.unmodifiable(counts),
    );
  }
}

/// 退货详情行。
class ReturnDetailItem {
  final String sourceDetailId;
  final String goodsCode;
  final String goodsName;
  final String spec;
  final String unitName;
  final int unitLevel;
  final double qty;
  final double? price;
  final double? amount;
  final String lineReason;
  final String priceAdjustReason;
  final String batchNo;
  final String productionDate;

  const ReturnDetailItem({
    this.sourceDetailId = '',
    required this.goodsCode,
    required this.goodsName,
    this.spec = '',
    this.unitName = '',
    this.unitLevel = 1,
    this.qty = 0,
    this.price,
    this.amount,
    this.lineReason = '',
    this.priceAdjustReason = '',
    this.batchNo = '',
    this.productionDate = '',
  });

  factory ReturnDetailItem.fromJson(Map<String, dynamic> j) => ReturnDetailItem(
    sourceDetailId: _text(j['sourceDetailId']),
    goodsCode: _text(j['goodsCode']),
    goodsName: _text(j['goodsName']),
    spec: _text(j['spec']),
    unitName: _text(j['unitName']),
    unitLevel: _int(j['unitLevel']),
    qty: _number(j['qty']) ?? 0,
    price: _number(j['price']),
    amount: _number(j['amount']),
    lineReason: _text(j['lineReason']),
    priceAdjustReason: _text(j['priceAdjustReason']),
    batchNo: _text(j['batchNo']),
    productionDate: _text(j['productionDate']),
  );
}

/// 退货时间线节点：code/title/subtitle/time 由服务端结构化给出，
/// state 决定「当前/已完成/未发生」展示。
class ReturnTimelineEvent {
  final String code;
  final String title;
  final String subtitle;
  final String time;
  final String state;

  const ReturnTimelineEvent({
    this.code = '',
    required this.title,
    this.subtitle = '',
    this.time = '',
    this.state = '',
  });

  factory ReturnTimelineEvent.fromJson(Map<String, dynamic> j) =>
      ReturnTimelineEvent(
        code: _text(j['code']),
        title: _text(j['title']),
        subtitle: _text(j['subtitle']),
        time: _text(j['time']),
        state: _text(j['state']),
      );
}

/// 后端允许动作：撤回等是否可用及其原因。
class ReturnAllowedAction {
  final String code;
  final bool enabled;
  final String reason;

  const ReturnAllowedAction({
    required this.code,
    required this.enabled,
    this.reason = '',
  });

  factory ReturnAllowedAction.fromJson(Map<String, dynamic> j) =>
      ReturnAllowedAction(
        code: _text(j['code']),
        enabled: j['enabled'] == true || j['enabled'] == 1,
        reason: _text(j['reason']),
      );
}

/// 退货申请详情（/sales/app/return/detail · /create 返回完整 detail）。
class ReturnDetail {
  final String applyNo;
  final String returnMode;
  final String status;
  final String customerCode;
  final String customerName;
  final double? qty;
  final double? amount;
  final double? returnQty;
  final double? returnAmount;
  final double? inboundQty;
  final double? inboundAmount;
  final String createdAt;
  final bool exceptionFlag;
  final String exceptionReason;
  final String warehouse;
  final String returnReason;
  final String remark;
  final String sourceOutboundNo;
  final String creatorName;
  final String creatorCode;
  final List<ReturnDetailItem> items;
  final List<ReturnTimelineEvent> timeline;
  final List<ReturnAllowedAction> allowedActions;

  const ReturnDetail({
    required this.applyNo,
    required this.returnMode,
    required this.status,
    required this.customerCode,
    required this.customerName,
    this.qty,
    this.amount,
    this.returnQty,
    this.returnAmount,
    this.inboundQty,
    this.inboundAmount,
    this.createdAt = '',
    this.exceptionFlag = false,
    this.exceptionReason = '',
    this.warehouse = '',
    this.returnReason = '',
    this.remark = '',
    this.sourceOutboundNo = '',
    this.creatorName = '',
    this.creatorCode = '',
    this.items = const [],
    this.timeline = const [],
    this.allowedActions = const [],
  });

  factory ReturnDetail.fromJson(Map<String, dynamic> j) => ReturnDetail(
    applyNo: _text(j['applyNo']),
    returnMode: _text(j['returnMode']),
    status: _text(j['status']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    qty: _number(j['qty']),
    amount: _number(j['amount']),
    returnQty: _number(j['returnQty']),
    returnAmount: _number(j['returnAmount']),
    inboundQty: _number(j['inboundQty']),
    inboundAmount: _number(j['inboundAmount']),
    createdAt: _text(j['createdAt']),
    exceptionFlag: j['exceptionFlag'] == true || j['exceptionFlag'] == 1,
    exceptionReason: _text(j['exceptionReason']),
    warehouse: _text(j['warehouse']),
    returnReason: _text(j['returnReason']),
    remark: _text(j['remark']),
    sourceOutboundNo: _text(j['sourceOutboundNo']),
    creatorName: _text(j['creatorName']),
    creatorCode: _text(j['creatorCode']),
    items: _mapList(j['items'], ReturnDetailItem.fromJson),
    timeline: _mapList(j['timeline'], ReturnTimelineEvent.fromJson),
    allowedActions: _mapList(j['allowedActions'], ReturnAllowedAction.fromJson),
  );

  String get modeText => returnModeText(returnMode);

  String get statusText => returnStatusText(status);

  bool get cancelled => status == 'CANCELLED';

  ReturnAllowedAction? action(String code) {
    for (final a in allowedActions) {
      if (a.code == code) return a;
    }
    return null;
  }
}

List<T> _mapList<T>(Object? raw, T Function(Map<String, dynamic>) fromJson) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((row) => fromJson(Map<String, dynamic>.from(row)))
      .toList(growable: false);
}

/// 退货方式文案。未知值原样返回，绝不臆造。
String returnModeText(String mode) => switch (mode) {
  'BY_BILL' => '按单退货',
  'BY_GOODS' => '按品退货',
  _ => mode,
};

/// 退货状态文案。服务端返回结构化时间线，此处仅作徽标；未知值原样返回。
String returnStatusText(String status) => switch (status) {
  'PENDING' => '待审核',
  'APPROVED' => '审核通过',
  'CONFIRMED' => '已确认',
  'REJECTED' => '已驳回',
  'CANCELLED' => '已撤回',
  'INBOUND' => '已入库',
  'REVERSED' => '已冲减应收',
  _ => status,
};

// ---------- 数值/文本解析（金额脱敏 null 保持 null） ----------

String _text(Object? value) => value?.toString() ?? '';

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String && value.isNotEmpty) return double.tryParse(value);
  return null;
}

int _int(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
