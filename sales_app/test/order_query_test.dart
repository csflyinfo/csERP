import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/order_draft_store.dart';
import 'package:sales_app/services/order_service.dart';
import 'package:sales_app/state/order_session.dart';
import 'package:sales_app/utils/date_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('订单查询模型', () {
    test('分页、状态计数、金额脱敏与配送文案正确解析', () {
      final page = OrderPageData.fromJson(orderPageJson());
      expect(page.records, hasLength(2));
      expect(page.pageNo, 1);
      expect(page.pageSize, 20);
      expect(page.total, 2);
      expect(page.warehouseName, '华东中心仓');
      expect(page.countFor('PENDING'), 1);
      expect(page.countFor('WAIT_SHIP'), 3);
      expect(page.countFor('SIGNED'), 4);
      expect(page.records[0].deliveryText, '物流配送');
      expect(page.records[1].deliveryText, '客户自提');
      expect(page.records[1].amount, isNull);
    });

    test('详情区分状态徽标与完整进度说明，嵌套列表按类型解析', () {
      final detail = OrderDetail.fromJson(orderDetailJson());
      expect(detail.progressCode, 'WAIT_SIGN');
      expect(detail.progressText, '待签收');
      expect(detail.progressDescription, '备货完成，等待客户自提签收');
      expect(detail.deliveryText, '客户自提');
      expect(detail.address, '城东街道 12 号');
      expect(detail.details, hasLength(2));
      expect(detail.details[0].qty, 20);
      expect(detail.details[1].amount, isNull);
      expect(detail.timeline.map((e) => e.code), [
        'SUBMITTED',
        'OUTBOUND_APPROVED',
        'SIGN',
      ]);
      expect(detail.timeline.last.subtitle, contains('自提单不进入 TMS'));
      expect(detail.action('COPY')?.enabled, isTrue);
      // 已审核且有出库/发货的订单：改撤全禁，原因来自服务端真实状态
      expect(detail.action('EDIT')?.enabled, isFalse);
      expect(detail.action('EDIT')?.reason, '仅待审核订单可修改');
      expect(detail.action('CANCEL')?.enabled, isFalse);
      expect(detail.action('CANCEL')?.reason, '订单已生成出库单或发货单，不允许撤销');
      expect(detail.action('CHANGE_OR_CANCEL')?.enabled, isFalse);
      expect(
        detail.action('CHANGE_OR_CANCEL')?.reason,
        '仅待审核订单可修改；订单已生成出库单或发货单，不允许撤销',
      );
    });

    test('缺失嵌套集合与空值使用安全默认值', () {
      final detail = OrderDetail.fromJson({
        'orderNo': 'SO-EMPTY',
        'progressCode': 'PENDING',
        'progressText': '订单已提交，等待内勤审核',
        'details': null,
        'timeline': 'bad',
        'allowedActions': null,
      });
      expect(detail.orderNo, 'SO-EMPTY');
      expect(detail.progressText, '待审核');
      expect(detail.details, isEmpty);
      expect(detail.timeline, isEmpty);
      expect(detail.allowedActions, isEmpty);
      expect(detail.amount, isNull);
    });
  });

  group('订单查询服务', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() => ApiService.instance.dio.httpClientAdapter = originalAdapter);

    test('分页与详情调用真实端点并携带筛选和查询键', () async {
      final adapter = _RecordingAdapter([orderPageJson(), orderDetailJson()]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = OrderService(ApiService.instance);

      final page = await service.page(
        pageNo: 2,
        pageSize: 20,
        filters: const {
          'quick': 'WAIT_SHIP',
          'keyword': '张记',
          'dateFrom': '2026-10-01',
          'dateTo': '2026-10-31',
        },
      );
      final detail = await service.detail('SO20261030012');

      expect(page.records[0].orderNo, 'SO20261030012');
      expect(detail.orderNo, 'SO20261030012');
      expect(adapter.requests[0].path, '/sales/app/order/page');
      expect(adapter.requests[0].body, {
        'pageNo': 2,
        'pageSize': 20,
        'filters': {
          'quick': 'WAIT_SHIP',
          'keyword': '张记',
          'dateFrom': '2026-10-01',
          'dateTo': '2026-10-31',
        },
      });
      expect(adapter.requests[1].path, '/sales/app/order/detail');
      expect(adapter.requests[1].body, {'orderId': 'SO20261030012'});
    });

    test('非 Map 响应抛出格式异常', () async {
      final adapter = _RecordingAdapter(['bad', 'bad']);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = OrderService(ApiService.instance);
      expect(() => service.page(pageNo: 1), throwsA(isA<FormatException>()));
      expect(() => service.detail('SO1'), throwsA(isA<FormatException>()));
    });
  });

  group('复制开单与时间格式', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      OrderSession.instance.start(customerCode: 'OLD', customerName: '旧客户');
    });

    tearDown(() => OrderSession.instance.complete());

    test('复制生成新幂等键并持久化明细，原单价不进入新草稿', () {
      final oldRequestId = OrderSession.instance.clientRequestId!;
      final detail = OrderDetail.fromJson(orderDetailJson());
      OrderSession.instance.startCopy(detail, warehouse: '华东中心仓');

      expect(OrderSession.instance.clientRequestId, isNot(oldRequestId));
      expect(OrderSession.instance.customerCode, 'C001');
      expect(OrderSession.instance.deliveryType, 'SELF_PICKUP');
      expect(OrderSession.instance.remark, '下午自提');
      expect(OrderSession.instance.lines, isEmpty);
      expect(OrderSession.instance.resumeDetails, hasLength(2));
      final draft = OrderDraftStore.instance.current!;
      expect(draft.clientRequestId, OrderSession.instance.clientRequestId);
      expect(draft.details[0].goodsCode, 'G1');
      expect(draft.details[0].qty, 20);
      expect(draft.toJson()['details'][0].containsKey('price'), isFalse);
    });

    test('部分商品权限下拒绝不完整复制', () {
      final detail = OrderDetail.fromJson({
        ...orderDetailJson(),
        'partialAmounts': true,
      });
      expect(
        () => OrderSession.instance.startCopy(detail),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('提交时间与时间线格式可确定性验证', () {
      final now = DateTime(2026, 10, 31, 12);
      expect(
        formatOrderSubmittedAt('2026-10-31T09:20:00', now: now),
        '今天 09:20 提交',
      );
      expect(
        formatOrderSubmittedAt('2026-10-30T15:40:00', now: now),
        '昨天 15:40 提交',
      );
      expect(
        formatOrderSubmittedAt('2025-12-31T08:00:00', now: now),
        '2025-12-31 08:00 提交',
      );
      expect(
        formatTimelineTime('2026-10-30T09:26:00', now: now),
        '10-30 09:26',
      );
      expect(formatTimelineTime(null), '');
      expect(
        formatStatusDate('2026-10-28T16:20:00', '已交账', now: now),
        '10-28 已交账',
      );
      expect(
        formatStatusDate('2025-12-31T16:20:00', '已核销', now: now),
        '2025-12-31 已核销',
      );
      expect(formatStatusDate(null, '已交账', now: now), '已交账');
    });
  });
}

