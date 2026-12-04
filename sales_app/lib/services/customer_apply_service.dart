import '../models/customer_apply.dart';
import 'api_service.dart';

/// 拓店申请：提交/进度/详情全部走真实服务端。
/// 提交必须在线，审核结果（PENDING/APPROVED/REJECTED）只以服务端为准；
/// 服务端没有拓店申请的取消端点，进度页不提供撤回。
class CustomerApplyService {
  final ApiService _api;

  CustomerApplyService(this._api);
  static final CustomerApplyService instance = CustomerApplyService(
    ApiService.instance,
  );

  /// 提交拓店申请。clientRequestId 为稳定幂等键（服务端 CUST_APPLY_SUBMIT
  /// 幂等表），网络重试不会重复建单；applyNo 由服务端生成。
  Future<CustomerApplySubmitResult> submit({
    required String clientRequestId,
    required String customerName,
    required String contactName,
    required String mobile,
    required String detailAddress,
    required String channelType,
    required String estimatedLevel,
    required double? longitude,
    required double? latitude,
    required String storePhotoUrl,
    required String storePhotoObjectKey,
  }) async {
    final data = await _api.post(
      '/sales/app/customer-apply/submit',
      body: {
        'clientRequestId': clientRequestId,
        'customerName': customerName,
        'contactName': contactName,
        'mobile': mobile,
        'detailAddress': detailAddress,
        'channelType': channelType,
        'estimatedLevel': estimatedLevel,
        if (longitude != null) 'longitude': longitude,
        if (latitude != null) 'latitude': latitude,
        if (storePhotoUrl.isNotEmpty) 'storePhotoUrl': storePhotoUrl,
        if (storePhotoObjectKey.isNotEmpty)
          'storePhotoObjectKey': storePhotoObjectKey,
      },
    );
    if (data is! Map) throw const FormatException('拓店申请响应格式不正确');
    return CustomerApplySubmitResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 我的申请进度。status 传空串 = 全部。
  Future<CustomerApplyPageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
  }) async {
    final data = await _api.post(
      '/sales/app/customer-apply/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {if (status.isNotEmpty) 'status': status},
      },
    );
    if (data is! Map) throw const FormatException('拓店进度响应格式不正确');
    return CustomerApplyPageData.fromJson(Map<String, dynamic>.from(data));
  }

  Future<CustomerApplyDetail> detail(String applyId) async {
    final data = await _api.post(
      '/sales/app/customer-apply/detail',
      body: {'applyId': applyId},
    );
    if (data is! Map) throw const FormatException('拓店详情响应格式不正确');
    return CustomerApplyDetail.fromJson(Map<String, dynamic>.from(data));
  }
}
