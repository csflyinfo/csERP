/// 业务员端业绩看板（原型 28 我的业绩）数据模型。
///
/// 契约：`POST /sales/app/performance/summary`（SalesAppPerformanceController），
/// 期间取值 MONTH / LAST_MONTH / QUARTER / YEAR。所有金额可被字段权限
/// 脱敏为 null（FieldMasker），模型一律保留 null，页面显示「¥—」，
/// 绝不把缺权限当 0 伪造。
library;

class PerformanceSummary {
  final String period;
  final String? periodStart;
  final String? periodEnd;
  final String? warehouseId;
  final String? warehouseName;

  /// 订单业绩 = 已审核订单含税金额（按订单业务日期归属）。
  final double? orderAmount;

  /// 签收销售额 = 实际签收含税金额（按签收日期，拒收不计）。
  final double? signedSales;

  /// 退货金额 = 实际退货含税金额（按实际入库日期，申请/回收不扣）。
  final double? returnAmount;

  /// 净销售额 = 签收 − 退货（跨期退货扣当期，允许负数）。
  final double? netSales;

  /// 回款金额（已核销收款，按核销日期）。
  final double? receiptAmount;

  /// 应收余额（当前快照，与期间无关）。
  final double? arBalance;

  /// 其中逾期应收：未收金额为正、到期日早于今天；同为当前快照。
  final double? overdueArBalance;

  // ---- 环比（comparison）----

  final String? previousStart;
  final String? previousEnd;
  final double? previousNetSales;

  /// 上期净销售为 0 时后端返回 null（前端显示「—」），不产生无穷/伪 0。
  final double? growthRate;

  // ---- 近 6 个月订单额趋势 ----
  final List<TrendPoint> trend;

  // ---- Top5 ----
  final List<CustomerTop> customerTop5;
  final List<GoodsTop> goodsTop5;

  const PerformanceSummary({
    this.period = 'MONTH',
    this.periodStart,
    this.periodEnd,
    this.warehouseId,
    this.warehouseName,
    this.orderAmount,
    this.signedSales,
    this.returnAmount,
    this.netSales,
    this.receiptAmount,
    this.arBalance,
    this.overdueArBalance,
    this.previousStart,
    this.previousEnd,
    this.previousNetSales,
    this.growthRate,
    this.trend = const [],
    this.customerTop5 = const [],
    this.goodsTop5 = const [],
  });

  factory PerformanceSummary.fromJson(Map<String, dynamic> j) {
    final comparison = j['comparison'];
    final comparisonMap = comparison is Map
        ? Map<String, dynamic>.from(comparison)
        : const <String, dynamic>{};
    return PerformanceSummary(
      period: j['period']?.toString() ?? 'MONTH',
      periodStart: j['periodStart']?.toString(),
      periodEnd: j['periodEnd']?.toString(),
      warehouseId: j['warehouseId']?.toString(),
      warehouseName: j['warehouseName']?.toString(),
      orderAmount: _num(j['orderAmount']),
      signedSales: _num(j['signedSales']),
      returnAmount: _num(j['returnAmount']),
      netSales: _num(j['netSales']),
      receiptAmount: _num(j['receiptAmount']),
      arBalance: _num(j['arBalance']),
      overdueArBalance: _num(j['overdueArBalance']),
      previousStart: comparisonMap['previousStart']?.toString(),
      previousEnd: comparisonMap['previousEnd']?.toString(),
      previousNetSales: _num(comparisonMap['previousNetSales']),
      growthRate: _num(comparisonMap['growthRate']),
      trend: _list(j['trend'], TrendPoint.fromJson),
      customerTop5: _list(j['customerTop5'], CustomerTop.fromJson),
      goodsTop5: _list(j['goodsTop5'], GoodsTop.fromJson),
    );
  }

  static List<T> _list<T>(Object? raw, T Function(Map<String, dynamic>) from) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => from(Map<String, dynamic>.from(e)))
        .toList();
  }

  static double? _num(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String && v.isNotEmpty) return double.tryParse(v);
    return null;
  }
}

/// 近 6 个月订单额趋势点（month=yyyy-MM，含 0 补月）。
class TrendPoint {
  final String month;
  final double? orderAmount;

  const TrendPoint({required this.month, this.orderAmount});

  factory TrendPoint.fromJson(Map<String, dynamic> j) => TrendPoint(
    month: j['month']?.toString() ?? '',
    orderAmount: PerformanceSummary._num(j['orderAmount']),
  );

  /// 「2026-06」→「6月」。
  String get monthLabel {
    final parts = month.split('-');
    if (parts.length != 2) return month;
    final m = int.tryParse(parts[1]);
    if (m == null) return month;
    return '$m月';
  }
}

/// 客户 Top5：期内已审核订单含税金额降序（并列按客户编码）。
class CustomerTop {
  final String customerCode;
  final String customerName;
  final int orderCount;
  final double? amount;

  const CustomerTop({
    required this.customerCode,
    required this.customerName,
    this.orderCount = 0,
    this.amount,
  });

  factory CustomerTop.fromJson(Map<String, dynamic> j) => CustomerTop(
    customerCode: j['customerCode']?.toString() ?? '',
    customerName: j['customerName']?.toString() ?? '',
    orderCount: _int(j['orderCount']),
    amount: PerformanceSummary._num(j['amount']),
  );

  static int _int(Object? v) => PerformanceSummary._num(v)?.toInt() ?? 0;
}

/// 商品 Top5：期内已审核订单明细含税金额降序。
class GoodsTop {
  final String goodsCode;
  final String goodsName;
  final double? totalQty;
  final double? amount;

  const GoodsTop({
    required this.goodsCode,
    required this.goodsName,
    this.totalQty,
    this.amount,
  });

  factory GoodsTop.fromJson(Map<String, dynamic> j) => GoodsTop(
    goodsCode: j['goodsCode']?.toString() ?? '',
    goodsName: j['goodsName']?.toString() ?? '',
    totalQty: PerformanceSummary._num(j['totalQty']),
    amount: PerformanceSummary._num(j['amount']),
  );
}

/// 业绩期间常量（与后端 PERIODS 一致）。
class PerformancePeriod {
  PerformancePeriod._();

  static const month = 'MONTH';
  static const lastMonth = 'LAST_MONTH';
  static const quarter = 'QUARTER';
  static const year = 'YEAR';

  static const options = [
    (value: month, label: '本月'),
    (value: lastMonth, label: '上月'),
    (value: quarter, label: '本季'),
    (value: year, label: '本年'),
  ];
}
