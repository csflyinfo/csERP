/// 在线开单与订单查询模型（/sales/app/order/**）。
///
/// 服务端以请求体里的 clientRequestId 做幂等：同键同载荷重放返回首次
/// 结果；同键不同载荷拒绝（返回「请求内容不一致」）；失败不缓存成功。
/// 请求体里的价格/金额一律被服务端忽略，权威价格与库存以服务端为准。
library;

class OrderCreateResult {
  final String orderId;
  final String orderNo;
  final double? amount;
  final String? effect;
  final bool success;
  final String status;
  final String statusText;
  final String customerCode;
  final String customerName;
  final String warehouse;
  final String deliveryType;

  const OrderCreateResult({
    this.orderId = '',
    this.orderNo = '',
    this.amount,
    this.effect,
    this.success = false,
    this.status = '',
    this.statusText = '',
    this.customerCode = '',
    this.customerName = '',
    this.warehouse = '',
    this.deliveryType = '',
  });

  factory OrderCreateResult.fromJson(Map<String, dynamic> j) =>
      OrderCreateResult(
        orderId: _text(j['orderId']),
        orderNo: _text(j['orderNo']),
        amount: _number(j['amount']),
        effect: _nullableText(j['effect']),
        success: j['success'] == true || j['success'] == 1,
        status: _text(j['status']),
        statusText: _text(j['statusText']),
        customerCode: _text(j['customerCode']),
        customerName: _text(j['customerName']),
        warehouse: _text(j['warehouse']),
        deliveryType: _text(j['deliveryType']),
      );

  static String _text(Object? value) => value?.toString() ?? '';

  static String? _nullableText(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }
}

/// 改单结果（POST /sales/app/order/update）：金额为服务端重新取价后的
/// 新合计；请求体中的价格/金额一律被服务端忽略。
class OrderUpdateResult {
  final String orderId;
  final String orderNo;
  final double? amount;
  final String? effect;
  final bool success;
  final String status;
  final String statusText;

  const OrderUpdateResult({
    this.orderId = '',
    this.orderNo = '',
    this.amount,
    this.effect,
    this.success = false,
    this.status = '',
    this.statusText = '',
  });

  factory OrderUpdateResult.fromJson(Map<String, dynamic> j) =>
      OrderUpdateResult(
        orderId: OrderCreateResult._text(j['orderId']),
        orderNo: OrderCreateResult._text(j['orderNo']),
        amount: OrderCreateResult._number(j['amount']),
        effect: OrderCreateResult._nullableText(j['effect']),
        success: j['success'] == true || j['success'] == 1,
        status: OrderCreateResult._text(j['status']),
        statusText: OrderCreateResult._text(j['statusText']),
      );
}

/// 撤单结果（POST /sales/app/order/close）：status 恒为 CLOSED。
class OrderCloseResult {
  final String orderId;
  final String orderNo;
  final String status;
  final String? effect;
  final bool success;
  final String statusText;

  const OrderCloseResult({
    this.orderId = '',
    this.orderNo = '',
    this.status = '',
    this.effect,
    this.success = false,
    this.statusText = '',
  });

  factory OrderCloseResult.fromJson(Map<String, dynamic> j) =>
      OrderCloseResult(
        orderId: OrderCreateResult._text(j['orderId']),
        orderNo: OrderCreateResult._text(j['orderNo']),
        status: OrderCreateResult._text(j['status']),
        effect: OrderCreateResult._nullableText(j['effect']),
        success: j['success'] == true || j['success'] == 1,
        statusText: OrderCreateResult._text(j['statusText']),
      );
}

/// NEED_APPROVAL（HTTP 400 + code=NEED_APPROVAL）的授权所需信息：
/// 需要主管账号密码，以相同 clientRequestId 原样重放。
class ApprovalNeed {
  final String message;
  final String approvalType;
  final String bizNo;

  const ApprovalNeed({
    required this.message,
    required this.approvalType,
    required this.bizNo,
  });
}

