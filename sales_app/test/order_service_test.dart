import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/order_service.dart';

void main() {
  group('开单结果模型', () {
    test('完整字段解析', () {
      final r = OrderCreateResult.fromJson(createResultJson());
      expect(r.orderId, 'SO1');
      expect(r.orderNo, 'SO20261030099');
      expect(r.amount, 1465);
      expect(r.effect, isNull);
      expect(r.success, isTrue);
      expect(r.status, 'PENDING');
      expect(r.statusText, '待审核');
      expect(r.customerCode, 'C1');
      expect(r.customerName, '张记便利店');
      expect(r.warehouse, '华东中心仓');
      expect(r.deliveryType, 'DELIVERY');
    });

    test('金额脱敏为 null 时不当作 0', () {
      final r = OrderCreateResult.fromJson({
        ...createResultJson(),
        'amount': null,
      });
      expect(r.amount, isNull);
    });
  });

  group('NEED_APPROVAL 识别', () {
    test('HTTP 400 + code=NEED_APPROVAL 解析出授权信息', () {
      final error = _badResponse({
        'code': 'NEED_APPROVAL',
        'message': '成交价低于最低售价，需要主管授权',
        'data': {'approvalType': 'LOW_PRICE', 'bizNo': 'SO20261030088'},
      });
      final need = parseApprovalNeed(error);
      expect(need, isNotNull);
      expect(need!.message, contains('低于最低售价'));
      expect(need.approvalType, 'LOW_PRICE');
      expect(need.bizNo, 'SO20261030088');
    });

    test('普通 400 业务错误（库存不足等）返回 null', () {
      final error = _badResponse({
        'code': 'INSUFFICIENT_STOCK',
        'message': '库存不足',
      });
      expect(parseApprovalNeed(error), isNull);
    });

    test('网络异常/非 Dio 异常返回 null', () {
      final netError = DioException(
        requestOptions: RequestOptions(path: '/sales/app/order/create'),
        type: DioExceptionType.connectionTimeout,
      );
      expect(parseApprovalNeed(netError), isNull);
      expect(parseApprovalNeed(StateError('x')), isNull);
    });
  });

  group('开单服务', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('提交载荷完整并解析成功结果', () async {
      final adapter = _RecordingAdapter([createResultJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final result = await OrderService(ApiService.instance).create(
        clientRequestId: 'rid-1',
        customerCode: 'C1',
        deliveryType: 'DELIVERY',
        remark: '下午送',
        details: [
          {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
        ],
      );

      expect(result.orderNo, 'SO20261030099');
      expect(result.statusText, '待审核');
      expect(adapter.requests.single.path, '/sales/app/order/create');
      final body = adapter.requests.single.body;
      expect(body['clientRequestId'], 'rid-1');
      expect(body['customerCode'], 'C1');
      expect(body['deliveryType'], 'DELIVERY');
      expect(body['remark'], '下午送');
      expect(body['details'], [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);
      // 未传授权字段时绝不带上
      expect(body.containsKey('approverAccount'), isFalse);
      expect(body.containsKey('approverPassword'), isFalse);
    });

    test('授权账号密码仅当次传参（重放同键）', () async {
      final adapter = _RecordingAdapter([createResultJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await OrderService(ApiService.instance).create(
        clientRequestId: 'rid-1',
        customerCode: 'C1',
        deliveryType: 'SELF_PICKUP',
        details: [
          {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
        ],
        approverAccount: 'zg1',
        approverPassword: 'pwd123',
      );

      final body = adapter.requests.single.body;
      expect(body['approverAccount'], 'zg1');
      expect(body['approverPassword'], 'pwd123');
    });

    test('自提不带日期/空备注时省略可选字段', () async {
      final adapter = _RecordingAdapter([createResultJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await OrderService(ApiService.instance).create(
        clientRequestId: 'rid-1',
        customerCode: 'C1',
        deliveryType: 'SELF_PICKUP',
        details: [],
      );

      final body = adapter.requests.single.body;
      expect(body.containsKey('remark'), isFalse);
      expect(body.containsKey('expectedDeliveryDate'), isFalse);
    });

    test('非 Map 响应抛出格式异常', () async {
      final adapter = _RecordingAdapter(['bad']);
      ApiService.instance.dio.httpClientAdapter = adapter;
      expect(
        () => OrderService(ApiService.instance).create(
          clientRequestId: 'rid-1',
          customerCode: 'C1',
          deliveryType: 'DELIVERY',
          details: [],
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('改撤服务', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('改单结果模型解析', () {
      final r = OrderUpdateResult.fromJson(updateResultJson());
      expect(r.orderId, 'SO1');
      expect(r.orderNo, 'SO20261030012');
      expect(r.amount, 102);
      expect(r.success, isTrue);
      expect(r.status, 'PENDING');
      expect(r.statusText, '待审核');
      expect(r.effect, contains('库存'));
    });

    test('撤单结果模型解析', () {
      final r = OrderCloseResult.fromJson(closeResultJson());
      expect(r.orderId, 'SO1');
      expect(r.orderNo, 'SO20261030012');
      expect(r.status, 'CLOSED');
      expect(r.statusText, '已关闭');
      expect(r.success, isTrue);
      expect(r.effect, contains('释放'));
    });

    test('update 载荷完整（含原单键）并解析结果', () async {
      final adapter = _RecordingAdapter([updateResultJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final result = await OrderService(ApiService.instance).update(
        clientRequestId: 'rid-1',
        orderId: 'SO20261030012',
        customerCode: 'C1',
        deliveryType: 'SELF_PICKUP',
        remark: '改数量',
        details: [
          {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 3},
        ],
      );

      expect(result.orderNo, 'SO20261030012');
      expect(result.status, 'PENDING');
      expect(adapter.requests.single.path, '/sales/app/order/update');
      final body = adapter.requests.single.body;
      expect(body['clientRequestId'], 'rid-1');
      expect(body['orderId'], 'SO20261030012');
      expect(body['customerCode'], 'C1');
      expect(body['deliveryType'], 'SELF_PICKUP');
      expect(body['remark'], '改数量');
      expect(body['details'], [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 3},
      ]);
      // 未传授权字段时绝不带上
      expect(body.containsKey('approverAccount'), isFalse);
      expect(body.containsKey('approverPassword'), isFalse);
    });

    test('update 授权字段仅当次传参（重放同键）', () async {
      final adapter = _RecordingAdapter([updateResultJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await OrderService(ApiService.instance).update(
        clientRequestId: 'rid-1',
        orderId: 'SO20261030012',
        customerCode: 'C1',
        deliveryType: 'DELIVERY',
        details: [],
        approverAccount: 'zg1',
        approverPassword: 'pwd123',
      );

      final body = adapter.requests.single.body;
      expect(body['approverAccount'], 'zg1');
      expect(body['approverPassword'], 'pwd123');
    });

    test('close 载荷（幂等键 + 原单键）并解析结果', () async {
      final adapter = _RecordingAdapter([closeResultJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      final result = await OrderService(ApiService.instance).close(
        clientRequestId: 'rid-2',
        orderId: 'SO20261030012',
      );

      expect(result.status, 'CLOSED');
      expect(result.success, isTrue);
      expect(adapter.requests.single.path, '/sales/app/order/close');
      expect(adapter.requests.single.body, {
        'clientRequestId': 'rid-2',
        'orderId': 'SO20261030012',
      });
    });

    test('update/close 非 Map 响应抛出格式异常', () async {
      final adapter = _RecordingAdapter(['bad', 'bad']);
      ApiService.instance.dio.httpClientAdapter = adapter;
      expect(
        () => OrderService(ApiService.instance).update(
          clientRequestId: 'rid-1',
          orderId: 'SO1',
          customerCode: 'C1',
          deliveryType: 'DELIVERY',
          details: [],
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => OrderService(ApiService.instance).close(
          clientRequestId: 'rid-1',
          orderId: 'SO1',
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

Map<String, dynamic> updateResultJson() => {
  'orderId': 'SO1',
  'orderNo': 'SO20261030012',
  'amount': '102',
  'effect': '已保存并按新数量占用库存',
  'success': true,
  'status': 'PENDING',
  'statusText': '待审核',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'warehouse': '华东中心仓',
  'deliveryType': 'SELF_PICKUP',
};

Map<String, dynamic> closeResultJson() => {
  'orderId': 'SO1',
  'orderNo': 'SO20261030012',
  'status': 'CLOSED',
  'effect': '订单已关闭，未出库部分的库存占用已释放',
  'success': true,
  'statusText': '已关闭',
};

Map<String, dynamic> createResultJson() => {
  'orderId': 'SO1',
  'orderNo': 'SO20261030099',
  'amount': '1465',
  'effect': null,
  'success': true,
  'status': 'PENDING',
  'statusText': '待审核',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'warehouse': '华东中心仓',
  'deliveryType': 'DELIVERY',
};

DioException _badResponse(Map<String, dynamic> body) {
  final ro = RequestOptions(path: '/sales/app/order/create');
  return DioException(
    requestOptions: ro,
    type: DioExceptionType.badResponse,
    response: Response(requestOptions: ro, statusCode: 400, data: body),
  );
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
