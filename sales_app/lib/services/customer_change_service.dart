import '../models/customer_change.dart';
import 'api_service.dart';

/// 客户档案变更申请：提交/进度/详情/撤回全部走真实服务端。
///
/// 提交只带「本次确实要改」的字段（与草稿语义一致：null 不发送 = 不修改，
/// 空串/空数组发送 = 明确清空）；服务端白名单之外一律拒绝。
/// 审核通过前档案仍按原值正常交易，页面不得宣称已直接修改档案。
class CustomerChangeService {
  final ApiService _api;

  CustomerChangeService(this._api);
  static final CustomerChangeService instance = CustomerChangeService(
    ApiService.instance,
  );

  /// 提交变更申请。clientRequestId 稳定幂等（CUST_CHANGE_SUBMIT）。
  Future<CustomerChangeSubmitResult> submit({
    required String clientRequestId,
    required String customerCode,
    String? contactName,
    String? mobile,
    double? longitude,
    double? latitude,
    String? storePhotoUrl,
    String? storePhotoObjectKey,
    List<CustomerChangeAddress>? addresses,
    String? reason,
  }) async {
    final data = await _api.post(
      '/sales/app/customer-change/submit',
      body: {
        'clientRequestId': clientRequestId,
        'customerCode': customerCode,
        if (contactName != null) 'contactName': contactName,
        if (mobile != null) 'mobile': mobile,
        if (longitude != null) 'longitude': longitude,
        if (latitude != null) 'latitude': latitude,
        if (storePhotoUrl != null) 'storePhotoUrl': storePhotoUrl,
        if (storePhotoObjectKey != null)
          'storePhotoObjectKey': storePhotoObjectKey,
        if (addresses != null)
          'addresses': addresses.map((a) => a.toJson()).toList(growable: false),
        if (reason != null) 'reason': reason,
      },
    );
    if (data is! Map) throw const FormatException('档案变更响应格式不正确');
    return CustomerChangeSubmitResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 我的变更申请分页。status 传空串 = 全部（后端 ALL/PENDING/APPROVED/
  /// REJECTED/CANCELLED）。
  Future<CustomerChangePageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
  }) async {
    final data = await _api.post(
      '/sales/app/customer-change/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {if (status.isNotEmpty) 'status': status},
      },
    );
    if (data is! Map) throw const FormatException('档案变更进度响应格式不正确');
    return CustomerChangePageData.fromJson(Map<String, dynamic>.from(data));
  }

  Future<CustomerChangeDetail> detail(String applyId) async {
    final data = await _api.post(
      '/sales/app/customer-change/detail',
      body: {'applyId': applyId},
    );
    if (data is! Map) throw const FormatException('档案变更详情响应格式不正确');
    return CustomerChangeDetail.fromJson(Map<String, dynamic>.from(data));
  }

  /// 撤回本人 PENDING 申请（服务端置 CANCELLED，不删记录）。
  Future<void> cancel(String applyId) async {
    await _api.post(
      '/sales/app/customer-change/cancel',
      body: {'applyId': applyId},
    );
  }
}
