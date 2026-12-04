/// 拜访计划模型（原型屏 25/34，A3）。
///
/// `GET /sales/app/visit-plan/list` 返回今天起未来 7 天，无计划日期
/// source 为 null；计划明细状态只由服务端定义（PENDING 待拜访 /
/// VISITING 拜访中 / COMPLETED 已完成）。
library;

class VisitPlanItem {
  final String itemId;
  final String customerCode;
  final String customerName;
  final String address;
  final String plannedAt;
  final String status;
  final String source;
  final String remark;

  /// 已执行（拜访中/已完成）明细挂的真实拜访记录号；待拜访为空串。
  /// 由服务端返回（visit_record_id），本地不猜测。
  final String recordId;

  const VisitPlanItem({
    required this.itemId,
    required this.customerCode,
    required this.customerName,
    required this.address,
    required this.plannedAt,
    required this.status,
    required this.source,
    required this.remark,
    this.recordId = '',
  });

  factory VisitPlanItem.fromJson(Map<String, dynamic> j) => VisitPlanItem(
    itemId: _text(j['itemId']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    address: _text(j['address']),
    plannedAt: _text(j['plannedAt']),
    status: _text(j['status']),
    source: _text(j['source']),
    remark: _text(j['remark']),
    recordId: _text(j['recordId']),
  );

  bool get pending => status == 'PENDING';
  bool get visiting => status == 'VISITING';
  bool get completed => status == 'COMPLETED';

  /// 是否为后台代建计划（来源由服务端裁决，本地不推断）。
  bool get adminCreated => source == 'ADMIN';

  static String _text(Object? value) => value?.toString() ?? '';
}

class VisitPlanDay {
  final String date;

  /// 服务端计划主键；无计划日期为 null，消息深链凭它定位日期。
  final String? planId;
  final String? source;
  final String remark;
  final List<VisitPlanItem> items;

  const VisitPlanDay({
    required this.date,
    this.planId,
    required this.source,
    required this.remark,
    required this.items,
  });

  factory VisitPlanDay.fromJson(Map<String, dynamic> j) {
    final raw = j['items'];
    return VisitPlanDay(
      date: _text(j['date']),
      planId: j['planId'] == null ? null : _text(j['planId']),
      source: j['source'] == null ? null : _text(j['source']),
      remark: _text(j['remark']),
      items: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      VisitPlanItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
    );
  }

  bool get adminCreated => source == 'ADMIN';

  static String _text(Object? value) => value?.toString() ?? '';
}

class VisitPlansData {
  final List<VisitPlanDay> days;

  const VisitPlansData({required this.days});

  factory VisitPlansData.fromJson(Map<String, dynamic> j) {
    final raw = j['days'];
    return VisitPlansData(
      days: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      VisitPlanDay.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
    );
  }

  VisitPlanDay? dayAt(int index) => days.length > index ? days[index] : null;
}

/// 整次保存的明细输入（顺序即门店拜访顺序，由服务端按提交顺序编 seq）。
class VisitPlanItemInput {
  final String customerCode;
  final String plannedAt;
  final String remark;

  const VisitPlanItemInput({
    required this.customerCode,
    this.plannedAt = '',
    this.remark = '',
  });

  Map<String, dynamic> toJson() => {
    'customerCode': customerCode,
    'plannedAt': plannedAt,
    'remark': remark,
  };
}

class VisitPlanSaveResult {
  final String date;
  final int itemCount;
  final List<VisitPlanSavedItem> savedItems;

  const VisitPlanSaveResult({
    required this.date,
    required this.itemCount,
    required this.savedItems,
  });

  factory VisitPlanSaveResult.fromJson(Map<String, dynamic> j) {
    final raw = j['savedItems'];
    return VisitPlanSaveResult(
      date: _text(j['date']),
      itemCount: _int(j['itemCount']),
      savedItems: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => VisitPlanSavedItem.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : const [],
    );
  }

  static String _text(Object? value) => value?.toString() ?? '';

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class VisitPlanSavedItem {
  final String itemId;
  final String customerCode;
  final String status;

  const VisitPlanSavedItem({
    required this.itemId,
    required this.customerCode,
    required this.status,
  });

  factory VisitPlanSavedItem.fromJson(Map<String, dynamic> j) =>
      VisitPlanSavedItem(
        itemId: _text(j['itemId']),
        customerCode: _text(j['customerCode']),
        status: _text(j['status']),
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

class VisitPlanQuickAddResult {
  final String itemId;
  final String customerCode;
  final String date;
  final bool existed;

  const VisitPlanQuickAddResult({
    required this.itemId,
    required this.customerCode,
    required this.date,
    required this.existed,
  });

  factory VisitPlanQuickAddResult.fromJson(Map<String, dynamic> j) =>
      VisitPlanQuickAddResult(
        itemId: _text(j['itemId']),
        customerCode: _text(j['customerCode']),
        date: _text(j['date']),
        existed: j['existed'] == true || j['existed'] == 1,
      );

  static String _text(Object? value) => value?.toString() ?? '';
}
