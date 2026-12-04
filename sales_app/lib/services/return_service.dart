import '../models/goods.dart';
import '../models/return.dart';
import 'api_service.dart';

/// 退货切片服务：只调用真实服务端，超退/超期/价格/审批均由服务端裁决。
///
/// 幂等：create 带稳定 clientRequestId，同键同载荷重放返回首次结果；
/// 成功才清同键草稿，失败固定同键重试不会双单。
class ReturnService {
  final ApiService _api;

  ReturnService(this._api);

  static final ReturnService instance = ReturnService(ApiService.instance);

  /// 可退发货单分页（屏22）。customerCode 可空：未选客户时服务端返回
  /// 当前业务员可见范围。
  Future<ReturnOutboundPageData> outboundPage({
    required int pageNo,
    int pageSize = 20,
    String? customerCode,
  }) async {
    final data = await _api.post(
      '/sales/app/return/outbound/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        if (customerCode != null && customerCode.isNotEmpty)
          'customerCode': customerCode,
      },
    );
    if (data is! Map) throw const FormatException('可退发货单响应格式不正确');
    return ReturnOutboundPageData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 发货单可退明细（屏23 来源）。
  Future<ReturnOutboundDetail> outboundDetail(String outboundNo) async {
    final data = await _api.post(
      '/sales/app/return/outbound/detail',
      body: {'outboundNo': outboundNo},
    );
    if (data is! Map) throw const FormatException('可退明细响应格式不正确');
    return ReturnOutboundDetail.fromJson(Map<String, dynamic>.from(data));
  }

  /// 按品退货商品分页（屏37）。
  Future<ReturnGoodsPageData> goodsPage({
    required int pageNo,
    int pageSize = 20,
    required String customerCode,
    String? keyword,
    String? categoryCode,
    List<String>? categoryNames,
    String? brand,
    List<String>? brandNames,
    bool? inStock, // true=有库存 / false=无库存 / null=全部
  }) async {
    final data = await _api.post(
      '/sales/app/return/goods/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {
          'customerCode': customerCode,
          if (keyword != null && keyword.isNotEmpty) 'keyword': keyword,
          if (categoryCode != null && categoryCode.isNotEmpty)
            'categoryCode': categoryCode,
          if (categoryNames != null && categoryNames.isNotEmpty)
            'categoryNames': List<String>.unmodifiable(categoryNames),
          if (brand != null && brand.isNotEmpty) 'brand': brand,
          if (brandNames != null && brandNames.isNotEmpty)
            'brandNames': List<String>.unmodifiable(brandNames),
          if (inStock != null) 'inStock': inStock,
        },
      },
    );
    if (data is! Map) throw const FormatException('退货商品响应格式不正确');
    return ReturnGoodsPageData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 按品退货完整分类树和品牌，不从当前分页记录拼凑筛选项。
  Future<GoodsFiltersData> goodsFilters(String customerCode) async {
    final data = await _api.post(
      '/sales/app/return/goods/filters',
      body: {'customerCode': customerCode},
    );
    if (data is! Map) throw const FormatException('退货商品筛选项响应格式不正确');
    return GoodsFiltersData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 提交退货申请（BY_BILL / BY_GOODS），返回完整 detail。
  Future<ReturnDetail> create({
    required String clientRequestId,
    required String returnMode, // BY_BILL / BY_GOODS
    required String customerCode,
    String? sourceOutboundNo,
    String? returnReason,
    String? remark,
    required List<Map<String, dynamic>> items,
  }) async {
    final data = await _api.post(
      '/sales/app/return/create',
      body: {
        'clientRequestId': clientRequestId,
        'returnMode': returnMode,
        'customerCode': customerCode,
        if (sourceOutboundNo != null && sourceOutboundNo.isNotEmpty)
          'sourceOutboundNo': sourceOutboundNo,
        if (returnReason != null && returnReason.isNotEmpty)
          'returnReason': returnReason,
        if (remark != null && remark.isNotEmpty) 'remark': remark,
        'items': items,
      },
    );
    if (data is! Map) throw const FormatException('退货提交响应格式不正确');
    return ReturnDetail.fromJson(Map<String, dynamic>.from(data));
  }

  /// 退货申请列表（进度页分页）；statusCounts 缺省时为空 Map。
  Future<ReturnPageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
    String returnMode = '',
    String customerCode = '',
  }) async {
    final data = await _api.post(
      '/sales/app/return/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {
          if (status.isNotEmpty) 'status': status,
          if (returnMode.isNotEmpty) 'returnMode': returnMode,
          if (customerCode.isNotEmpty) 'customerCode': customerCode,
        },
      },
    );
    if (data is! Map) throw const FormatException('退货列表响应格式不正确');
    return ReturnPageData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 退货进度与我的退货共用服务端 /return/page，保证筛选和计数口径一致。
  Future<ReturnPageData> records({
    required int pageNo,
    int pageSize = 20,
    String status = '',
    String returnMode = '',
    String customerCode = '',
  }) => page(
    pageNo: pageNo,
    pageSize: pageSize,
    status: status,
    returnMode: returnMode,
    customerCode: customerCode,
  );

  /// 退货详情（屏24）。归属与字段脱敏由服务端裁决。
  Future<ReturnDetail> detail(String applyNo) async {
    final data = await _api.post(
      '/sales/app/return/detail',
      body: {'applyNo': applyNo},
    );
    if (data is! Map) throw const FormatException('退货详情响应格式不正确');
    return ReturnDetail.fromJson(Map<String, dynamic>.from(data));
  }

  /// 撤回退货申请：仅 PENDING 可撤回，返回撤回后的真实 detail。
  Future<ReturnDetail> cancel(String applyNo) async {
    final data = await _api.post(
      '/sales/app/return/cancel',
      body: {'applyNo': applyNo},
    );
    if (data is! Map) throw const FormatException('撤回响应格式不正确');
    return ReturnDetail.fromJson(Map<String, dynamic>.from(data));
  }
}