/// 草稿明细：购物车行落盘用（goodsCode + 销售单位 + 数量）。
class DraftDetail {
  final String goodsCode;
  final int unitLevel;
  final double qty;

  const DraftDetail({
    required this.goodsCode,
    required this.unitLevel,
    required this.qty,
  });

  Map<String, dynamic> toJson() => {
    'goodsCode': goodsCode,
    'unitLevel': unitLevel,
    'qty': qty,
  };

  factory DraftDetail.fromJson(Map<String, dynamic> j) => DraftDetail(
    goodsCode: j['goodsCode']?.toString() ?? '',
    unitLevel: _int(j['unitLevel']),
    qty: _number(j['qty']) ?? 0,
  );

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 1;
  }

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }
}

/// 开单草稿：clientRequestId 是幂等键，跨进程/重启保留，
/// 弱网失败固定同键重试不会双单。
class OrderDraft {
  final String clientRequestId;
  final String customerCode;
  final String customerName;
  final String deliveryType;
  final String remark;
  final List<DraftDetail> details;
  final String updatedAt;

  const OrderDraft({
    required this.clientRequestId,
    required this.customerCode,
    this.customerName = '',
    this.deliveryType = 'DELIVERY',
    this.remark = '',
    this.details = const [],
    this.updatedAt = '',
  });

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'customerCode': customerCode,
    'customerName': customerName,
    'deliveryType': deliveryType,
    'remark': remark,
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'updatedAt': updatedAt,
  };

  factory OrderDraft.fromJson(Map<String, dynamic> j) {
    // 先取局部变量再用 is 提升静态类型：直接链在 j[...]（dynamic）上
    // 会以 dynamic 泛型推断 toList，产物 List<dynamic> 下转型即抛错。
    final raw = j['details'];
    return OrderDraft(
      clientRequestId: j['clientRequestId']?.toString() ?? '',
      customerCode: j['customerCode']?.toString() ?? '',
      customerName: j['customerName']?.toString() ?? '',
      deliveryType: j['deliveryType']?.toString() ?? 'DELIVERY',
      remark: j['remark']?.toString() ?? '',
      details: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => DraftDetail.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const <DraftDetail>[],
      updatedAt: j['updatedAt']?.toString() ?? '',
    );
  }
}

/// 我的单据列表行。金额为 null 表示字段权限未授予，不能当作 0。
class OrderListItem {
  final String orderId;
  final String orderNo;
  final String customerCode;
  final String customerName;
  final String salesman;
  final String salesmanCode;
  final String warehouse;
  final String? billDate;
  final String? expectedDeliveryDate;
  final String deliveryType;
  final double? amount;
  final String status;
  final String? createdAt;
  final String? remark;
  final String progressCode;
  final String progressText;

  const OrderListItem({
    required this.orderId,
    required this.orderNo,
    required this.customerCode,
    required this.customerName,
    required this.salesman,
    required this.salesmanCode,
    required this.warehouse,
    this.billDate,
    this.expectedDeliveryDate,
    required this.deliveryType,
    this.amount,
    required this.status,
    this.createdAt,
    this.remark,
    required this.progressCode,
    required this.progressText,
  });

  factory OrderListItem.fromJson(Map<String, dynamic> j) => OrderListItem(
    orderId: _orderText(j['orderId']),
    orderNo: _orderText(j['orderNo']),
    customerCode: _orderText(j['customerCode']),
    customerName: _orderText(j['customerName']),
    salesman: _orderText(j['salesman']),
    salesmanCode: _orderText(j['salesmanCode']),
    warehouse: _orderText(j['warehouse']),
    billDate: _orderNullableText(j['billDate']),
    expectedDeliveryDate: _orderNullableText(j['expectedDeliveryDate']),
    deliveryType: _orderText(j['deliveryType']),
    amount: _orderNumber(j['amount']),
    status: _orderText(j['status']),
    createdAt: _orderNullableText(j['createdAt']),
    remark: _orderNullableText(j['remark']),
    progressCode: _orderText(j['progressCode']),
    progressText: _orderText(j['progressText']),
  );

