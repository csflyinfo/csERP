import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/services/order_draft_store.dart';
import 'package:sales_app/utils/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('UUID v4（幂等键）', () {
    test('格式与版本位符合 RFC 4122 v4', () {
      final uuid = uuidV4();
      expect(
        uuid,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    });

    test('两次生成不相同', () {
      expect(uuidV4(), isNot(uuidV4()));
    });
  });

  group('草稿模型', () {
    test('JSON 往返一致', () {
      const draft = OrderDraft(
        clientRequestId: 'rid-1',
        customerCode: 'C1',
        customerName: '张记便利店',
        deliveryType: 'SELF_PICKUP',
        remark: '下午来取',
        details: [
          DraftDetail(goodsCode: 'G1', unitLevel: 1, qty: 2),
          DraftDetail(goodsCode: 'G2', unitLevel: 2, qty: 5),
        ],
        updatedAt: '2026-10-31T10:00:00',
      );
      final back = OrderDraft.fromJson(draft.toJson());
      expect(back.clientRequestId, 'rid-1');
      expect(back.customerCode, 'C1');
      expect(back.customerName, '张记便利店');
      expect(back.deliveryType, 'SELF_PICKUP');
      expect(back.remark, '下午来取');
      expect(back.details, hasLength(2));
      expect(back.details[0].goodsCode, 'G1');
      expect(back.details[0].unitLevel, 1);
      expect(back.details[0].qty, 2);
      expect(back.details[1].goodsCode, 'G2');
    });

    test('缺省字段有安全默认值', () {
      final draft = OrderDraft.fromJson(const {});
      expect(draft.clientRequestId, '');
      expect(draft.deliveryType, 'DELIVERY');
      expect(draft.details, isEmpty);
    });
  });

  group('草稿存储（shared_preferences 落盘）', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() async => OrderDraftStore.instance.clear());

    test('save 后内存与磁盘一致，loadFromDisk 可恢复', () async {
      final store = OrderDraftStore.instance;
      const draft = OrderDraft(
        clientRequestId: 'rid-9',
        customerCode: 'C1',
        customerName: '张记便利店',
        details: [DraftDetail(goodsCode: 'G1', unitLevel: 1, qty: 3)],
      );
      await store.save(draft);
      expect(store.current?.clientRequestId, 'rid-9');
      expect(store.current?.details.single.qty, 3);

      // 模拟冷启动：不清盘，直接从磁盘重读（clear 会删掉磁盘副本，
      // 那是对「放弃草稿」语义的验证，见 order_session_test）
      await store.loadFromDisk();
      expect(store.current?.clientRequestId, 'rid-9');
      expect(store.current?.details.single.goodsCode, 'G1');
    });

    test('无草稿时 current 为 null', () async {
      await OrderDraftStore.instance.loadFromDisk();
      expect(OrderDraftStore.instance.current, isNull);
    });

    test('损坏的 JSON 按空草稿处理不抛异常', () async {
      SharedPreferences.setMockInitialValues({OrderDraftStore.key: '{broken'});
      await OrderDraftStore.instance.loadFromDisk();
      final draft = OrderDraftStore.instance.current;
      expect(draft, isNotNull);
      expect(draft!.clientRequestId, '');
      expect(draft.details, isEmpty);
    });

    test('持久化内容为合法 JSON 且含幂等键', () async {
      await OrderDraftStore.instance.save(
        const OrderDraft(clientRequestId: 'rid-7', customerCode: 'C1'),
      );
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(OrderDraftStore.key);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map;
      expect(decoded['clientRequestId'], 'rid-7');
    });
  });
}
