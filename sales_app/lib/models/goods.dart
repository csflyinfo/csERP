/// 选品模型（POST /sales/app/goods/page · /goods/filters · /goods/recent-prices）。
///
/// 价格/库存按字段权限脱敏为 null：界面一律显示「—」，绝不能当 0；
/// `price=null` 表示该销售单位当前不可下单（服务端权威校验）。
library;

class GoodsUnit {
  final int unitLevel;
  final String unitName;
  final double? convertQty;
  final String? barcode;
  final double? minOrderQty;
  final double? minPrice;
  final double? standardPrice;
  final double? customerPrice;
  final double? priceGroupPrice;
  final String? priceGroupCode;
  final double? price;
  final String? priceSource;
  final String? priceSourceText;
  final double? availableQty;

  const GoodsUnit({
    this.unitLevel = 1,
    this.unitName = '',
    this.convertQty,
    this.barcode,
    this.minOrderQty,
    this.minPrice,
    this.standardPrice,
    this.customerPrice,
    this.priceGroupPrice,
    this.priceGroupCode,
    this.price,
    this.priceSource,
    this.priceSourceText,
    this.availableQty,
  });

  factory GoodsUnit.fromJson(Map<String, dynamic> j) => GoodsUnit(
    unitLevel: GoodsPageData._int(j['unitLevel']),
    unitName: GoodsPageData._text(j['unitName']),
    convertQty: GoodsPageData._number(j['convertQty']),
    barcode: GoodsPageData._nullableText(j['barcode']),
    minOrderQty: GoodsPageData._number(j['minOrderQty']),
    minPrice: GoodsPageData._number(j['minPrice']),
    standardPrice: GoodsPageData._number(j['standardPrice']),
    customerPrice: GoodsPageData._number(j['customerPrice']),
    priceGroupPrice: GoodsPageData._number(j['priceGroupPrice']),
    priceGroupCode: GoodsPageData._nullableText(j['priceGroupCode']),
    price: GoodsPageData._number(j['price']),
    priceSource: GoodsPageData._nullableText(j['priceSource']),
    priceSourceText: GoodsPageData._nullableText(j['priceSourceText']),
    availableQty: GoodsPageData._number(j['availableQty']),
  );

  /// 有权威定价才可下单；脱敏（null）绝不下单。
  bool get canOrder => price != null;
}

class GoodsItem {
  final String goodsId;
  final String goodsCode;
  final String goodsName;
  final String? spec;
  final String? categoryName;
  final String? brandName;
  final String? baseUnit;
  final String? barcode;
  final double? taxRate;
  final double? baseAvailableQty;
  final String? lastOrderedAt;
  final bool hasSold;
  final bool hasReturned;
  final List<GoodsUnit> units;

  const GoodsItem({
    required this.goodsId,
    required this.goodsCode,
    required this.goodsName,
    this.spec,
    this.categoryName,
    this.brandName,
    this.baseUnit,
    this.barcode,
    this.taxRate,
    this.baseAvailableQty,
    this.lastOrderedAt,
    this.hasSold = false,
    this.hasReturned = false,
    this.units = const [],
  });

  factory GoodsItem.fromJson(Map<String, dynamic> j) => GoodsItem(
    goodsId: GoodsPageData._text(j['goodsId']),
    goodsCode: GoodsPageData._text(j['goodsCode']),
    goodsName: GoodsPageData._text(j['goodsName']),
    spec: GoodsPageData._nullableText(j['spec']),
    categoryName: GoodsPageData._nullableText(j['categoryName']),
    brandName: GoodsPageData._nullableText(j['brandName']),
    baseUnit: GoodsPageData._nullableText(j['baseUnit']),
    barcode: GoodsPageData._nullableText(j['barcode']),
    taxRate: GoodsPageData._number(j['taxRate']),
    baseAvailableQty: GoodsPageData._number(j['baseAvailableQty']),
    lastOrderedAt: GoodsPageData._nullableText(j['lastOrderedAt']),
    hasSold: j['hasSold'] == true || j['hasSold'] == 1,
    hasReturned: j['hasReturned'] == true || j['hasReturned'] == 1,
    units: _units(j['units']),
  );

  static List<GoodsUnit> _units(Object? raw) {
    if (raw is! List) return const <GoodsUnit>[];
    return raw
        .whereType<Map>()
        .map((row) => GoodsUnit.fromJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  /// 默认销售单位（units 首位）。
  GoodsUnit get mainUnit => units.isEmpty ? const GoodsUnit() : units.first;

  bool get multiUnit => units.length > 1;

  GoodsUnit? unitOf(int unitLevel) {
    for (final u in units) {
      if (u.unitLevel == unitLevel) return u;
    }
    return null;
  }
}

class GoodsPageData {
  final List<GoodsItem> records;
  final int pageNo;
  final int pageSize;
  final int total;

  const GoodsPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
  });

  factory GoodsPageData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    return GoodsPageData(
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => GoodsItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const <GoodsItem>[],
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
    );
  }

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static String _text(Object? value) => value?.toString() ?? '';

  static String? _nullableText(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }
}

/// 商品分类树节点。父节点筛选由前端展开为自身及全部后代的真实名称集合。
class GoodsCategoryNode {
  final String categoryName;
  final List<GoodsCategoryNode> children;

  const GoodsCategoryNode({
    required this.categoryName,
    this.children = const [],
  });

  factory GoodsCategoryNode.fromJson(Map<String, dynamic> j) {
    final raw = j['children'];
    return GoodsCategoryNode(
      categoryName: GoodsPageData._text(j['categoryName']),
      children: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => GoodsCategoryNode.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .where((node) => node.categoryName.isNotEmpty)
                .toList(growable: false)
          : const [],
    );
  }

  List<String> get descendantNames => [
    categoryName,
    for (final child in children) ...child.descendantNames,
  ];
}

/// 分类/品牌筛选项。保留平铺 categories 兼容旧服务端，优先使用真实分类树。
class GoodsFiltersData {
  final List<String> categories;
  final List<String> brands;
  final List<GoodsCategoryNode> categoryTree;

  const GoodsFiltersData({
    this.categories = const [],
    this.brands = const [],
    this.categoryTree = const [],
  });

  factory GoodsFiltersData.fromJson(Map<String, dynamic> j) {
    final rawTree = j['categoryTree'];
    return GoodsFiltersData(
      categories: _strList(j['categories']),
      brands: _strList(j['brands']),
      categoryTree: rawTree is List
          ? rawTree
                .whereType<Map>()
                .map(
                  (row) => GoodsCategoryNode.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .where((node) => node.categoryName.isNotEmpty)
                .toList(growable: false)
          : const [],
    );
  }

  static List<String> _strList(Object? raw) {
    if (raw is! List) return const [];
    return raw.whereType<String>().toList(growable: false);
  }
}

/// 最近成交价（仅展示参考，不参与本次下单定价）。
class RecentPrice {
  final double? price;
  final String unitName;
  final String orderNo;
  final String billDate;
  final String createdAt;

  const RecentPrice({
    this.price,
    this.unitName = '',
    this.orderNo = '',
    this.billDate = '',
    this.createdAt = '',
  });

  factory RecentPrice.fromJson(Map<String, dynamic> j) => RecentPrice(
    price: GoodsPageData._number(j['price']),
    unitName: GoodsPageData._text(j['unitName']),
    orderNo: GoodsPageData._text(j['orderNo']),
    billDate: GoodsPageData._text(j['billDate']),
    createdAt: GoodsPageData._text(j['createdAt']),
  );
}
