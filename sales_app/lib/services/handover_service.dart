import '../models/handover.dart';
import 'api_service.dart';

/// 屏 19～21 的真实交账接口；创建请求使用稳定幂等键和整数分转换的十进制金额。
class HandoverService {
  final ApiService _api;

  HandoverService(this._api);
  static final HandoverService instance = HandoverService(ApiService.instance);

  Future<HandoverCandidates> candidates() async {
    final data = await _api.post('/sales/app/handover/candidates', body: {});
    if (data is! Map) throw const FormatException('待交账列表响应格式不正确');
    return HandoverCandidates.fromJson(Map<String, dynamic>.from(data));
  }

  Future<HandoverRecord> create({
    required String clientRequestId,
    required List<String> receiptIds,
    required int actualAmountCents,
    required String remark,
  }) async {
    final data = await _api.post(
      '/sales/app/handover/create',
      body: {
        'clientRequestId': clientRequestId,
        'receiptIds': receiptIds,
        'actualAmount': moneyCentsText(actualAmountCents),
        'remark': remark,
      },
    );
    if (data is! Map) throw const FormatException('交账提交响应格式不正确');
    final result = HandoverRecord.fromJson(Map<String, dynamic>.from(data));
    if (result.handoverNo.isEmpty) {
      throw const FormatException('交账提交未返回真实交账单号');
    }
    return result;
  }

  Future<HandoverPageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
  }) async {
    final data = await _api.post(
      '/sales/app/handover/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {if (status.isNotEmpty) 'status': status},
      },
    );
    if (data is! Map) throw const FormatException('交账记录响应格式不正确');
    return HandoverPageData.fromJson(Map<String, dynamic>.from(data));
  }

  Future<HandoverRecord> detail(String handoverNo) async {
    final data = await _api.post(
      '/sales/app/handover/detail',
      body: {'handoverNo': handoverNo},
    );
    if (data is! Map) throw const FormatException('交账详情响应格式不正确');
    return HandoverRecord.fromJson(Map<String, dynamic>.from(data));
  }
}
