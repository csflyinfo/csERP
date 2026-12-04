import '../models/performance.dart';
import 'api_service.dart';

/// 业务员端业绩看板（原型 28）真实接口。
///
/// 契约：`POST /sales/app/performance/summary`，请求体 `{period}`，
/// 期间取值 MONTH / LAST_MONTH / QUARTER / YEAR（默认 MONTH）。
class PerformanceService {
  final ApiService _api;

  PerformanceService(this._api);
  static final PerformanceService instance = PerformanceService(
    ApiService.instance,
  );

  Future<PerformanceSummary> summary({String period = 'MONTH'}) async {
    final data = await _api.post(
      '/sales/app/performance/summary',
      body: {'period': period},
    );
    if (data is! Map) {
      throw const FormatException('业绩响应格式不正确');
    }
    return PerformanceSummary.fromJson(Map<String, dynamic>.from(data));
  }
}