  String get deliveryText => switch (deliveryType) {
    'DELIVERY' => '物流配送',
    'SELF_PICKUP' => '客户自提',
    '' => '—',
    _ => deliveryType,
  };
}

/// 订单分页及后端按同一客户/日期条件计算的状态计数。
class OrderPageData {
  final List<OrderListItem> records;
  final int pageNo;
  final int pageSize;
  final int total;
  final Map<String, int> statusCounts;
  final String warehouseName;

  const OrderPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
    this.statusCounts = const {},
    this.warehouseName = '',
  });

  factory OrderPageData.fromJson(Map<String, dynamic> j) {
    final rawRecords = j['records'];
    final rawSummary = j['summary'];
    final summary = rawSummary is Map ? rawSummary : const <String, dynamic>{};
    final rawCounts = summary['statusCounts'];
    final counts = <String, int>{};
    if (rawCounts is Map) {
      for (final entry in rawCounts.entries) {
        counts[entry.key.toString()] = _orderInt(entry.value);
      }
    }
    return OrderPageData(
      records: rawRecords is List
          ? rawRecords
                .whereType<Map>()
                .map(
                  (row) =>
                      OrderListItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
      pageNo: _orderInt(j['pageNo']),
      pageSize: _orderInt(j['pageSize']),
      total: _orderInt(j['total']),
      statusCounts: Map.unmodifiable(counts),
      warehouseName: _orderText(summary['warehouseName']),
    );
  }

  /// 快捷筛选与服务端 quickCondition 保持同一口径。
  int countFor(String quick) => switch (quick) {
    'PENDING' => statusCounts['PENDING'] ?? 0,
    'WAIT_SHIP' =>
      (statusCounts['WAIT_SHIP'] ?? 0) + (statusCounts['WAIT_SIGN'] ?? 0),
    'DELIVERING' => statusCounts['DELIVERING'] ?? 0,
    'SIGNED' =>
      (statusCounts['SIGNED'] ?? 0) + (statusCounts['PARTIAL_REJECT'] ?? 0),
    'CANCELLED' => statusCounts['CANCELLED'] ?? 0,
    _ => 0,
  };
}

class OrderDetailLine {
  final String goodsCode;
  final String goodsName;
  final String unitName;
  final int unitLevel;
  final double qty;
  final double? convertQty;
  final double? baseQty;
  final double? price;
  final double? amount;
  final String? remark;

  const OrderDetailLine({
    required this.goodsCode,
    required this.goodsName,
    required this.unitName,
    required this.unitLevel,
    required this.qty,
    this.convertQty,
    this.baseQty,
    this.price,
    this.amount,
    this.remark,
  });

  factory OrderDetailLine.fromJson(Map<String, dynamic> j) => OrderDetailLine(
    goodsCode: _orderText(j['goodsCode']),
    goodsName: _orderText(j['goodsName']),
    unitName: _orderText(j['unitName']),
    unitLevel: _orderInt(j['unitLevel']),
    qty: _orderNumber(j['qty']) ?? 0,
    convertQty: _orderNumber(j['convertQty']),
    baseQty: _orderNumber(j['baseQty']),
    price: _orderNumber(j['price']),
    amount: _orderNumber(j['amount']),
    remark: _orderNullableText(j['remark']),
  );
}

class OrderTimelineEvent {
  final String code;
  final String title;
  final String subtitle;
  final String? time;
  final String state;

  const OrderTimelineEvent({
    required this.code,
    required this.title,
    required this.subtitle,
    this.time,
    required this.state,
  });

  factory OrderTimelineEvent.fromJson(Map<String, dynamic> j) =>
      OrderTimelineEvent(
        code: _orderText(j['code']),
        title: _orderText(j['title']),
        subtitle: _orderText(j['subtitle']),
        time: _orderNullableText(j['time']),
        state: _orderText(j['state']),
      );
}

