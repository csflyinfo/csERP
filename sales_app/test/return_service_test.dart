import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/return_service.dart';

Map<String, dynamic> detailJson() => {
  'applyNo': 'RT20261101001',
  'returnMode': 'BY_BILL',
  'status': 'PENDING',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'amount': '72',
  'items': [
    {
      'sourceDetailId': 'OD1',
      'goodsCode': 'G1',
      'unitName': '箱',
      'qty': '2',
      'price': '36',
    },
  ],
  'timeline': [],
  'allowedActions': [
    {'code': 'CANCEL', 'enabled': true, 'reason': ''},
  ],
};

void main() {
  late HttpClientAdapter originalAdapter;
  late _RecordingAdapter adapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    adapter = _RecordingAdapter([]);
    ApiService.instance.dio.httpClientAdapter = adapter;
  });

  tearDown(() {
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
  });

  ReturnService newService() => ReturnService(ApiService.instance);

  group('可退发货单', () {
    test('outboundPage：分页参数 + customerCode', () async {
      adapter.responses.add({
        'records': [
          {
            'outboundNo': 'SO1',
            'billDate': '2026-10-30',
            'customerCode': 'C1',
            'customerName': '张记便利店',
            'warehouse': '华东中心仓',
            'totalAmount': '360',
            'goodsSummary': '农夫山泉 等 2 项',
            'itemCount': '2',
            'canReturn': true,
            'sourceAgeDays': '3',
          },
        ],
        'pageNo': 1,
        'pageSize': 20,
        'total': 1,
      });
      final result = await newService().outboundPage(
        pageNo: 1,
        pageSize: 20,
        customerCode: 'C1',
      );
      final req = adapter.requests.single;
      expect(req.path, '/sales/app/return/outbound/page');
      expect(req.body, {'pageNo': 1, 'pageSize': 20, 'customerCode': 'C1'});
      expect(result.records.single.canReturn, isTrue);
      expect(result.records.single.badgeText, '可退 2 项');
    });

    test('outboundPage：customerCode 为空时不发送该字段', () async {
      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
      });
      await newService().outboundPage(pageNo: 1);
      expect(adapter.requests.single.body.containsKey('customerCode'), isFalse);
    });

    test('outboundDetail：请求体与解析', () async {
      adapter.responses.add({
        'outboundNo': 'SO1',
        'billDate': '2026-10-30',
        'customerCode': 'C1',
        'customerName': '张记便利店',
        'warehouse': '华东中心仓',
        'totalAmount': '360',
        'sourceAgeDays': '3',
        'items': [
          {
            'sourceDetailId': 'OD1',
            'goodsCode': 'G1',
            'goodsName': '农夫山泉',
            'unitName': '箱',
            'returnableQty': '2',
            'price': '36',
          },
        ],
      });
      final detail = await newService().outboundDetail('SO1');
      expect(adapter.requests.single.path, '/sales/app/return/outbound/detail');
      expect(adapter.requests.single.body, {'outboundNo': 'SO1'});
      expect(detail.outboundNo, 'SO1');
      expect(detail.returnableCount, 1);
      expect(detail.items.single.returnableQty, 2.0);
    });
  });

  group('按品退货商品', () {
    test('goodsPage：inStock 以 Boolean 发送，null 省略', () async {
      adapter.responses.add({
        'records': [
          {
            'goodsCode': 'G1',
            'goodsName': '农夫山泉',
            'units': [
              {
                'unitLevel': '1',
                'unitName': '箱',
                'convertQty': '24',
                'price': '36',
              },
            ],
          },
        ],
        'pageNo': 1,
        'pageSize': 20,
        'total': 1,
      });
      final result = await newService().goodsPage(
        pageNo: 1,
        customerCode: 'C1',
        keyword: '农夫',
        categoryCode: 'CAT1',
        brand: '农夫山泉',
        inStock: true,
      );
      final req = adapter.requests.single;
      expect(req.path, '/sales/app/return/goods/page');
      expect(req.body, {
        'pageNo': 1,
        'pageSize': 20,
        'filters': {
          'customerCode': 'C1',
          'keyword': '农夫',
          'categoryCode': 'CAT1',
          'brand': '农夫山泉',
          'inStock': true,
        },
      });
      expect(result.records.single.mainUnit.unitName, '箱');
    });

    test('goodsPage：父分类和多品牌数组；filters 返回完整分类树', () async {
      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
      });
      await newService().goodsPage(
        pageNo: 1,
        customerCode: 'C1',
        categoryNames: const ['饮料', '包装水'],
        brandNames: const ['农夫山泉', '可口可乐'],
      );
      expect(adapter.requests.single.body['filters'], {
        'customerCode': 'C1',
        'categoryNames': ['饮料', '包装水'],
        'brandNames': ['农夫山泉', '可口可乐'],
      });

      adapter.responses.add({
        'categories': ['饮料', '包装水'],
        'brands': ['农夫山泉'],
        'categoryTree': [
          {
            'categoryName': '饮料',
            'children': [
              {'categoryName': '包装水'},
            ],
          },
        ],
      });
      final filters = await newService().goodsFilters('C1');
      expect(adapter.requests.last.path, '/sales/app/return/goods/filters');
      expect(adapter.requests.last.body, {'customerCode': 'C1'});
      expect(filters.categoryTree.single.descendantNames, ['饮料', '包装水']);
    });

    test('goodsPage：inStock=false 与省略都走真实请求', () async {
      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
      });
      await newService().goodsPage(
        pageNo: 1,
        customerCode: 'C1',
        inStock: false,
      );
      expect(adapter.requests.single.body['filters'], {
        'customerCode': 'C1',
        'inStock': false,
      });

      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
      });
      await newService().goodsPage(pageNo: 1, customerCode: 'C1');
      expect(adapter.requests.last.body['filters'], {'customerCode': 'C1'});
    });
  });

  group('提交退货', () {
    test('BY_BILL：幂等键/来源单/原因/明细载荷', () async {
      adapter.responses.add(detailJson());
      final result = await newService().create(
        clientRequestId: 'rid-1',
        returnMode: 'BY_BILL',
        customerCode: 'C1',
        sourceOutboundNo: 'SO1',
        returnReason: '临期',
        remark: '尽快处理',
        items: [
          {
            'sourceDetailId': 'OD1',
            'goodsCode': 'G1',
            'unitLevel': 1,
            'qty': 2,
          },
        ],
      );
      final req = adapter.requests.single;
      expect(req.path, '/sales/app/return/create');
      expect(req.body['clientRequestId'], 'rid-1');
      expect(req.body['returnMode'], 'BY_BILL');
      expect(req.body['sourceOutboundNo'], 'SO1');
      expect(req.body['returnReason'], '临期');
      expect(req.body['remark'], '尽快处理');
      expect(req.body['items'], [
        {'sourceDetailId': 'OD1', 'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);
      expect(result.applyNo, 'RT20261101001');
    });

    test('BY_GOODS：改价与行原因随行进入载荷，缺省字段不发送', () async {
      adapter.responses.add(detailJson());
      await newService().create(
        clientRequestId: 'rid-2',
        returnMode: 'BY_GOODS',
        customerCode: 'C1',
        returnReason: '质量问题',
        items: [
          {
            'goodsCode': 'G1',
            'unitLevel': 2,
            'qty': 3,
            'price': '12.50',
            'priceAdjustReason': '临期降价',
            'lineReason': '破损',
          },
          {'goodsCode': 'G2', 'unitLevel': 1, 'qty': 1},
        ],
      );
      final req = adapter.requests.single;
      expect(req.body.containsKey('sourceOutboundNo'), isFalse);
      expect(req.body.containsKey('remark'), isFalse);
      expect(req.body['items'], [
        {
          'goodsCode': 'G1',
          'unitLevel': 2,
          'qty': 3,
          'price': '12.50',
          'priceAdjustReason': '临期降价',
          'lineReason': '破损',
        },
        {'goodsCode': 'G2', 'unitLevel': 1, 'qty': 1},
      ]);
    });
  });

  group('列表/详情/撤回', () {
    test('page：filters{status,returnMode,customerCode} 组合', () async {
      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
        'statusCounts': {'PENDING': 0},
      });
      await newService().page(
        pageNo: 1,
        status: 'PENDING',
        returnMode: 'BY_BILL',
        customerCode: 'C1',
      );
      final req = adapter.requests.single;
      expect(req.path, '/sales/app/return/page');
      expect(req.body['filters'], {
        'status': 'PENDING',
        'returnMode': 'BY_BILL',
        'customerCode': 'C1',
      });
    });

    test('page：空筛选时 filters 为空对象', () async {
      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
      });
      await newService().page(pageNo: 1);
      expect(adapter.requests.single.body['filters'], isEmpty);
    });

    test('records：进度复用 page 端点并解析 summary 状态计数', () async {
      adapter.responses.add({
        'records': [],
        'pageNo': 1,
        'pageSize': 20,
        'total': 0,
        'summary': {
          'statusCounts': {'PENDING': 3, 'APPROVED': 1},
          'all': 4,
        },
      });
      final result = await newService().records(
        pageNo: 1,
        status: 'PENDING',
        returnMode: 'BY_GOODS',
      );
      final req = adapter.requests.single;
      expect(req.path, '/sales/app/return/page');
      expect(req.body['filters'], {
        'status': 'PENDING',
        'returnMode': 'BY_GOODS',
      });
      expect(result.statusCounts['PENDING'], 3);
    });

    test('detail：请求体与完整解析', () async {
      adapter.responses.add(detailJson());
      final result = await newService().detail('RT1');
      expect(adapter.requests.single.path, '/sales/app/return/detail');
      expect(adapter.requests.single.body, {'applyNo': 'RT1'});
      expect(result.statusText, '待审核');
      expect(result.action('CANCEL')!.enabled, isTrue);
    });

    test('cancel：请求体与撤回后状态', () async {
      adapter.responses.add({...detailJson(), 'status': 'CANCELLED'});
      final result = await newService().cancel('RT1');
      expect(adapter.requests.single.path, '/sales/app/return/cancel');
      expect(adapter.requests.single.body, {'applyNo': 'RT1'});
      expect(result.cancelled, isTrue);
    });
  });

  group('格式异常', () {
    test('非 Map data 抛 FormatException', () async {
      adapter.responses.add('not-a-map');
      expect(
        () => newService().outboundDetail('SO1'),
        throwsA(isA<FormatException>()),
      );
      await Future<void>.delayed(Duration.zero);
    });

    test('DioException 透传（页面用 friendlyError 展示）', () async {
      adapter.responses.add(
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/return/detail'),
          type: DioExceptionType.unknown,
          message: '网络错误',
        ),
      );
      expect(() => newService().detail('RT1'), throwsA(isA<DioException>()));
      await Future<void>.delayed(Duration.zero);
    });
  });
}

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
