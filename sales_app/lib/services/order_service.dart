import 'package:dio/dio.dart';
import '../models/order.dart';
import 'api_service.dart';

/// 在线开单提交。幂等键 clientRequestId 由调用方（开单会话）固定：
/// 弱网失败用同键重试不会产生双单；服务端对已成功但响应丢失的同键
/// 重放返回首次结果，同键不同载荷则拒绝（「请求内容不一致」）。
/// 请求体价格/金额被服务端忽略，权威价格与库存以服务端为准。
class OrderService {
  final ApiService _api;

  OrderService(this._api);

  static final OrderService instance = OrderService(ApiService.instance);

  Future<OrderCreateResult> create({
    required String clientRequestId,
    required String customerCode,
    required String deliveryType,
    String? expectedDeliveryDate,
    String? remark,
    required List<Map<String, dynamic>> details,
    String? approverAccount,
    String? approverPassword,
  }) async {
    final data = await _api.post(
      '/sales/app/order/create',
      body: {
        'clientRequestId': clientRequestId,
        'customerCode': customerCode,
        'deliveryType': deliveryType,
        if (expectedDeliveryDate != null && expectedDeliveryDate.isNotEmpty)
          'expectedDeliveryDate': expectedDeliveryDate,
        if (remark != null && remark.isNotEmpty) 'remark': remark,
        'details': details,
        // 授权字段仅当次内存传参：不进草稿、不写日志；服务端指纹也不含它们。
        if (approverAccount != null && approverAccount.isNotEmpty)
          'approverAccount': approverAccount,
        if (approverPassword != null && approverPassword.isNotEmpty)
          'approverPassword': approverPassword,
      },
    );
    if (data is! Map) throw const FormatException('订单提交响应格式不正确');
    return OrderCreateResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 本人当前仓订单分页；状态计数由后端按相同客户/日期条件计算。
  Future<OrderPageData> page({
    required int pageNo,
    int pageSize = 20,
    Map<String, dynamic> filters = const {},
  }) async {
    final data = await _api.post(
      '/sales/app/order/page',
      body: {'pageNo': pageNo, 'pageSize': pageSize, 'filters': filters},
    );
    if (data is! Map) throw const FormatException('订单列表响应格式不正确');
    return OrderPageData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 修改订单（仅 PENDING 可改，服务端重新取价并按「可用 + 本单已占用」校验库存）。
  /// 同 create 一样固定幂等键重放：授权字段仅当次内存传参。
  Future<OrderUpdateResult> update({
    required String clientRequestId,
    required String orderId,
    required String customerCode,
    required String deliveryType,
    String? remark,
    required List<Map<String, dynamic>> details,
    String? approverAccount,
    String? approverPassword,
  }) async {
    final data = await _api.post(
      '/sales/app/order/update',
      body: {
        'clientRequestId': clientRequestId,
        'orderId': orderId,
        'customerCode': customerCode,
        'deliveryType': deliveryType,
        if (remark != null && remark.isNotEmpty) 'remark': remark,
        'details': details,
        if (approverAccount != null && approverAccount.isNotEmpty)
          'approverAccount': approverAccount,
        if (approverPassword != null && approverPassword.isNotEmpty)
          'approverPassword': approverPassword,
      },
    );
    if (data is! Map) throw const FormatException('订单修改响应格式不正确');
    return OrderUpdateResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 撤销订单（PENDING/APPROVED 可撤，释放未出库部分的库存占用）。
  /// 同键重放：弱网失败重试不会重复释放。
  Future<OrderCloseResult> close({
    required String clientRequestId,
    required String orderId,
  }) async {
    final data = await _api.post(
      '/sales/app/order/close',
      body: {'clientRequestId': clientRequestId, 'orderId': orderId},
    );
    if (data is! Map) throw const FormatException('订单撤销响应格式不正确');
    return OrderCloseResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 订单号或订单 ID 均可作为查询键，归属与字段脱敏由服务端裁决。
  Future<OrderDetail> detail(String orderKey) async {
    final data = await _api.post(
      '/sales/app/order/detail',
      body: {'orderId': orderKey},
    );
    if (data is! Map) throw const FormatException('订单详情响应格式不正确');
    return OrderDetail.fromJson(Map<String, dynamic>.from(data));
  }
}

/// 识别 NEED_APPROVAL（HTTP 400 + code=NEED_APPROVAL，data 携带
/// approvalType/bizNo）。其余 400 业务错误（库存不足/客户归属/幂等
/// 拒绝等）返回 null，由调用方按普通失败处理。
ApprovalNeed? parseApprovalNeed(Object error) {
  if (error is DioException) {
    final body = error.response?.data;
    if (body is Map) {
      final code = body['code']?.toString() ?? '';
      if (code == 'NEED_APPROVAL') {
        final data = body['data'];
        return ApprovalNeed(
          message: body['message']?.toString() ?? '需要主管授权',
          approvalType: data is Map
              ? data['approvalType']?.toString() ?? ''
              : '',
          bizNo: data is Map ? data['bizNo']?.toString() ?? '' : '',
        );
      }
    }
  }
  return null;
}
