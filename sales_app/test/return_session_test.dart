import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/goods.dart';
import 'package:sales_app/models/return.dart';
import 'package:sales_app/models/return_bill_draft.dart';
import 'package:sales_app/models/return_draft.dart';
import 'package:sales_app/services/order_draft_store.dart';
import 'package:sales_app/services/return_bill_draft_store.dart';
import 'package:sales_app/services/return_draft_store.dart';
import 'package:sales_app/state/order_session.dart';
import 'package:sales_app/state/return_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _goods = GoodsItem(
  goodsId: 'G1',
  goodsCode: 'G1',
  goodsName: '农夫山泉 550ml*24',
  spec: '550ml*24',
  barcode: '69001',
  units: [
    GoodsUnit(
      unitLevel: 1,
      unitName: '箱',
      convertQty: 24,
      barcode: '69001',
      minPrice: 40,
      price: 36,
      priceSourceText: '客户价',
      availableQty: 62,
    ),
  ],
);

ReturnGoodsItem returnGoods({
  String code = 'G1',
  double? price = 36,
  bool twoUnits = false,
}) => ReturnGoodsItem(
  goodsCode: code,
  goodsName: '农夫山泉 550ml*24',
  spec: '550ml*24',
  barcode: '69001',
  categoryCode: 'CAT1',
  categoryName: '饮料',
  brand: '农夫山泉',
  stockDisplay: '库存 62 箱',
  units: [
    ReturnGoodsUnit(unitLevel: 1, unitName: '箱', convertQty: 24, price: price),
    if (twoUnits)
      ReturnGoodsUnit(unitLevel: 2, unitName: '瓶', convertQty: 1, price: 1.5),
  ],
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ReturnDraftStore.instance.loadFromDisk();
    await ReturnBillDraftStore.instance.loadFromDisk();
    await OrderDraftStore.instance.loadFromDisk();
    await ReturnSession.instance.abandon();
    await OrderSession.instance.complete();
  });

  tearDown(() async {
    await ReturnSession.instance.abandon();
    await OrderSession.instance.complete();
  });

  group('独立退货购物车（RCART）', () {
    test('start 生成稳定幂等键；add 同商品同单位合并', () {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final rid = session.clientRequestId;
      expect(rid, isNotEmpty);
      expect(session.active, isTrue);

      final goods = returnGoods();
      session.add(goods, goods.mainUnit, 2);
      session.add(goods, goods.mainUnit, 3);
      expect(session.lineCount, 1);
      expect(session.totalPieces, 5.0);
    });

    test('多单位分行；setQty<=0 移除；不同客户重启不串单', () {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final goods = returnGoods(twoUnits: true);
      session.add(goods, goods.mainUnit, 1);
      session.add(goods, goods.unitOf(2)!, 2);
      expect(session.lineCount, 2);

      session.setQty('G1', 1, 0);
      expect(session.lineCount, 1);
      expect(session.lines.single.unitLevel, 2);

      // 重启会话：购物车清空、幂等键更新
      final firstRid = session.clientRequestId;
      session.start(customerCode: 'C2', customerName: '李记');
      expect(session.lines, isEmpty);
      expect(session.clientRequestId, isNot(firstRid));
      expect(session.customerCode, 'C2');
    });

    test('金额整数分累加；任一行价格 null → 合计 null（不伪 0）', () {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      session.add(returnGoods(), returnGoods().mainUnit, 2); // 36 × 2
      expect(session.totalAmountCents, 7200);
      expect(session.lines.single.amountCents, 7200);

      // 脱敏价：金额 null
      session.add(
        returnGoods(code: 'G9', price: null),
        returnGoods(code: 'G9', price: null).mainUnit,
        1,
      );
      expect(session.lines[1].amountCents, isNull);
      expect(session.totalAmountCents, isNull);

      // 移除脱敏行后恢复整数合计
      session.remove('G9', 1);
      expect(session.totalAmountCents, 7200);
    });
  });

  group('改价与原因', () {
    test('setPrice 拒绝非法价格/空原因；合法改价带原因', () {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final goods = returnGoods();
      session.add(goods, goods.mainUnit, 2);

      expect(session.setPrice('G1', 1, price: 0, adjustReason: 'x'), isFalse);
      expect(
        session.setPrice('G1', 1, price: 36.5, adjustReason: '  '),
        isFalse,
      );
      expect(
        session.setPrice('G1', 1, price: 30, adjustReason: '临期降价'),
        isTrue,
      );
      final line = session.lines.single;
      expect(line.price, 30);
      expect(line.priceAdjusted, isTrue);
      expect(line.amountCents, 6000); // 30 × 2
    });

    test('行原因设置/清除；改价载荷带字符串价格', () {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final goods = returnGoods();
      session.add(goods, goods.mainUnit, 3);
      session.setPrice('G1', 1, price: 12.5, adjustReason: '临期降价');
      session.setLineReason('G1', 1, '破损');
      session.setReturnReason('质量问题');

      final items = session.createItems;
      expect(items, [
        {
          'goodsCode': 'G1',
          'unitLevel': 1,
          'qty': 3,
          'price': '12.50',
          'priceAdjustReason': '临期降价',
          'lineReason': '破损',
        },
      ]);
      expect(session.returnReason, '质量问题');

      session.setLineReason('G1', 1, null);
      expect(session.createItems.single.containsKey('lineReason'), isFalse);
    });
  });

  group('草稿与幂等', () {
    test('变更即落盘（独立 key）；complete 只清同键草稿', () async {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final rid = session.clientRequestId!;
      session.add(returnGoods(), returnGoods().mainUnit, 2);
      session.setReturnReason('临期');

      await Future<void>.delayed(Duration.zero);
      final store = ReturnDraftStore.instance;
      expect(store.current, isNotNull);
      expect(store.current!.clientRequestId, rid);
      expect(store.current!.lines.single.qty, 2.0);
      expect(store.current!.returnReason, '临期');

      // key 与开单草稿隔离
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sales_app.return_draft.v1'), isNotNull);
      expect(prefs.getString('sales_app.order_draft.v1'), isNull);

      // 提交成功 complete：清空会话并只清同键草稿
      await session.complete();
      expect(session.active, isFalse);
      expect(store.current, isNull);
      expect(session.clientRequestId, isNull);
    });

    test('complete 不清其他幂等键草稿（迟到响应不误删新草稿）', () async {
      final session = ReturnSession.instance;
      session.start(customerCode: 'C1', customerName: '张记便利店');
      final oldRid = session.clientRequestId!;
      session.add(returnGoods(), returnGoods().mainUnit, 1);
      await Future<void>.delayed(Duration.zero);

      // 用户再次开新退货（换客户）
      session.start(customerCode: 'C2', customerName: '李记');
      session.add(returnGoods(), returnGoods().mainUnit, 2);
      await Future<void>.delayed(Duration.zero);

      // 完成新退货：旧键草稿被覆盖为新键，clear(旧键) 不误删新草稿
      await session.complete();
      expect(ReturnDraftStore.instance.current, isNull);
      expect(ReturnDraftStore.instance.current, isNull);
      expect(session.clientRequestId, isNull);

      // 反向场景：complete 后 clear 旧键对已存在新草稿无副作用
      session.start(customerCode: 'C1', customerName: '张记便利店');
      await Future<void>.delayed(Duration.zero);
      await ReturnDraftStore.instance.clear(oldRid);
      expect(
        ReturnDraftStore.instance.current!.clientRequestId,
        session.clientRequestId,
      );
      expect(session.active, isTrue);
    });

    test('resumeFromDraft：恢复幂等键/客户/明细/原因', () async {
      final draft = ReturnDraft(
        clientRequestId: 'rid-keep',
        customerCode: 'C1',
        customerName: '张记便利店',
        customerLevel: 'A',
        warehouse: '华东中心仓',
        returnReason: '破损',
        lines: [
          ReturnDraftLine(
            goodsCode: 'G1',
            goodsName: '农夫山泉',
            spec: '550ml*24',
            unitName: '箱',
            unitLevel: 1,
            convertQty: 24,
            price: 36,
            priceAdjustReason: null,
            lineReason: '破损',
            qty: 2,
          ),
        ],
        updatedAt: DateTime.now().toIso8601String(),
      );
      ReturnSession.instance.resumeFromDraft(draft);
      final session = ReturnSession.instance;
      expect(session.clientRequestId, 'rid-keep');
      expect(session.customerCode, 'C1');
      expect(session.returnReason, '破损');
      expect(session.totalPieces, 2.0);
      expect(session.totalAmountCents, 7200);
      // 恢复后仍可继续加购
      session.add(returnGoods(), returnGoods().mainUnit, 1);
      expect(session.totalPieces, 3.0);
    });
  });

  group('与销售会话/草稿隔离', () {
    test('退货草稿不覆盖开单草稿，互不串扰', () async {
      // 开单会话与草稿
      OrderSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      OrderSession.instance.add(_goods, _goods.mainUnit, 2);
      await Future<void>.delayed(Duration.zero);
      final orderRid = OrderSession.instance.clientRequestId!;
      expect(OrderDraftStore.instance.current, isNotNull);
      expect(OrderDraftStore.instance.current!.clientRequestId, orderRid);

      // 退货会话（按品）
      ReturnSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      ReturnSession.instance.add(returnGoods(), returnGoods().mainUnit, 2);
      await Future<void>.delayed(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sales_app.order_draft.v1'), isNotNull);
      expect(prefs.getString('sales_app.return_draft.v1'), isNotNull);

      // 完成退货：只清退货草稿，开单草稿保留
      await ReturnSession.instance.complete();
      expect(ReturnDraftStore.instance.current, isNull);
      expect(OrderDraftStore.instance.current!.clientRequestId, orderRid);
      expect(OrderSession.instance.clientRequestId, orderRid);

      // 完成开单：只清开单草稿
      await OrderSession.instance.complete();
      expect(OrderDraftStore.instance.current, isNull);
    });

    test('按单退货草稿（ReturnBillDraftStore）与按品/开单草稿独立', () async {
      ReturnBillDraftStore.instance.save(
        const ReturnBillDraft(
          clientRequestId: 'bill-rid',
          outboundNo: 'SO1',
          customerCode: 'C1',
          returnReason: '临期',
        ),
      );
      expect(
        ReturnBillDraftStore.instance.current!.clientRequestId,
        'bill-rid',
      );

      ReturnSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      ReturnSession.instance.add(returnGoods(), returnGoods().mainUnit, 1);
      await Future<void>.delayed(Duration.zero);
      await ReturnSession.instance.complete();

      // 按品退货完成不影响按单退货草稿
      expect(
        ReturnBillDraftStore.instance.current!.clientRequestId,
        'bill-rid',
      );

      // clear 只清同键
      await ReturnBillDraftStore.instance.clear('other-rid');
      expect(ReturnBillDraftStore.instance.current, isNotNull);
      await ReturnBillDraftStore.instance.clear('bill-rid');
      expect(ReturnBillDraftStore.instance.current, isNull);
    });
  });
}
