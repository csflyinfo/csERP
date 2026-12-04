/// 工作台首页数据模型。
///
/// 骨架阶段工作台只接一个真实聚合接口（业务员APP产品方案-V1.3 §5.2：
/// 轻量聚合，不直查明细表）。字段全部可缺省：后端接口未上线或字段未就绪
/// 时页面只渲染已下发的部分，其余区块显示空态，绝不填充原型假数据。
library;

class HomeDashboard {
  /// 本月净销售额（工作台蓝色数据卡主数字）。
  final double? netSales;
  final double? orderAmount;
  final double? signedSales;
  final double? returnAmount;
  final double? receiptAmount;
  final double? arBalance;
  final String? periodStart;
  final String? periodEnd;
  final String? warehouseId;
  final String? warehouseName;

  // 今日待办四格
  final int? pendingVisit;
  final int? visitTotal;
  final int? pendingOrderCount;
  final int? pendingArCustomer;

  /// 待交账金额（原型显示金额，待办格黄色）。
  final double? pendingHandoverAmount;

  const HomeDashboard({
    this.netSales,
    this.orderAmount,
    this.signedSales,
    this.returnAmount,
    this.receiptAmount,
    this.arBalance,
    this.periodStart,
    this.periodEnd,
    this.warehouseId,
    this.warehouseName,
    this.pendingVisit,
    this.visitTotal,
    this.pendingOrderCount,
    this.pendingArCustomer,
    this.pendingHandoverAmount,
  });

  factory HomeDashboard.fromJson(Map<String, dynamic> j) => HomeDashboard(
    netSales: _num(j['netSales']) ?? _num(j['netSalesAmount']),
    orderAmount: _num(j['orderAmount']),
    signedSales: _num(j['signedSales']),
    returnAmount: _num(j['returnAmount']),
    receiptAmount: _num(j['receiptAmount']),
    arBalance: _num(j['arBalance']),
    periodStart: j['periodStart']?.toString(),
    periodEnd: j['periodEnd']?.toString(),
    warehouseId: j['warehouseId']?.toString(),
    warehouseName: j['warehouseName']?.toString(),
    pendingVisit: _int(j['pendingVisit']),
    visitTotal: _int(j['visitTotal']),
    pendingOrderCount: _int(j['pendingOrderCount']),
    pendingArCustomer: _int(j['pendingArCustomer']),
    pendingHandoverAmount: _num(j['pendingHandoverAmount']),
  );

  static double? _num(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String && v.isNotEmpty) return double.tryParse(v);
    return null;
  }

  static int? _int(Object? v) => _num(v)?.toInt();
}
