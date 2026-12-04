import '../models/visit_record.dart';
import 'api_service.dart';

/// 拜访签到/离店/记录。有效拜访由服务端裁决（签到+离店+至少一项结果），
/// 本地不计算；单据关联（refs）必须显式填单号，服务端校验
/// 同客户/本人真实性，不允许按时间猜测。
class VisitService {
  final ApiService _api;

  VisitService(this._api);
  static final VisitService instance = VisitService(ApiService.instance);

  /// 签到：同天同客户重复签到服务端直接返回首次结果（repeated=true）。
  /// location 为可选项，但仅来自 VisitLocationGateway 的真实定位，
  /// 不得伪造 0,0。
  Future<VisitCheckinResult> checkin({
    required String clientRequestId,
    required String customerCode,
    double? longitude,
    double? latitude,
    double? accuracy,
    String referenceTime = '',
  }) async {
    final data = await _api.post(
      '/sales/app/visit/checkin',
      body: {
        'clientRequestId': clientRequestId,
        'customerCode': customerCode,
        'location': {
          if (longitude != null) 'longitude': longitude,
          if (latitude != null) 'latitude': latitude,
          if (accuracy != null) 'accuracy': accuracy,
          if (referenceTime.isNotEmpty) 'referenceTime': referenceTime,
        },
      },
    );
    if (data is! Map) throw const FormatException('签到响应格式不正确');
    return VisitCheckinResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 离店完成：results ∈ ORDER/RECEIPT/RETURN/COMMUNICATION；refs 单号
  /// 与照片（objectKey 限定 SALES_APP/{code}/VISIT/ 命名空间）由服务端校验。
  Future<VisitCheckoutResult> checkout({
    required String clientRequestId,
    required String recordId,
    required List<String> results,
    String orderNo = '',
    String receiptNo = '',
    String applyNo = '',
    String communication = '',
    List<VisitPhoto> photos = const [],
    required double longitude,
    required double latitude,
    double? accuracy,
    required String referenceTime,
  }) async {
    final data = await _api.post(
      '/sales/app/visit/checkout',
      body: {
        'clientRequestId': clientRequestId,
        'recordId': recordId,
        'results': results,
        'refs': {
          if (orderNo.trim().isNotEmpty) 'orderNo': orderNo.trim(),
          if (receiptNo.trim().isNotEmpty) 'receiptNo': receiptNo.trim(),
          if (applyNo.trim().isNotEmpty) 'applyNo': applyNo.trim(),
        },
        'communication': communication,
        'photos': photos.map((p) => p.toJson()).toList(growable: false),
        'location': {
          'longitude': longitude,
          'latitude': latitude,
          if (accuracy != null) 'accuracy': accuracy,
          'referenceTime': referenceTime,
        },
      },
    );
    if (data is! Map) throw const FormatException('离店响应格式不正确');
    return VisitCheckoutResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 拜访记录列表：period ∈ THIS_WEEK/LAST_WEEK/THIS_MONTH（服务端限定）。
  Future<VisitRecordsData> records({required String period}) async {
    final data = await _api.post(
      '/sales/app/visit/records',
      body: {'period': period},
    );
    if (data is! Map) throw const FormatException('拜访记录响应格式不正确');
    return VisitRecordsData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 拜访记录详情（只读）：本人隔离由服务端校验，返回真实记录字段 +
  /// 单据引用快照 + 照片 + 签到/离店位置。
  Future<VisitRecordDetail> detail(String recordId) async {
    final data = await _api.post(
      '/sales/app/visit/detail',
      body: {'recordId': recordId},
    );
    if (data is! Map) throw const FormatException('拜访详情响应格式不正确');
    return VisitRecordDetail.fromJson(Map<String, dynamic>.from(data));
  }
}
