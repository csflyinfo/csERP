import '../models/visit_plan.dart';
import 'api_service.dart';

/// 拜访计划：未来 7 天列表 / 整次保存 / 当天快速加入。
/// 计划状态（PENDING/VISITING/COMPLETED）与来源（SELF/ADMIN）只由
/// 服务端定义；save 只替换 PENDING 明细、保留已执行明细，ADMIN 计划拒绝。
class VisitPlanService {
  final ApiService _api;

  VisitPlanService(this._api);
  static final VisitPlanService instance = VisitPlanService(
    ApiService.instance,
  );

  /// 今天起未来 7 天计划（无计划日期 source 为 null、items 为空）。
  Future<VisitPlansData> list() async {
    final data = await _api.post('/sales/app/visit-plan/list', body: const {});
    if (data is! Map) throw const FormatException('拜访计划响应格式不正确');
    return VisitPlansData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 整次保存：items 顺序即门店拜访顺序（服务端按提交顺序编 seq）。
  Future<VisitPlanSaveResult> save({
    required String clientRequestId,
    required String date,
    required List<VisitPlanItemInput> items,
    String remark = '',
  }) async {
    final data = await _api.post(
      '/sales/app/visit-plan/save',
      body: {
        'clientRequestId': clientRequestId,
        'date': date,
        'remark': remark,
        'items': items.map((i) => i.toJson()).toList(growable: false),
      },
    );
    if (data is! Map) throw const FormatException('拜访计划保存响应格式不正确');
    return VisitPlanSaveResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 当天快速加入（只服务今天；客户已在计划中时服务端幂等返回 existed）。
  Future<VisitPlanQuickAddResult> quickAdd({
    required String clientRequestId,
    required String customerCode,
  }) async {
    final data = await _api.post(
      '/sales/app/visit-plan/quick-add',
      body: {'clientRequestId': clientRequestId, 'customerCode': customerCode},
    );
    if (data is! Map) throw const FormatException('快速加入响应格式不正确');
    return VisitPlanQuickAddResult.fromJson(Map<String, dynamic>.from(data));
  }
}
