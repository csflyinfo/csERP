/// 客户 360 详情模型（POST /sales/app/customer/detail）。
///
/// 金额字段在字段权限未授予时由服务端脱敏为 null —— 界面必须显示「—」，
/// 绝不能当作 0 参与展示或计算。creditControlled=false 表示未设置正数
/// 授信，此时 availableCredit 恒为 null。
library;

/// 销售订单状态码 → 中文（与 Web 端 OrderController.statusText 同口径）。
String orderStatusText(String? status) => switch (status) {
  'PENDING' => '待审核',
  'AUDITED' || 'APPROVED' => '已审核',
  'CLOSED' => '已关闭',
  'CANCELLED' => '已作废',
  _ => status ?? '',
};

/// 配送方式码 → 中文（DELIVERY 配送 / SELF_PICKUP 自提，其余原样）。
String deliveryTypeText(String? deliveryType) => switch (deliveryType) {
  'DELIVERY' => '配送',
  'SELF_PICKUP' => '自提',
  _ => deliveryType ?? '',
};

/// 结算方式/账期码 → 摘要（与 Web 端 SettlementPanel.summary 同口径）。
/// 例：TERM+MONTHLY+30 → 「账期 · 月结 30 天」；PREPAY → 「预付」。
String settlementSummary({
  String? settlementType,
  String? termType,
  int? termDays,
}) {
  switch (settlementType) {
    case 'PREPAY':
      return '预付';
    case 'COD':
      return '货到付款';
    case 'TERM':
      final t = switch (termType) {
        'FIXED' => '固定',
        'WEEKLY' => '周结',
        'SEMI_MONTH' => '半月结',
        'MONTHLY' => '月结',
        _ => '',
      };
      final days = termDays == null ? '' : ' $termDays 天';
      return '账期 · $t$days';
  }
  return settlementType ?? '';
}

class CustomerDetail {
  final String customerId;
  final String customerCode;
  final String customerName;
  final String? channelType;
  final String? contactName;
  final String? mobile;
  final String? territory;
  final String? routeLine;
  final String? salesman;
  final String? salesmanCode;
  final String? customerLevel;
  final double? creditLimit;
  final double? longitude;
  final double? latitude;
  final String? addressDetail;
  final String? shippingAddress;
  final String? storePhotoUrl;
  final String? settlementType;
  final String? termType;
  final int? termDays;
  final double? arBalance;
  final double? overdueAmount;
  final double? advanceBalance;
  final double? availableCredit;
  final bool creditControlled;
  final List<CustomerAddress> addresses;
  final List<RecentOrder> recentOrders;
  final List<RecentReceipt> recentReceipts;
  final List<RecentReturn> recentReturns;
  final List<FrequentGoods> frequentGoods;

  const CustomerDetail({
    required this.customerId,
    required this.customerCode,
    required this.customerName,
    this.channelType,
    this.contactName,
    this.mobile,
    this.territory,
    this.routeLine,
    this.salesman,
    this.salesmanCode,
    this.customerLevel,
    this.creditLimit,
    this.longitude,
    this.latitude,
    this.addressDetail,
    this.shippingAddress,
    this.storePhotoUrl,
    this.settlementType,
    this.termType,
    this.termDays,
    this.arBalance,
    this.overdueAmount,
    this.advanceBalance,
    this.availableCredit,
    required this.creditControlled,
    this.addresses = const [],
    this.recentOrders = const [],
    this.recentReceipts = const [],
    this.recentReturns = const [],
    this.frequentGoods = const [],
  });

