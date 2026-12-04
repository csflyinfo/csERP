import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/goods.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/services/order_draft_store.dart';
import 'package:sales_app/state/order_session.dart';
import 'package:sales_app/utils/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _goods = GoodsItem(
  goodsId: 'G1',
  goodsCode: 'G1',
  goodsName: '农夫山泉 550ml*24',
  spec: '550ml*24',
  units: [
    GoodsUnit(
      unitLevel: 1,
      unitName: '箱',
      convertQty: 24,
      price: 36,
      minPrice: 40,
      availableQty: 62,
    ),
    GoodsUnit(
      unitLevel: 2,
      unitName: '瓶',
      convertQty: 1,
      price: 1.5,
      availableQty: 1488,
    ),
  ],
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    return OrderDraftStore.instance.loadFromDisk();
  });

  tearDown(() async {
    await OrderSession.instance.complete();
  });

  group('会话与幂等键', () {
    test('start 生成稳定 UUID 幂等键并激活会话', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      expect(session.active, isTrue);
      expect(
        session.clientRequestId,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(session.customerCode, 'C1');
      expect(session.customerName, '张记便利店');
      expect(session.deliveryType, 'DELIVERY');
      expect(session.lines, isEmpty);
    });

    test('换客户重开会话生成新键并清空购物车', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 3);
      final firstKey = session.clientRequestId;
      session.start(customerCode: 'C2', customerName: '惠民生活超市');
      expect(session.clientRequestId, isNot(firstKey));
      expect(session.lineCount, 0);
    });

    test('complete 清空会话并删除草稿', () async {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 2);
      expect(OrderDraftStore.instance.current, isNotNull);
      await session.complete();
      expect(session.active, isFalse);
      expect(session.lines, isEmpty);
      expect(OrderDraftStore.instance.current, isNull);
    });

    test('resumeFromDraft 保留幂等键并交给选品页重放明细', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final draft = OrderDraft(
        clientRequestId: 'rid-old',
        customerCode: 'C9',
        customerName: '老王百货',
        deliveryType: 'SELF_PICKUP',
        remark: '下午取',
        details: const [DraftDetail(goodsCode: 'G1', unitLevel: 1, qty: 4)],
      );
      session.resumeFromDraft(draft);
      expect(session.active, isTrue);
      expect(session.clientRequestId, 'rid-old');
      expect(session.customerCode, 'C9');
      expect(session.deliveryType, 'SELF_PICKUP');
      expect(session.remark, '下午取');
      final details = session.takeResumeDetails();
      expect(details.single.goodsCode, 'G1');
      expect(details.single.qty, 4);
      // 只可取一次
      expect(session.takeResumeDetails(), isEmpty);
    });
  });

  group('购物车', () {
    test('同商品同单位合并数量，不同单位分行', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 2);
      session.add(_goods, _goods.mainUnit, 3);
      session.add(_goods, _goods.unitOf(2)!, 5);
      expect(session.lineCount, 2);
      expect(session.lineOf('G1', 1)!.qty, 5);
      expect(session.lineOf('G1', 2)!.qty, 5);
      expect(session.totalPieces, 10);
    });

    test('多单位换算与金额预览', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 2); // 2 箱 × ¥36
      session.add(_goods, _goods.unitOf(2)!, 4); // 4 瓶 × ¥1.5
      expect(session.totalAmount, 36 * 2 + 1.5 * 4);
      expect(session.lineOf('G1', 1)!.convertQty, 24);
    });

    test('setQty 支持改量与移除（<=0）', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 2);
      session.setQty('G1', 1, 8);
      expect(session.lineOf('G1', 1)!.qty, 8);
      session.setQty('G1', 1, 0);
      expect(session.lineOf('G1', 1), isNull);
      expect(session.lineCount, 0);
    });

    test('低于最低售价标记触发 NEED_APPROVAL 提示', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 1); // ¥36 < 最低价 ¥40
      expect(session.anyBelowMinPrice, isTrue);
    });

    test('提交载荷 = 商品 + 销售单位 + 数量', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 2);
      expect(session.createDetails, [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);
    });

    test('多单位上限只扣其他单位基本单位占用，库存脱敏不伪造 0', () {
      const box = GoodsUnit(
        unitLevel: 1,
        unitName: '箱',
        convertQty: 24,
        price: 36,
        availableQty: 39.625,
      );
      const bottle = GoodsUnit(
        unitLevel: 2,
        unitName: '瓶',
        convertQty: 1,
        price: 1.5,
        availableQty: 951,
      );
      const goods = GoodsItem(
        goodsId: 'GS',
        goodsCode: 'GS',
        goodsName: '合计库存商品',
        baseAvailableQty: 951,
        units: [box, bottle],
      );
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(goods, box, 39);
      expect(session.maxQtyFor(goods, bottle), 15);
      session.add(goods, bottle, 15);
      expect(session.maxQtyFor(goods, bottle), 15);
      expect(session.maxQtyFor(goods, box), 39);

      const masked = GoodsItem(
        goodsId: 'GM',
        goodsCode: 'GM',
        goodsName: '库存脱敏商品',
        units: [GoodsUnit(unitName: '瓶', price: 2)],
      );
      expect(session.maxQtyFor(masked, masked.mainUnit), isNull);
    });

    test('改单上限包含原单已锁库存，大额原明细可完整恢复', () {
      const box = GoodsUnit(
        unitLevel: 1,
        unitName: '箱',
        convertQty: 24,
        price: 34,
        availableQty: 13 / 24,
      );
      const bottle = GoodsUnit(
        unitLevel: 2,
        unitName: '瓶',
        convertQty: 1,
        price: 2,
        availableQty: 13,
      );
      const goods = GoodsItem(
        goodsId: 'GE',
        goodsCode: 'GE',
        goodsName: '大额改单商品',
        baseAvailableQty: 13,
        units: [box, bottle],
      );
      final order = OrderDetail.fromJson({
        'orderNo': 'SO-EDIT-LOCK',
        'customerCode': 'C1',
        'customerName': '客户一',
        'status': 'PENDING',
        'details': [
          {
            'goodsCode': 'GE',
            'goodsName': '大额改单商品',
            'unitName': '箱',
            'unitLevel': 1,
            'qty': 39,
            'convertQty': 24,
            'baseQty': 936,
          },
        ],
      });
      final session = OrderSession.instance;
      session.startEdit(order);
      expect(session.maxQtyFor(goods, box), 39.541666667);
      expect(session.maxQtyFor(goods, bottle), 949);
      session.add(goods, box, 39);
      expect(session.maxQtyFor(goods, bottle), 13);
      session.setQty('GE', 1, 38);
      expect(session.maxQtyFor(goods, bottle), 37);
    });

    test('小数单位换算上限抹平浮点尾数，不误伤恰好边界', () {
      const small = GoodsUnit(
        unitLevel: 1,
        unitName: '小单位',
        convertQty: 0.1,
        price: 1,
      );
      const large = GoodsUnit(
        unitLevel: 2,
        unitName: '大单位',
        convertQty: 0.2,
        price: 2,
      );
      const goods = GoodsItem(
        goodsId: 'GD',
        goodsCode: 'GD',
        goodsName: '小数换算商品',
        baseAvailableQty: 0.3,
        units: [small, large],
      );
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(goods, small, 1);
      expect(session.maxQtyFor(goods, large), 1);
    });

    test('不可下单单位（价格脱敏）无法进入购物车', () {
      final g = GoodsItem(
        goodsId: 'G9',
        goodsCode: 'G9',
        goodsName: '无定价商品',
        units: const [GoodsUnit(unitLevel: 1, unitName: '箱')],
      );
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(g, g.mainUnit, 1);
      expect(session.lineCount, 0);
    });
  });

  group('草稿联动', () {
    test('加购即持久化草稿（幂等键 + 明细）', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 3);
      final draft = OrderDraftStore.instance.current;
      expect(draft, isNotNull);
      expect(draft!.clientRequestId, session.clientRequestId);
      expect(draft.customerCode, 'C1');
      expect(draft.details.single.qty, 3);
    });

    test('改数量与配送方式同步落盘', () {
      final session = OrderSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(_goods, _goods.mainUnit, 1);
      session.setQty('G1', 1, 6);
      session.setDeliveryType('SELF_PICKUP');
      session.setRemark('下午取');
      final draft = OrderDraftStore.instance.current!;
      expect(draft.details.single.qty, 6);
      expect(draft.deliveryType, 'SELF_PICKUP');
      expect(draft.remark, '下午取');
    });

    test('uuidV4 独立可用', () {
      expect(uuidV4().length, 36);
    });
  });
}