class OrderAllowedAction {
  final String code;
  final bool enabled;
  final String reason;

  const OrderAllowedAction({
    required this.code,
    required this.enabled,
    this.reason = '',
  });

  factory OrderAllowedAction.fromJson(Map<String, dynamic> j) =>
      OrderAllowedAction(
        code: _orderText(j['code']),
        enabled: j['enabled'] == true || j['enabled'] == 1,
        reason: _orderText(j['reason']),
      );
}

/// 订单详情只使用服务端结构化时间线，不在客户端拼接 TMS/签收状态。
class OrderDetail extends OrderListItem {
  final String progressDescription;
  final String? auditTime;
  final String auditUser;
  final String creatorName;
  final String address;
  final bool partialAmounts;
  final List<OrderDetailLine> details;
  final List<OrderTimelineEvent> timeline;
  final List<OrderAllowedAction> allowedActions;

  const OrderDetail({
    required super.orderId,
    required super.orderNo,
    required super.customerCode,
    required super.customerName,
    required super.salesman,
    required super.salesmanCode,
    required super.warehouse,
    super.billDate,
    super.expectedDeliveryDate,
    required super.deliveryType,
    super.amount,
    required super.status,
    super.createdAt,
    super.remark,
    required super.progressCode,
    required super.progressText,
    required this.progressDescription,
    this.auditTime,
    required this.auditUser,
    required this.creatorName,
    required this.address,
    required this.partialAmounts,
    required this.details,
    required this.timeline,
    required this.allowedActions,
  });

  factory OrderDetail.fromJson(Map<String, dynamic> j) {
    final head = OrderListItem.fromJson(j);
    return OrderDetail(
      orderId: head.orderId,
      orderNo: head.orderNo,
      customerCode: head.customerCode,
      customerName: head.customerName,
      salesman: head.salesman,
      salesmanCode: head.salesmanCode,
      warehouse: head.warehouse,
      billDate: head.billDate,
      expectedDeliveryDate: head.expectedDeliveryDate,
      deliveryType: head.deliveryType,
      amount: head.amount,
      status: head.status,
      createdAt: head.createdAt,
      remark: head.remark,
      progressCode: head.progressCode,
      // 详情接口的 progressText 已被后端覆写为完整进度说明，徽标按状态码还原。
      progressText: _orderProgressLabel(head.progressCode),
      progressDescription: _orderText(j['progressText']),
      auditTime: _orderNullableText(j['auditTime']),
      auditUser: _orderText(j['auditUser']),
      creatorName: _orderText(j['creatorName']),
      address: _orderText(j['address']),
      partialAmounts: j['partialAmounts'] == true || j['partialAmounts'] == 1,
      details: _orderMapList(j['details'], OrderDetailLine.fromJson),
      timeline: _orderMapList(j['timeline'], OrderTimelineEvent.fromJson),
      allowedActions: _orderMapList(
        j['allowedActions'],
        OrderAllowedAction.fromJson,
      ),
    );
  }

  OrderAllowedAction? action(String code) {
    for (final action in allowedActions) {
      if (action.code == code) return action;
    }
    return null;
  }
}

List<T> _orderMapList<T>(
  Object? raw,
  T Function(Map<String, dynamic>) fromJson,
) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((row) => fromJson(Map<String, dynamic>.from(row)))
      .toList(growable: false);
}

String _orderProgressLabel(String code) => switch (code) {
  'PENDING' => '待审核',
  'WAIT_SHIP' => '待发货',
  'WAIT_SIGN' => '待签收',
  'DELIVERING' => '配送中',
  'SIGNED' => '已签收',
  'PARTIAL_REJECT' => '部分拒收',
  'REJECTED' => '全部拒收',
  'CANCELLED' => '已取消',
  _ => code,
};

String _orderText(Object? value) => value?.toString() ?? '';

String? _orderNullableText(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

double? _orderNumber(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String && value.isNotEmpty) return double.tryParse(value);
  return null;
}

int _orderInt(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