  factory CustomerDetail.fromJson(Map<String, dynamic> j) => CustomerDetail(
    customerId: _text(j['customerId']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    channelType: _nullableText(j['channelType']),
    contactName: _nullableText(j['contactName']),
    mobile: _nullableText(j['mobile']),
    territory: _nullableText(j['territory']),
    routeLine: _nullableText(j['routeLine']),
    salesman: _nullableText(j['salesman']),
    salesmanCode: _nullableText(j['salesmanCode']),
    customerLevel: _nullableText(j['customerLevel']),
    creditLimit: _number(j['creditLimit']),
    longitude: _number(j['longitude']),
    latitude: _number(j['latitude']),
    addressDetail: _nullableText(j['addressDetail']),
    shippingAddress: _nullableText(j['shippingAddress']),
    storePhotoUrl: _nullableText(j['storePhotoUrl']),
    settlementType: _nullableText(j['settlementType']),
    termType: _nullableText(j['termType']),
    termDays: _int(j['termDays']),
    arBalance: _number(j['arBalance']),
    overdueAmount: _number(j['overdueAmount']),
    advanceBalance: _number(j['advanceBalance']),
    availableCredit: _number(j['availableCredit']),
    creditControlled:
        j['creditControlled'] == true || j['creditControlled'] == 1,
    addresses: _list(j['addresses'], CustomerAddress.fromJson),
    recentOrders: _list(j['recentOrders'], RecentOrder.fromJson),
    recentReceipts: _list(j['recentReceipts'], RecentReceipt.fromJson),
    recentReturns: _list(j['recentReturns'], RecentReturn.fromJson),
    frequentGoods: _list(j['frequentGoods'], FrequentGoods.fromJson),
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

  static int? _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  /// 服务端已 LIMIT 5，客户端再兜底截断，保证「列表最多 5 条」契约。
  static List<T> _list<T>(
    Object? value,
    T Function(Map<String, dynamic>) parse,
  ) => value is List
      ? value
            .whereType<Map>()
            .map((row) => parse(Map<String, dynamic>.from(row)))
            .take(5)
            .toList(growable: false)
      : const [];
}

/// 客户地址（base_customer_address）。
class CustomerAddress {
  final String addressId;
  final String? addressName;
  final String? contactName;
  final String? contactMobile;
  final String? province;
  final String? city;
  final String? district;
  final String? detailAddress;
  final double? longitude;
  final double? latitude;
  final bool isDefault;
  final int? sortOrder;
  final String? remark;

  const CustomerAddress({
    required this.addressId,
    this.addressName,
    this.contactName,
    this.contactMobile,
    this.province,
    this.city,
    this.district,
    this.detailAddress,
    this.longitude,
    this.latitude,
    this.isDefault = false,
    this.sortOrder,
    this.remark,
  });

  factory CustomerAddress.fromJson(Map<String, dynamic> j) => CustomerAddress(
    addressId: CustomerDetail._text(j['addressId']),
    addressName: CustomerDetail._nullableText(j['addressName']),
    contactName: CustomerDetail._nullableText(j['contactName']),
    contactMobile: CustomerDetail._nullableText(j['contactMobile']),
    province: CustomerDetail._nullableText(j['province']),
    city: CustomerDetail._nullableText(j['city']),
    district: CustomerDetail._nullableText(j['district']),
    detailAddress: CustomerDetail._nullableText(j['detailAddress']),
    longitude: CustomerDetail._number(j['longitude']),
    latitude: CustomerDetail._number(j['latitude']),
    isDefault: j['isDefault'] == true || j['isDefault'] == 1,
    sortOrder: CustomerDetail._int(j['sortOrder']),
    remark: CustomerDetail._nullableText(j['remark']),
  );
}

/// 最近往来（sales_order 最近 5 单，amount 无权限时脱敏为 null）。
class RecentOrder {
  final String orderId;
  final String orderNo;
  final String? billDate;
  final String? createdAt;
  final String? status;
  final String? outboundStatus;
  final String? deliveryType;
  final double? amount;

  const RecentOrder({
    required this.orderId,
    required this.orderNo,
    this.billDate,
    this.createdAt,
    this.status,
    this.outboundStatus,
    this.deliveryType,
    this.amount,
  });

  factory RecentOrder.fromJson(Map<String, dynamic> j) => RecentOrder(
    orderId: CustomerDetail._text(j['orderId']),
    orderNo: CustomerDetail._text(j['orderNo']),
    billDate: CustomerDetail._nullableText(j['billDate']),
    createdAt: CustomerDetail._nullableText(j['createdAt']),
    status: CustomerDetail._nullableText(j['status']),
    outboundStatus: CustomerDetail._nullableText(j['outboundStatus']),
    deliveryType: CustomerDetail._nullableText(j['deliveryType']),
    amount: CustomerDetail._number(j['amount']),
  );

  String get statusText => orderStatusText(status);
  String get deliveryText => deliveryTypeText(deliveryType);
}

/// 最近往来 · 收款（fin_receipt_bill，本人+当前仓，receiptAmount 无权限时脱敏为 null）。
class RecentReceipt {
  final String receiptNo;
  final String paymentMethod;
  final String paymentMethodText;
  final double? amount;
  final String status;
  final String statusText;
  final String? receiptDate;
  final String? createdAt;

  const RecentReceipt({
    required this.receiptNo,
    this.paymentMethod = '',
    this.paymentMethodText = '',
    this.amount,
    this.status = '',
    this.statusText = '',
    this.receiptDate,
    this.createdAt,
  });

  factory RecentReceipt.fromJson(Map<String, dynamic> j) => RecentReceipt(
    receiptNo: CustomerDetail._text(j['receiptNo']),
    paymentMethod: CustomerDetail._text(j['paymentMethod']),
    paymentMethodText: CustomerDetail._text(j['paymentMethodText']),
    amount: CustomerDetail._number(j['receiptAmount']),
    status: CustomerDetail._text(j['status']),
    statusText: CustomerDetail._text(j['statusText']),
    receiptDate: CustomerDetail._nullableText(j['receiptDate']),
    createdAt: CustomerDetail._nullableText(j['createdAt']),
  );
}

/// 最近往来 · 退货（sales_return_apply，本人归属+当前仓，amount 无权限时脱敏为 null）。
class RecentReturn {
  final String applyNo;
  final String status;
  final String statusText;
  final double? amount;
  final String? createdAt;

  const RecentReturn({
    required this.applyNo,
    this.status = '',
    this.statusText = '',
    this.amount,
    this.createdAt,
  });

  factory RecentReturn.fromJson(Map<String, dynamic> j) => RecentReturn(
    applyNo: CustomerDetail._text(j['applyNo']),
    status: CustomerDetail._text(j['status']),
    statusText: CustomerDetail._text(j['statusText']),
    amount: CustomerDetail._number(j['amount']),
    createdAt: CustomerDetail._nullableText(j['createdAt']),
  );
}

/// 常购商品（近 90 天，averagePrice 无权限时脱敏为 null）。
class FrequentGoods {
  final String goodsCode;
  final String goodsName;
  final String? unitName;
  final double? totalQty;
  final double? averagePrice;
  final int orderCount;
  final String? lastOrderDate;

  const FrequentGoods({
    required this.goodsCode,
    required this.goodsName,
    this.unitName,
    this.totalQty,
    this.averagePrice,
    this.orderCount = 0,
    this.lastOrderDate,
  });

  factory FrequentGoods.fromJson(Map<String, dynamic> j) => FrequentGoods(
    goodsCode: CustomerDetail._text(j['goodsCode']),
    goodsName: CustomerDetail._text(j['goodsName']),
    unitName: CustomerDetail._nullableText(j['unitName']),
    totalQty: CustomerDetail._number(j['totalQty']),
    averagePrice: CustomerDetail._number(j['averagePrice']),
    orderCount: CustomerDetail._int(j['orderCount']) ?? 0,
    lastOrderDate: CustomerDetail._nullableText(j['lastOrderDate']),
  );
}
