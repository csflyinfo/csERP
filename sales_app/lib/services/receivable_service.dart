import '../models/receivable.dart';
import 'api_service.dart';

/// 本人当前仓、指定客户的真实应收查询；选择不在这里修改结算状态。
class ReceivableService {
  final ApiService _api;

  ReceivableService(this._api);

  static final ReceivableService instance = ReceivableService(
    ApiService.instance,
  );

  Future<ReceivablePageData> page({
    required String customerCode,
    required int pageNo,
    int pageSize = 20,
    String keyword = '',
    bool overdueOnly = false,
  }) async {
    final data = await _api.post(
      '/sales/app/ar/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {
          'customerCode': customerCode,
          if (keyword.trim().isNotEmpty) 'keyword': keyword.trim(),
          if (overdueOnly) 'overdueOnly': true,
        },
      },
    );
    if (data is! Map) throw const FormatException('应收列表响应格式不正确');
    return ReceivablePageData.fromJson(Map<String, dynamic>.from(data));
  }
}
