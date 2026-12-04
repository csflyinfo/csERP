import '../models/goods.dart';
import 'api_service.dart';

/// 选品数据：商品分页、分类/品牌筛选项、最近成交价。
/// 搜索/筛选/分页/常购全部由服务端执行；价格与库存按字段权限
/// 脱敏为 null（UI 显示 —，绝不能当 0；price=null 不可下单）。
class GoodsService {
  final ApiService _api;

  GoodsService(this._api);

  static final GoodsService instance = GoodsService(ApiService.instance);

  Future<GoodsPageData> page({
    required int pageNo,
    int pageSize = 20,
    required String customerCode,
    String? keyword,
    String? categoryName,
    List<String>? categoryNames,
    String? brandName,
    List<String>? brandNames,
    bool favoriteOnly = false,
    bool? inStock,
  }) async {
    final data = await _api.post(
      '/sales/app/goods/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {
          'customerCode': customerCode,
          if (keyword != null && keyword.isNotEmpty) 'keyword': keyword,
          if (categoryName != null && categoryName.isNotEmpty)
            'categoryName': categoryName,
          if (categoryNames != null && categoryNames.isNotEmpty)
            'categoryNames': List<String>.unmodifiable(categoryNames),
          if (brandName != null && brandName.isNotEmpty) 'brandName': brandName,
          if (brandNames != null && brandNames.isNotEmpty)
            'brandNames': List<String>.unmodifiable(brandNames),
          if (favoriteOnly) 'favoriteOnly': true,
          if (inStock != null) 'inStock': inStock,
        },
      },
    );
    if (data is! Map) throw const FormatException('商品列表响应格式不正确');
    return GoodsPageData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 分类树/平铺分类及品牌筛选项，由服务端按商品准入返回。
  Future<GoodsFiltersData> filters(String customerCode) async {
    final data = await _api.post(
      '/sales/app/goods/filters',
      body: {'customerCode': customerCode},
    );
    if (data is! Map) throw const FormatException('商品筛选项响应格式不正确');
    return GoodsFiltersData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 本客户最近 5 次成交价：仅展示参考，不参与本次下单定价。
  Future<List<RecentPrice>> recentPrices({
    required String customerCode,
    required String goodsCode,
    int? unitLevel,
  }) async {
    final data = await _api.post(
      '/sales/app/goods/recent-prices',
      body: {
        'customerCode': customerCode,
        'goodsCode': goodsCode,
        if (unitLevel != null) 'unitLevel': unitLevel,
      },
    );
    if (data is! List) {
      throw const FormatException('最近成交价响应格式不正确');
    }
    return data
        .whereType<Map>()
        .map((row) => RecentPrice.fromJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }
}
