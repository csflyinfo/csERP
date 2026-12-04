import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/return.dart';

Map<String, dynamic> outboundRow({
  String no = 'SO20261030001',
  bool canReturn = true,
  String? disabledReason,
  int ageDays = 3,
}) => {
  'outboundNo': no,
  'billDate': '2026-10-30',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'warehouse': '华东中心仓',
  'totalAmount': '360.00',
  'goodsSummary': '农夫山泉 550ml*24 等 2 项',
  'itemCount': '2',
  'canReturn': canReturn,
  'disabledReason': disabledReason,
  'sourceAgeDays': '$ageDays',
};

void main() {
  group('可退发货单列表行', () {
    test('可退行徽标「可退 N 项」', () {
      final row = ReturnOutboundListItem.fromJson(outboundRow());
      expect(row.canReturn, isTrue);
      expect(row.badgeText, '可退 2 项');
      expect(row.overAgeLimit, isFalse);
      expect(row.totalAmount, 360.0);
    });

    test('超 30 天：超期徽标，可退与否由服务端裁决', () {
      final row = ReturnOutboundListItem.fromJson(
        outboundRow(ageDays: 31, canReturn: false, disabledReason: '已超30天退货窗口'),
      );
      expect(row.overAgeLimit, isTrue);
      expect(row.badgeText, '超期');
      expect(row.disabledReason, '已超30天退货窗口');
    });

    test('不可退且有禁用原因：展示禁用原因', () {
      final row = ReturnOutboundListItem.fromJson(
        outboundRow(canReturn: false, disabledReason: '全部退完'),
      );
      expect(row.badgeText, '全部退完');
    });

    test('字段缺失不崩溃（脱敏金额 null 保持 null）', () {
      final row = ReturnOutboundListItem.fromJson(const {'outboundNo': 'X1'});
      expect(row.canReturn, isFalse);
      expect(row.totalAmount, isNull);
      expect(row.badgeText, '不可退');
    });
  });

  group('发货单可退明细', () {
    Map<String, dynamic> detailJson() => {
      'outboundNo': 'SO20261030001',
      'billDate': '2026-10-30',
      'customerCode': 'C1',
      'customerName': '张记便利店',
      'warehouse': '华东中心仓',
      'totalAmount': '360.00',
      'sourceAgeDays': '3',
      'items': [
        {
          'sourceDetailId': 'OD1',
          'goodsCode': 'G1',
          'goodsName': '农夫山泉 550ml*24',
          'spec': '550ml*24',
          'unitName': '箱',
          'unitLevel': '1',
          'convertQty': '24',
          'originalQty': '3',
          'returnedQty': '1',
          'returnableQty': '2',
          'price': '36',
          'amount': '72',
          'batchNo': 'B20261001',
          'productionDate': '2026-10-01',
        },
        {
          'sourceDetailId': 'OD2',
          'goodsCode': 'G2',
          'goodsName': '可口可乐',
          'unitName': '箱',
          'unitLevel': '1',
          'returnableQty': '0',
          'price': null,
          'amount': null,
        },
      ],
    };

    test('解析明细与可退行过滤', () {
      final d = ReturnOutboundDetail.fromJson(detailJson());
      expect(d.outboundNo, 'SO20261030001');
      expect(d.sourceAgeDays, 3);
      expect(d.items, hasLength(2));
      final item = d.items.first;
      expect(item.sourceDetailId, 'OD1');
      expect(item.returnableQty, 2.0);
      expect(item.price, 36.0);
      expect(item.batchNo, 'B20261001');
      // 第二行 price null → 保持 null，绝不伪 0
      expect(d.items[1].price, isNull);
      expect(d.items[1].amount, isNull);
      // returnableItems 只含可退行
      expect(d.returnableCount, 1);
      expect(d.returnableItems.single.sourceDetailId, 'OD1');
    });

    test('全退完：returnableItems 为空', () {
      final d = ReturnOutboundDetail.fromJson({
        ...detailJson(),
        'items': [
          {'sourceDetailId': 'OD2', 'goodsCode': 'G2', 'returnableQty': '0'},
        ],
      });
      expect(d.returnableItems, isEmpty);
      expect(d.returnableCount, 0);
    });
  });

  group('按品退货商品', () {
    test('多单位/主单位/脱敏价', () {
      final g = ReturnGoodsItem.fromJson({
        'goodsCode': 'G1',
        'goodsName': '农夫山泉',
        'spec': '550ml*24',
        'barcode': '69001',
        'categoryCode': 'CAT1',
        'categoryName': '饮料',
        'brand': '农夫山泉',
        'stockDisplay': '库存 62 箱',
        'lastOrderedAt': '2026-10-30T09:20:00',
        'hasSold': true,
        'hasReturned': true,
        'units': [
          {
            'unitLevel': '1',
            'unitName': '箱',
            'convertQty': '24',
            'price': '36',
            'barcode': '69001',
          },
          {
            'unitLevel': '2',
            'unitName': '瓶',
            'convertQty': '1',
            'price': null,
            'barcode': '6900101',
          },
        ],
      });
      expect(g.multiUnit, isTrue);
      expect(g.mainUnit.unitName, '箱');
      expect(g.unitOf(2)!.price, isNull);
      expect(g.stockDisplay, '库存 62 箱');
      expect(g.lastOrderedAt, '2026-10-30T09:20:00');
      expect(g.hasSold, isTrue);
      expect(g.hasReturned, isTrue);
    });
  });

  group('退货分页', () {
    Map<String, dynamic> row({String applyNo = 'RT20261101001'}) => {
      'applyNo': applyNo,
      'returnMode': 'BY_BILL',
      'status': 'PENDING',
      'customerCode': 'C1',
      'customerName': '张记便利店',
      'qty': '2',
      'amount': '72',
      'returnQty': null,
      'returnAmount': null,
      'inboundQty': null,
      'inboundAmount': null,
      'createdAt': '2026-11-01T10:00:00',
      'exceptionFlag': true,
      'exceptionReason': '审批人意见',
    };

    test('statusCounts 可选解析', () {
      final data = ReturnPageData.fromJson({
        'records': [row()],
        'pageNo': 1,
        'pageSize': 20,
        'total': 5,
        'summary': {
          'statusCounts': {'PENDING': 3, 'APPROVED': 2},
        },
      });
      expect(data.records, hasLength(1));
      expect(data.total, 5);
      expect(data.statusCounts['PENDING'], 3);
      expect(data.statusCounts['APPROVED'], 2);
      final r = data.records.first;
      expect(r.modeText, '按单退货');
      expect(r.statusText, '待审核');
      expect(r.exceptionFlag, isTrue);
      expect(r.exceptionReason, '审批人意见');
      // 未发生字段保持 null
      expect(r.returnAmount, isNull);
    });

    test('无 statusCounts 兼容（PageResult 形态）', () {
      final data = ReturnPageData.fromJson({
        'records': [row()],
        'pageNo': 1,
        'pageSize': 20,
        'total': 1,
      });
      expect(data.statusCounts, isEmpty);
      expect(data.records.single.applyNo, 'RT20261101001');
    });
  });

  group('退货详情', () {
    Map<String, dynamic> detailJson() => {
      'applyNo': 'RT20261101001',
      'returnMode': 'BY_GOODS',
      'status': 'PENDING',
      'customerCode': 'C1',
      'customerName': '张记便利店',
      'qty': '3',
      'amount': '108',
      'returnQty': null,
      'returnAmount': null,
      'inboundQty': null,
      'inboundAmount': null,
      'createdAt': '2026-11-01T10:00:00',
      'exceptionFlag': false,
      'exceptionReason': '',
      'warehouse': '华东中心仓',
      'returnReason': '临期',
      'remark': '请尽快处理',
      'sourceOutboundNo': 'SO20261030001',
      'creatorName': '张建国',
      'creatorCode': 'YG1024',
      'items': [
        {
          'sourceDetailId': 'OD1',
          'goodsCode': 'G1',
          'goodsName': '农夫山泉',
          'spec': '550ml*24',
          'unitName': '箱',
          'unitLevel': '1',
          'qty': '2',
          'price': '36',
          'amount': '72',
          'lineReason': '临期',
          'priceAdjustReason': '临期降价',
          'batchNo': 'B01',
          'productionDate': '2026-10-01',
        },
      ],
      'timeline': [
        {
          'code': 'CREATE',
          'title': '提交申请',
          'subtitle': '张建国',
          'time': '2026-11-01 10:00',
          'state': 'done',
        },
        {
          'code': 'APPROVE',
          'title': '审核通过',
          'subtitle': '李主管',
          'time': '',
          'state': 'pending',
        },
      ],
      'allowedActions': [
        {'code': 'CANCEL', 'enabled': true, 'reason': ''},
      ],
    };

    test('解析头/明细/时间线/允许动作/提交人', () {
      final d = ReturnDetail.fromJson(detailJson());
      expect(d.applyNo, 'RT20261101001');
      expect(d.modeText, '按品退货');
      expect(d.statusText, '待审核');
      expect(d.sourceOutboundNo, 'SO20261030001');
      expect(d.creatorName, '张建国');
      expect(d.creatorCode, 'YG1024');
      expect(d.items.single.lineReason, '临期');
      expect(d.items.single.priceAdjustReason, '临期降价');
      expect(d.timeline, hasLength(2));
      expect(d.timeline.first.state, 'done');
      expect(d.timeline[1].state, 'pending');
      final cancel = d.action('CANCEL');
      expect(cancel, isNotNull);
      expect(cancel!.enabled, isTrue);
      expect(d.cancelled, isFalse);
    });

    test('CANCELLED 判定与金额脱敏', () {
      final d = ReturnDetail.fromJson({
        ...detailJson(),
        'status': 'CANCELLED',
        'amount': null,
      });
      expect(d.cancelled, isTrue);
      expect(d.statusText, '已撤回');
      expect(d.amount, isNull);
    });

    test('未知状态/模式原样回显，绝不臆造', () {
      final d = ReturnDetail.fromJson({
        ...detailJson(),
        'status': 'WEIRD_STATUS',
        'returnMode': 'BY_NEW',
      });
      expect(d.statusText, 'WEIRD_STATUS');
      expect(d.modeText, 'BY_NEW');
    });
  });

  test('returnStatusText/returnModeText 覆盖已知值', () {
    expect(returnStatusText('PENDING'), '待审核');
    expect(returnStatusText('APPROVED'), '审核通过');
    expect(returnStatusText('CONFIRMED'), '已确认');
    expect(returnStatusText('REJECTED'), '已驳回');
    expect(returnStatusText('CANCELLED'), '已撤回');
    expect(returnStatusText('INBOUND'), '已入库');
    expect(returnStatusText('REVERSED'), '已冲减应收');
    expect(returnModeText('BY_BILL'), '按单退货');
    expect(returnModeText('BY_GOODS'), '按品退货');
  });
}
