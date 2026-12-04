import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/goods.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/goods_service.dart';

void main() {
  group('选品模型', () {
    test('完整字段与多销售单位正确解析', () {
      final page = GoodsPageData.fromJson(goodsPageJson());
      final g = page.records.single;
      expect(g.goodsId, 'G1');
      expect(g.goodsCode, 'G1');
      expect(g.goodsName, '农夫山泉 550ml*24');
      expect(g.spec, '550ml*24');
      expect(g.categoryName, '饮料');
      expect(g.brandName, '农夫山泉');
      expect(g.baseUnit, '瓶');
      expect(g.taxRate, 13);
      expect(g.baseAvailableQty, 1488);
      expect(g.lastOrderedAt, '2026-10-30T09:20:00');
      expect(g.hasSold, isTrue);
      expect(g.hasReturned, isTrue);
      expect(g.multiUnit, isTrue);
      expect(g.units, hasLength(2));
      final box = g.mainUnit;
      expect(box.unitLevel, 1);
      expect(box.unitName, '箱');
      expect(box.convertQty, 24);
      expect(box.barcode, '69001');
      expect(box.minPrice, 40);
      expect(box.price, 36);
      expect(box.priceSourceText, '客户价');
      expect(box.availableQty, 62);
      expect(box.canOrder, isTrue);
      expect(g.unitOf(2)?.unitName, '瓶');
      expect(g.unitOf(9), isNull);
    });

    test('价格/库存脱敏为 null：不可下单，绝不当作 0', () {
      final page = GoodsPageData.fromJson(goodsPageJson(masked: true));
      final g = page.records.single;
      expect(g.mainUnit.price, isNull);
      expect(g.mainUnit.availableQty, isNull);
      expect(g.mainUnit.canOrder, isFalse);
      expect(g.baseAvailableQty, isNull);
    });

    test('分页元数据与筛选项/最近价解析', () {
      final page = GoodsPageData.fromJson(goodsPageJson(pageNo: 3, total: 51));
      expect(page.pageNo, 3);
      expect(page.pageSize, 20);
      expect(page.total, 51);

      final filters = GoodsFiltersData.fromJson(const {
        'categories': ['饮料', '包装水', '方便食品'],
        'brands': ['农夫山泉'],
        'categoryTree': [
          {
            'categoryName': '饮料',
            'children': [
              {'categoryName': '包装水'},
              {'categoryName': '茶饮果汁'},
            ],
          },
        ],
      });
      expect(filters.categories, ['饮料', '包装水', '方便食品']);
      expect(filters.brands, ['农夫山泉']);
      expect(filters.categoryTree.single.children, hasLength(2));
      expect(filters.categoryTree.single.descendantNames, [
        '饮料',
        '包装水',
        '茶饮果汁',
      ]);

      final prices = [
        RecentPrice.fromJson({
          'price': '36',
          'unitName': '箱',
          'orderNo': 'SO20261030012',
          'billDate': '2026-10-30',
          'createdAt': '2026-10-30T09:20:00',
        }),
        RecentPrice.fromJson(const {
          'price': null,
          'unitName': '箱',
          'orderNo': 'SO20261025001',
          'billDate': '2026-10-25',
        }),
      ];
      expect(prices[0].price, 36);
      expect(prices[0].orderNo, 'SO20261030012');
      expect(prices[0].billDate, '2026-10-30');
      expect(prices[1].price, isNull);
    });
  });

  group('选品服务', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('分页请求携带全部筛选条件并解析', () async {
      final adapter = _RecordingAdapter([goodsPageJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final page = await GoodsService(ApiService.instance).page(
        pageNo: 2,
        pageSize: 20,
        customerCode: 'C1',
        keyword: '农夫',
        categoryName: '饮料',
        brandName: '农夫山泉',
        favoriteOnly: true,
        inStock: false,
      );

      expect(page.records.single.goodsCode, 'G1');
      expect(adapter.requests.single.path, '/sales/app/goods/page');
      final filters = adapter.requests.single.body['filters'] as Map;
      expect(filters['customerCode'], 'C1');
      expect(filters['keyword'], '农夫');
      expect(filters['categoryName'], '饮料');
      expect(filters['brandName'], '农夫山泉');
      expect(filters['favoriteOnly'], true);
      expect(filters['inStock'], isFalse);
    });

    test('父分类筛选发送自身及后代 categoryNames 列表', () async {
      final adapter = _RecordingAdapter([goodsPageJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await GoodsService(ApiService.instance).page(
        pageNo: 1,
        customerCode: 'C1',
        categoryNames: const ['饮料', '包装水', '茶饮果汁'],
      );

      final filters = adapter.requests.single.body['filters'] as Map;
      expect(filters['categoryNames'], ['饮料', '包装水', '茶饮果汁']);
      expect(filters.containsKey('categoryName'), isFalse);
    });

    test('多品牌筛选发送 brandNames 列表', () async {
      final adapter = _RecordingAdapter([goodsPageJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await GoodsService(
        ApiService.instance,
      ).page(pageNo: 1, customerCode: 'C1', brandNames: const ['农夫山泉', '可口可乐']);

      final filters = adapter.requests.single.body['filters'] as Map;
      expect(filters['brandNames'], ['农夫山泉', '可口可乐']);
      expect(filters.containsKey('brandName'), isFalse);
    });

    test('空筛选条件不发送空串字段', () async {
      final adapter = _RecordingAdapter([goodsPageJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await GoodsService(
        ApiService.instance,
      ).page(pageNo: 1, customerCode: 'C1');

      final filters = adapter.requests.single.body['filters'] as Map;
      expect(filters.containsKey('keyword'), isFalse);
      expect(filters.containsKey('categoryName'), isFalse);
      expect(filters.containsKey('favoriteOnly'), isFalse);
      expect(filters.containsKey('inStock'), isFalse);
    });

    test('筛选项接口原样提交 customerCode', () async {
      final adapter = _RecordingAdapter([
        {
          'categories': ['饮料'],
          'brands': ['农夫山泉'],
        },
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final filters = await GoodsService(ApiService.instance).filters('C1');
      expect(filters.categories, ['饮料']);
      expect(filters.brands, ['农夫山泉']);
      expect(adapter.requests.single.path, '/sales/app/goods/filters');
      expect(adapter.requests.single.body, {'customerCode': 'C1'});
    });

    test('最近成交价携带单位并解析列表', () async {
      final adapter = _RecordingAdapter([
        [
          {
            'price': '36',
            'unitName': '箱',
            'orderNo': 'SO20261030012',
            'billDate': '2026-10-30',
            'createdAt': '2026-10-30T09:20:00',
          },
        ],
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final prices = await GoodsService(
        ApiService.instance,
      ).recentPrices(customerCode: 'C1', goodsCode: 'G1', unitLevel: 2);
      expect(prices, hasLength(1));
      expect(prices.single.price, 36);
      expect(adapter.requests.single.path, '/sales/app/goods/recent-prices');
      expect(adapter.requests.single.body, {
        'customerCode': 'C1',
        'goodsCode': 'G1',
        'unitLevel': 2,
      });
    });

    test('非 Map/List 响应抛出格式异常', () async {
      final adapter = _RecordingAdapter(['bad']);
      ApiService.instance.dio.httpClientAdapter = adapter;
      // 等待首个请求完全结束再换 adapter，避免在途请求撞到新 adapter。
      await expectLater(
        GoodsService(ApiService.instance).page(pageNo: 1, customerCode: 'C1'),
        throwsA(isA<FormatException>()),
      );

      final adapter2 = _RecordingAdapter(['bad']);
      ApiService.instance.dio.httpClientAdapter = adapter2;
      await expectLater(
        GoodsService(ApiService.instance).filters('C1'),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

Map<String, dynamic> goodsPageJson({
  bool masked = false,
  int pageNo = 1,
  int total = 1,
}) => {
  'records': [
    {
      'goodsId': 'G1',
      'goodsCode': 'G1',
      'goodsName': '农夫山泉 550ml*24',
      'spec': '550ml*24',
      'categoryName': '饮料',
      'brandName': '农夫山泉',
      'baseUnit': '瓶',
      'barcode': '69001',
      'taxRate': '13',
      'baseAvailableQty': masked ? null : '1488',
      'lastOrderedAt': '2026-10-30T09:20:00',
      'hasSold': true,
      'hasReturned': true,
      'units': [
        {
          'unitLevel': 1,
          'unitName': '箱',
          'convertQty': '24',
          'barcode': '69001',
          'minPrice': masked ? null : '40',
          'standardPrice': '38',
          'customerPrice': masked ? null : '36',
          'priceGroupPrice': null,
          'priceGroupCode': null,
          'price': masked ? null : '36',
          'priceSource': 'CUSTOMER',
          'priceSourceText': '客户价',
          'availableQty': masked ? null : '62',
        },
        {
          'unitLevel': 2,
          'unitName': '瓶',
          'convertQty': '1',
          'barcode': '6900101',
          'minPrice': '1.5',
          'standardPrice': '2',
          'customerPrice': '1.5',
          'price': '1.5',
          'priceSource': 'CUSTOMER',
          'priceSourceText': '客户价',
          'availableQty': '1488',
        },
      ],
    },
  ],
  'pageNo': pageNo,
  'pageSize': 20,
  'total': total,
};

class _RecordedRequest {
  final String path;
  final Map<String, dynamic> body;

  const _RecordedRequest(this.path, this.body);
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.responses);

  final List<Object> responses;
  final List<_RecordedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (responses.isEmpty) throw StateError('没有预置响应');
    final data = options.data;
    requests.add(
      _RecordedRequest(
        options.path,
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
      ),
    );
    final next = responses.removeAt(0);
    if (next is Exception) throw next;
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'message': 'success', 'data': next}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
