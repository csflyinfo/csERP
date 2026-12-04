/// 拜访计划编辑草稿：按日期存储一份。
///
/// 仅保存门店顺序（customerCode 列表）与整日备注；恢复后仍需用户
/// 主动点保存才会走真实 save 接口，成功后才清除同键草稿。
library;

class VisitPlanDraft {
  final String date;
  final List<String> customerCodes;
  final String remark;
  final String clientRequestId;

  const VisitPlanDraft({
    required this.date,
    required this.customerCodes,
    required this.remark,
    this.clientRequestId = '',
  });

  factory VisitPlanDraft.fromJson(Map<String, dynamic> j) {
    final raw = j['customerCodes'];
    return VisitPlanDraft(
      date: j['date']?.toString() ?? '',
      customerCodes: raw is List
          ? raw
                .map((e) => e?.toString() ?? '')
                .where((s) => s.isNotEmpty)
                .toList()
          : const [],
      remark: j['remark']?.toString() ?? '',
      clientRequestId: j['clientRequestId']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'date': date,
    'customerCodes': customerCodes,
    'remark': remark,
    'clientRequestId': clientRequestId,
  };
}