Map<String, dynamic> orderHeadJson({
  String orderNo = 'SO20261030012',
  String progressCode = 'WAIT_SHIP',
  String progressText = '待发货',
  String deliveryType = 'DELIVERY',
  Object? amount = '1465.00',
  String customerName = '张记便利店',
  String? createdAt = '2026-10-30T09:20:00',
}) => {
  'orderId': 'SO1',
  'orderNo': orderNo,
  'customerCode': 'C001',
  'customerName': customerName,
  'salesman': '张建国',
  'salesmanCode': 'YG1024',
  'warehouse': '华东中心仓',
  'billDate': '2026-10-30',
  'expectedDeliveryDate': '2026-10-31',
  'deliveryType': deliveryType,
  'amount': amount,
  'status': 'APPROVED',
  'createdAt': createdAt,
  'remark': '下午自提',
  'progressCode': progressCode,
  'progressText': progressText,
};

Map<String, dynamic> orderPageJson() => {
  'records': [
    orderHeadJson(),
    orderHeadJson(
      orderNo: 'SO20261030011',
      progressCode: 'PENDING',
      progressText: '待审核',
      deliveryType: 'SELF_PICKUP',
      amount: null,
      customerName: '惠民生活超市',
      createdAt: '2026-10-30T08:52:00',
    ),
  ],
  'pageNo': 1,
  'pageSize': 20,
  'total': 2,
  'summary': {
    'warehouseName': '华东中心仓',
    'statusCounts': {
      'PENDING': 1,
      'WAIT_SHIP': '2',
      'WAIT_SIGN': 1,
      'DELIVERING': 0,
      'SIGNED': 3,
      'PARTIAL_REJECT': 1,
      'CANCELLED': 0,
    },
  },
};

Map<String, dynamic> orderDetailJson() => {
  ...orderHeadJson(
    progressCode: 'WAIT_SIGN',
    progressText: '备货完成，等待客户自提签收',
    deliveryType: 'SELF_PICKUP',
  ),
  'auditTime': '2026-10-30T09:26:00',
  'auditUser': '李敏',
  'creatorName': '张建国',
  'address': '城东街道 12 号',
  'partialAmounts': false,
  'details': [
    {
      'goodsCode': 'G1',
      'goodsName': '农夫山泉 550ml*24',
      'unitName': '箱',
      'unitLevel': 1,
      'qty': '20',
      'price': '36.00',
      'amount': '720.00',
      'remark': null,
    },
    {
      'goodsCode': 'G2',
      'goodsName': '可口可乐 330ml*24',
      'unitName': '箱',
      'unitLevel': 1,
      'qty': 10,
      'price': null,
      'amount': null,
      'remark': '按原单补货',
    },
  ],
  'timeline': [
    {
      'code': 'SUBMITTED',
      'title': '订单已提交',
      'subtitle': '张建国 · 库存已按基本单位锁定',
      'time': '2026-10-30T09:20:00',
      'state': 'DONE',
    },
    {
      'code': 'OUTBOUND_APPROVED',
      'title': '已完成出库',
      'subtitle': 'FH001 · 发货单已生成',
      'time': '2026-10-30T09:30:00',
      'state': 'DONE',
    },
    {
      'code': 'SIGN',
      'title': '等待客户自提签收',
      'subtitle': '自提单不进入 TMS 派单',
      'time': null,
      'state': 'CURRENT',
    },
  ],
  'allowedActions': [
    {'code': 'COPY', 'enabled': true},
    {'code': 'EDIT', 'enabled': false, 'reason': '仅待审核订单可修改'},
    {
      'code': 'CANCEL',
      'enabled': false,
      'reason': '订单已生成出库单或发货单，不允许撤销',
    },
    {
      'code': 'CHANGE_OR_CANCEL',
      'enabled': false,
      'reason': '仅待审核订单可修改；订单已生成出库单或发货单，不允许撤销',
    },
  ],
};

/// PENDING 无出库订单：服务端允许改/撤的动作结构（详情页真实交互用）。
Map<String, dynamic> pendingOrderDetailJson() => {
  ...orderDetailJson(),
  'status': 'PENDING',
  'progressCode': 'PENDING',
  'progressText': '订单已提交，等待内勤审核',
  'allowedActions': [
    {'code': 'COPY', 'enabled': true},
    {'code': 'EDIT', 'enabled': true},
    {'code': 'CANCEL', 'enabled': true},
    {'code': 'CHANGE_OR_CANCEL', 'enabled': true},
  ],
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
