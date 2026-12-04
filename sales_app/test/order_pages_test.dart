import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/main.dart';
import 'package:sales_app/models/auth_models.dart';
import 'package:sales_app/models/goods.dart';
import 'package:sales_app/models/order.dart';
import 'package:sales_app/router/app_router.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:sales_app/services/customer_service.dart';
import 'package:sales_app/services/goods_service.dart';
import 'package:sales_app/services/order_draft_store.dart';
import 'package:sales_app/state/order_session.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/order/order_confirm_page.dart';
import 'package:sales_app/ui/order/order_goods_page.dart';
import 'package:sales_app/ui/order/order_page.dart';
import 'package:sales_app/ui/order/order_success_page.dart';
import 'package:sales_app/widgets/app_button.dart';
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
    GoodsUnit(
      unitLevel: 2,
      unitName: '瓶',
      convertQty: 1,
      barcode: '6900101',
      minPrice: 1.5,
      price: 1.5,
      priceSourceText: '客户价',
      availableQty: 1488,
    ),
  ],
);

void main() {
  group('选品页', () {
    late HttpClientAdapter originalAdapter;

    setUp(() {
      originalAdapter = ApiService.instance.dio.httpClientAdapter;
      SharedPreferences.setMockInitialValues({});
      OrderSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
    });

    tearDown(() async {
      await OrderSession.instance.complete();
      ApiService.instance.dio.httpClientAdapter = originalAdapter;
    });

    Future<_RecordingAdapter> pumpGoodsPage(
      WidgetTester tester, {
      List<Map<String, dynamic>>? goodsRecords,
      Map<String, dynamic>? filters,
      List<Object>? extra,
    }) async {
      final adapter = _RecordingAdapter([
        filters ?? filtersJson(),
        goodsPageJson(records: goodsRecords ?? []),
        ...?extra,
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderGoodsPage(service: GoodsService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('渲染商品卡（价格/库存/规格）与空购物车底栏', (tester) async {
      final adapter = await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1', name: '农夫山泉 550ml*24')],
      );

      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(find.text('550ml*24 · 69001'), findsOneWidget);
      expect(find.text('¥36'), findsOneWidget);
      expect(find.text('库存 62 箱'), findsOneWidget);
      expect(find.text('共 1 个商品 · 按最近订单排序'), findsOneWidget);
      expect(adapter.requests.first.path, '/sales/app/goods/filters');
      expect(adapter.requests[1].path, '/sales/app/goods/page');

      // 空购物车：合计 —，去结算禁用
      expect(find.text('已选 0 种 · 共 0 件'), findsOneWidget);
      expect(find.text('¥—'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.widgetWithText(AppButton, '去结算'))
            .onPressed,
        isNull,
      );
    });

    testWidgets('步进加购联动购物车，库存上限拦截', (tester) async {
      await pumpGoodsPage(
        tester,
        goodsRecords: [
          goodsRow(
            'G1',
            availableQty: '2',
            baseAvailableQty: '48',
            singleUnit: true,
          ),
        ],
      );

      await tester.tap(find.byKey(const Key('goods-plus-G1@1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('goods-plus-G1@1')));
      await tester.pump();
      expect(find.text('已选 1 种 · 共 2 件'), findsOneWidget);
      expect(find.text('¥72'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.widgetWithText(AppButton, '去结算'))
            .onPressed,
        isNotNull,
      );

      // 超出库存：提示且不加
      await tester.tap(find.byKey(const Key('goods-plus-G1@1')));
      await tester.pump();
      expect(find.text('库存不足，最多 2 箱'), findsOneWidget);
      expect(find.text('已选 1 种 · 共 2 件'), findsOneWidget);

      await tester.tap(find.byKey(const Key('goods-minus-G1@1')));
      await tester.pump();
      expect(find.text('已选 1 种 · 共 1 件'), findsOneWidget);
      expect(find.text('¥36'), findsWidgets);
    });

    testWidgets('数字键盘支持小数、库存拦截和确定入车', (tester) async {
      await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1', singleUnit: true)],
      );

      await tester.tap(find.byKey(const Key('goods-qty-G1@1')));
      await tester.pumpAndSettle();
      expect(find.text('输入数量'), findsOneWidget);
      for (final key in ['1', '2', 'dot', '5']) {
        await tester.tap(find.byKey(Key('quantity-pad-key-$key')));
        await tester.pump();
      }
      await tester.tap(find.byKey(const Key('quantity-pad-key-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 种 · 共 12.50 件'), findsOneWidget);
      expect(find.text('¥450'), findsOneWidget);

      await tester.tap(find.byKey(const Key('goods-qty-G1@1')));
      await tester.pumpAndSettle();
      for (final key in ['9', '9', '9']) {
        await tester.tap(find.byKey(Key('quantity-pad-key-$key')));
        await tester.pump();
      }
      await tester.tap(find.byKey(const Key('quantity-pad-key-confirm')));
      await tester.pump();
      expect(find.byKey(const Key('quantity-pad-error')), findsOneWidget);
      expect(find.text('输入数量'), findsOneWidget);

      await tester.tap(find.byKey(const Key('quantity-pad-key-clear')));
      await tester.tap(find.byKey(const Key('quantity-pad-key-2')));
      await tester.tap(find.byKey(const Key('quantity-pad-key-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 种 · 共 2 件'), findsOneWidget);
      expect(find.text('¥72'), findsOneWidget);
    });

    testWidgets('规格弹层数量也能用数字键盘输入', (tester) async {
      await pumpGoodsPage(tester, goodsRecords: [goodsRow('G1')]);
      await tester.tap(find.byKey(const Key('goods-spec-G1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('goods-spec-qty-G1@2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quantity-pad-key-3')));
      await tester.tap(find.byKey(const Key('quantity-pad-key-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('已选 3 件 · ¥4.50'), findsOneWidget);
    });

    testWidgets('多单位按基本单位合计验库存，边界可入车且自身不重复扣减', (tester) async {
      await pumpGoodsPage(
        tester,
        goodsRecords: [
          goodsRow(
            'G1',
            availableQty: '39.625',
            baseAvailableQty: '951',
            bottleAvailableQty: '951',
          ),
        ],
      );
      await tester.tap(find.byKey(const Key('goods-spec-G1')));
      await tester.pumpAndSettle();

      Future<void> input(String unitKey, String qty) async {
        await tester.tap(find.byKey(Key(unitKey)));
        await tester.pumpAndSettle();
        for (final digit in qty.split('')) {
          await tester.tap(find.byKey(Key('quantity-pad-key-$digit')));
          await tester.pump();
        }
        await tester.tap(find.byKey(const Key('quantity-pad-key-confirm')));
        await tester.pump();
      }

      await input('goods-spec-qty-G1@1', '39');
      await tester.pumpAndSettle();
      expect(OrderSession.instance.lineOf('G1', 1)!.qty, 39);

      // 39 箱已占 936 瓶，只剩 15 瓶；旧逻辑只看瓶自身库存会错误接受 16。
      await input('goods-spec-qty-G1@2', '16');
      expect(find.byKey(const Key('quantity-pad-error')), findsOneWidget);
      expect(find.text('库存不足，最多 15 瓶'), findsOneWidget);
      expect(OrderSession.instance.lineOf('G1', 2), isNull);

      await tester.tap(find.byKey(const Key('quantity-pad-key-clear')));
      await tester.tap(find.byKey(const Key('quantity-pad-key-1')));
      await tester.tap(find.byKey(const Key('quantity-pad-key-5')));
      await tester.tap(find.byKey(const Key('quantity-pad-key-confirm')));
      await tester.pumpAndSettle();
      expect(OrderSession.instance.lineOf('G1', 2)!.qty, 15);

      // 编辑当前单位时只扣其他单位，不能因已有 15 瓶而把上限再减成 0。
      await input('goods-spec-qty-G1@2', '15');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('quantity-pad-error')), findsNothing);
      expect(OrderSession.instance.lineOf('G1', 2)!.qty, 15);

      await tester.tap(find.byKey(const Key('goods-spec-plus-G1@2')));
      await tester.pump();
      final stockToast = find.text('库存不足，最多 15 瓶');
      expect(stockToast, findsOneWidget);
      // 规格弹层是独立模态路由：提示必须渲染在弹层层级内，
      // 否则只挂在被遮罩的页面 Scaffold 上，控件树存在但用户看不到。
      expect(
        find.ancestor(of: stockToast, matching: find.byType(BottomSheet)),
        findsOneWidget,
      );
      final sheetRect = tester.getRect(find.byType(BottomSheet));
      final toastRect = tester.getRect(
        find.byKey(const Key('goods-spec-stock-toast')),
      );
      // 不能为了显示提示把原本自适应高度的规格弹层撑成全屏。
      expect(sheetRect.top, greaterThan(0));
      expect(sheetRect.contains(toastRect.center), isTrue);
      expect(OrderSession.instance.lineOf('G1', 2)!.qty, 15);

      await tester.pump(const Duration(seconds: 2));
      expect(find.byKey(const Key('goods-spec-stock-toast')), findsNothing);
    });

    testWidgets('草稿恢复同样拦截多单位合计超库明细', (tester) async {
      OrderSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        initialDetails: const [
          DraftDetail(goodsCode: 'G1', unitLevel: 1, qty: 39),
          DraftDetail(goodsCode: 'G1', unitLevel: 2, qty: 16),
        ],
      );
      await pumpGoodsPage(
        tester,
        goodsRecords: [
          goodsRow(
            'G1',
            availableQty: '39.625',
            baseAvailableQty: '951',
            bottleAvailableQty: '951',
          ),
        ],
      );

      expect(OrderSession.instance.lineOf('G1', 1)!.qty, 39);
      expect(OrderSession.instance.lineOf('G1', 2), isNull);
      expect(find.byKey(const Key('goods-resume-skipped')), findsOneWidget);
      expect(find.textContaining('无定价或超库存'), findsOneWidget);
    });

    testWidgets('大额改单按可用加原单锁定量恢复完整明细', (tester) async {
      OrderSession.instance.startEdit(
        OrderDetail.fromJson({
          'orderNo': 'SO-EDIT-LOCK',
          'customerCode': 'C1',
          'customerName': '张记便利店',
          'status': 'PENDING',
          'details': [
            {
              'goodsCode': 'G1',
              'goodsName': '农夫山泉 550ml*24',
              'unitName': '箱',
              'unitLevel': 1,
              'qty': 39,
              'convertQty': 24,
              'baseQty': 936,
            },
          ],
        }),
      );
      await pumpGoodsPage(
        tester,
        goodsRecords: [
          goodsRow(
            'G1',
            availableQty: '${13 / 24}',
            baseAvailableQty: '13',
            bottleAvailableQty: '13',
          ),
        ],
      );
      expect(OrderSession.instance.lineOf('G1', 1)!.qty, 39);
      expect(find.byKey(const Key('goods-resume-skipped')), findsNothing);
      expect(find.text('已选 1 种 · 共 39 件'), findsOneWidget);
    });

    testWidgets('商品扫码入口用 HID/手工条码发起真实筛选', (tester) async {
      final adapter = await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1')],
        extra: [
          goodsPageJson(records: [goodsRow('G1')]),
        ],
      );
      await tester.tap(find.byKey(const Key('goods-scan')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('barcode-scan-input')),
        '6900101',
      );
      await tester.tap(find.byKey(const Key('barcode-scan-submit')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.path, '/sales/app/goods/page');
      final filters = adapter.requests.last.body['filters'] as Map;
      expect(filters['keyword'], '6900101');
      expect(find.text('扫描商品条码'), findsNothing);
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
    });

    testWidgets('品牌弹层多选后提交 brandNames 真实筛选', (tester) async {
      final adapter = await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1')],
        extra: [
          goodsPageJson(records: [goodsRow('G1')]),
        ],
      );
      await tester.tap(find.byKey(const Key('goods-brand-chip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('goods-brand-option-农夫山泉')));
      await tester.tap(find.byKey(const Key('goods-brand-option-可口可乐')));
      await tester.tap(find.byKey(const Key('goods-brand-apply')));
      await tester.pumpAndSettle();
      final filters = adapter.requests.last.body['filters'] as Map;
      expect(filters['brandNames'], containsAll(['农夫山泉', '可口可乐']));
      expect(filters.containsKey('brandName'), isFalse);
      expect(find.text('品牌 · 2 项'), findsOneWidget);
    });

    testWidgets('价格/库存脱敏显示 — 且不可下单', (tester) async {
      await pumpGoodsPage(tester, goodsRecords: [goodsRow('G9', masked: true)]);

      expect(find.text('¥—'), findsWidgets);
      expect(find.text('库存 —'), findsOneWidget);
      expect(find.text('无定价 · 不可下单'), findsOneWidget);
      expect(find.byKey(const Key('goods-plus-G9@1')), findsNothing);
    });

    testWidgets('库存分段由服务端筛选并采用服务端分页总数', (tester) async {
      final adapter = await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1')],
        extra: [
          goodsPageJson(
            records: [
              goodsRow('G1'),
              goodsRow('G2', name: '可口可乐 330ml*24', availableQty: '0'),
            ],
            total: 2,
          ),
          goodsPageJson(
            records: [goodsRow('G2', name: '可口可乐 330ml*24', availableQty: '0')],
          ),
        ],
      );

      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(find.text('可口可乐 330ml*24'), findsNothing);
      expect(find.text('共 1 个商品 · 按最近订单排序'), findsOneWidget);
      var filters = adapter.requests.last.body['filters'] as Map;
      expect(filters['inStock'], isTrue);

      await tester.tap(find.byKey(const Key('goods-stock-ALL')));
      await tester.pumpAndSettle();
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(find.text('可口可乐 330ml*24'), findsOneWidget);
      expect(find.text('共 2 个商品 · 按最近订单排序'), findsOneWidget);
      filters = adapter.requests.last.body['filters'] as Map;
      expect(filters.containsKey('inStock'), isFalse);
      // 分段按钮本身也叫「无库存」，徽标断言限定在商品卡内。
      expect(
        find.descendant(
          of: find.byKey(const Key('goods-card-G2')),
          matching: find.text('无库存'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('goods-stock-NO')));
      await tester.pumpAndSettle();
      expect(find.text('农夫山泉 550ml*24'), findsNothing);
      expect(find.text('可口可乐 330ml*24'), findsOneWidget);
      expect(find.text('共 1 个商品 · 按最近订单排序'), findsOneWidget);
      filters = adapter.requests.last.body['filters'] as Map;
      expect(filters['inStock'], isFalse);
    });

    testWidgets('首屏失败可重试', (tester) async {
      final adapter = _RecordingAdapter([
        filtersJson(),
        DioException(
          requestOptions: RequestOptions(path: '/sales/app/goods/page'),
          type: DioExceptionType.unknown,
          message: '测试网络异常',
        ),
        goodsPageJson(records: [goodsRow('G1')]),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderGoodsPage(service: GoodsService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('测试网络异常'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
    });

    testWidgets('选规格面板：多单位步进并联动购物车', (tester) async {
      await pumpGoodsPage(tester, goodsRecords: [goodsRow('G1')]);

      // 多单位商品显示「选规格」而非行内步进
      expect(find.text('选规格'), findsOneWidget);
      expect(find.byKey(const Key('goods-plus-G1@1')), findsNothing);

      await tester.tap(find.byKey(const Key('goods-spec-G1')));
      await tester.pumpAndSettle();
      expect(find.text('选择规格'), findsOneWidget);
      expect(find.byKey(const Key('goods-spec-G1-1')), findsOneWidget);
      expect(find.byKey(const Key('goods-spec-G1-2')), findsOneWidget);

      await tester.tap(find.byKey(const Key('goods-spec-plus-G1@2')));
      await tester.pump();
      expect(find.text('已选 1 件 · ¥1.50'), findsOneWidget);
      await tester.tap(find.byKey(const Key('goods-spec-plus-G1@1')));
      await tester.pump();
      expect(find.text('已选 2 件 · ¥37.50'), findsOneWidget);

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 种 · 共 2 件'), findsOneWidget);
      expect(find.text('¥37.50'), findsOneWidget);
      // 已选后按钮文案变为「已选 2 · 改规格」
      expect(find.text('已选 2 · 改规格'), findsOneWidget);
    });

    testWidgets('最近成交价弹层：展示数据与空态', (tester) async {
      final adapter = _RecordingAdapter([
        filtersJson(),
        goodsPageJson(records: [goodsRow('G1')]),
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
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderGoodsPage(service: GoodsService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('goods-price-G1')));
      await tester.pumpAndSettle();
      expect(find.text('最近成交价'), findsOneWidget);
      expect(find.text('2026-10-30'), findsOneWidget);
      // 卡片价格按钮也是 ¥36：限定在弹层行内
      expect(
        find.descendant(
          of: find.byKey(const Key('goods-rp-row-0')),
          matching: find.text('¥36'),
        ),
        findsOneWidget,
      );
      expect(adapter.requests.last.path, '/sales/app/goods/recent-prices');
      expect(adapter.requests.last.body['goodsCode'], 'G1');

      await tester.tap(find.byKey(const Key('goods-rp-close')));
      await tester.pumpAndSettle();

      // 空态：第二次 pumpWidget 的同构树保留页面 State（不会重新加载
      // 筛选/商品），弹层重开只发最近价请求 → 只预置一个空列表响应。
      final adapter2 = _RecordingAdapter([<Object>[]]);
      ApiService.instance.dio.httpClientAdapter = adapter2;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderGoodsPage(service: GoodsService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('goods-price-G1')));
      await tester.pumpAndSettle();
      expect(find.text('暂无最近成交价'), findsOneWidget);
    });

    testWidgets('二级分类可折叠，父类筛选覆盖后代并显示真实销退标识', (tester) async {
      final adapter = await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1')],
        filters: const {
          'categories': ['饮料', '包装水', '茶饮果汁'],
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
        },
        extra: [
          goodsPageJson(records: [goodsRow('G1')]),
        ],
      );

      expect(find.byKey(const Key('goods-tree-node-CAT-包装水')), findsOneWidget);
      expect(find.byKey(const Key('goods-sold-G1')), findsOneWidget);
      expect(find.byKey(const Key('goods-returned-G1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('goods-tree-node-CAT-饮料')));
      await tester.pumpAndSettle();
      final filters = adapter.requests.last.body['filters'] as Map;
      expect(filters['categoryNames'], ['饮料', '包装水', '茶饮果汁']);
      expect(filters.containsKey('categoryName'), isFalse);

      await tester.tap(find.byKey(const Key('goods-tree-node-CAT-饮料')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('goods-tree-node-CAT-包装水')), findsNothing);
    });

    testWidgets('常购/分类筛选重发请求', (tester) async {
      // 常购与分类切换都会重发商品分页请求 → 预置两份追加响应
      final adapter = await pumpGoodsPage(
        tester,
        goodsRecords: [goodsRow('G1')],
        extra: [
          goodsPageJson(records: [goodsRow('G1')]),
          goodsPageJson(records: [goodsRow('G1')]),
        ],
      );

      await tester.tap(find.byKey(const Key('goods-favorite-chip')));
      await tester.pumpAndSettle();
      final favFilters = adapter.requests.last.body['filters'] as Map;
      expect(favFilters['favoriteOnly'], true);

      await tester.tap(find.byKey(const Key('goods-tree-node-CAT-饮料')));
      await tester.pumpAndSettle();
      final catFilters = adapter.requests.last.body['filters'] as Map;
      expect(catFilters['categoryName'], '饮料');
      expect(catFilters.containsKey('favoriteOnly'), isFalse);
    });
  });

  group('确认单页', () {
    late HttpClientAdapter originalAdapter;

    setUp(() {
      originalAdapter = ApiService.instance.dio.httpClientAdapter;
      SharedPreferences.setMockInitialValues({});
      OrderSession.instance.start(
        customerCode: 'C1',
        customerName: '张记便利店',
        customerLevel: 'A',
        warehouse: '华东中心仓',
      );
      OrderSession.instance.add(_goods, _goods.mainUnit, 2);
    });

    tearDown(() async {
      await OrderSession.instance.complete();
      ApiService.instance.dio.httpClientAdapter = originalAdapter;
    });

    GoRouter miniRouter() => GoRouter(
      initialLocation: '/order/confirm',
      routes: [
        GoRoute(
          path: '/order/confirm',
          builder: (context, state) => const OrderConfirmPage(),
        ),
        GoRoute(
          path: '/order/goods',
          builder: (context, state) =>
              const Scaffold(body: Center(child: Text('选品页占位'))),
        ),
        GoRoute(
          path: '/order/done',
          builder: (context, state) =>
              OrderSuccessPage(result: state.extra as OrderCreateResult?),
        ),
        GoRoute(
          path: '/orders/:orderKey',
          builder: (context, state) => Scaffold(
            body: Center(
              child: Text('订单详情 ${state.pathParameters['orderKey']}'),
            ),
          ),
        ),
      ],
    );

    Future<_RecordingAdapter> pumpConfirm(
      WidgetTester tester, {
      required List<Object> responses,
      Map<String, dynamic>? customerDetail,
    }) async {
      final adapter = _RecordingAdapter([
        customerDetail ?? detailJson(),
        ...responses,
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp.router(theme: SalesTheme.light, routerConfig: miniRouter()),
      );
      await tester.pumpAndSettle();
      return adapter;
    }

    testWidgets('渲染明细/金额/结算信息，切换配送方式', (tester) async {
      await pumpConfirm(tester, responses: []);

      // 客户卡：信用/账期来自真实详情接口
      expect(find.text('C1 · 可用信用 ¥11,400 · 账期 · 月结 30 天'), findsOneWidget);
      expect(find.text('收货地址'), findsOneWidget);
      expect(find.text('城东老街 12 号'), findsOneWidget);
      // 商品明细：行内单价×数量与右侧小计（无 ¥ 前缀）
      expect(find.text('商品明细 · 1 项'), findsOneWidget);
      expect(find.text('¥36 × 2 箱'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('order-confirm-line-G1@1')),
          matching: find.text('72'),
        ),
        findsOneWidget,
      );
      // 低于最低售价警告
      expect(find.textContaining('提交需主管授权'), findsOneWidget);
      // 底栏合计
      expect(
        tester.widget<Text>(find.byKey(const Key('order-confirm-total'))).data,
        '¥72.00',
      );

      // 切换自提
      await tester.tap(
        find.byKey(const Key('order-confirm-delivery-SELF_PICKUP')),
      );
      await tester.pump();
      expect(find.text('提货仓'), findsOneWidget);
      expect(find.textContaining('到仓提货'), findsOneWidget);
      expect(OrderSession.instance.deliveryType, 'SELF_PICKUP');

      // 滚动到结算信息/金额卡（备注输入框自带 Scrollable，按列表 key 定位）
      await tester.dragUntilVisible(
        find.text('含税合计'),
        find.byKey(const Key('order-confirm-scroll')),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(find.text('账期 · 月结 30 天'), findsOneWidget);
      expect(find.text('发货仓库'), findsOneWidget);
      expect(find.text('华东中心仓'), findsOneWidget);
      expect(find.text('商品金额'), findsOneWidget);
    });

    testWidgets('主档地址为空时展示默认地址簿完整地址', (tester) async {
      await pumpConfirm(
        tester,
        responses: [],
        customerDetail: {
          ...detailJson(),
          'shippingAddress': '',
          'addressDetail': '',
          'addresses': [
            {
              'addressId': 'ADDR1',
              'province': '上海市',
              'city': '上海市',
              'district': '黄浦区',
              'detailAddress': '联调路 1 号',
              'isDefault': true,
            },
          ],
        },
      );

      expect(find.text('上海市上海市黄浦区联调路 1 号'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('order-confirm-customer')),
          matching: find.text('—'),
        ),
        findsNothing,
      );
    });

    testWidgets('提交成功 → 成功页展示服务端数据，会话与草稿清空', (tester) async {
      final rid = OrderSession.instance.clientRequestId!;
      final adapter = await pumpConfirm(
        tester,
        responses: [createResultJson()],
      );

      await tester.tap(find.text('提交订单'));
      await tester.pumpAndSettle();

      // 成功页：服务端权威数据
      expect(find.text('订单已提交'), findsOneWidget);
      expect(find.text('SO20261030099'), findsOneWidget);
      expect(find.text('¥1,465.00'), findsOneWidget);
      expect(find.text('物流配送'), findsOneWidget);
      expect(find.text('华东中心仓'), findsOneWidget);

      // 请求：幂等键 + 明细载荷
      expect(adapter.requests.last.path, '/sales/app/order/create');
      expect(adapter.requests.last.body['clientRequestId'], rid);
      expect(adapter.requests.last.body['details'], [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);

      // 会话与草稿清空
      expect(OrderSession.instance.active, isFalse);
      expect(OrderDraftStore.instance.current, isNull);

      // 查看订单已进入真实详情切片
      expect(
        tester
            .widget<AppButton>(find.widgetWithText(AppButton, '查看订单'))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('NEED_APPROVAL：授权框 → 同键重放成功，密码仅当次内存', (tester) async {
      final rid = OrderSession.instance.clientRequestId!;
      final adapter = await pumpConfirm(
        tester,
        responses: [
          _badResponse({
            'code': 'NEED_APPROVAL',
            'message': '成交价低于最低售价，需要主管授权',
            'data': {'approvalType': 'LOW_PRICE', 'bizNo': 'SO20261030088'},
          }),
          createResultJson(),
        ],
      );

      await tester.tap(find.text('提交订单'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-approval-dialog')), findsOneWidget);
      // 页面低定价警示卡也含「低于最低售价」：限定在弹窗内
      expect(
        find.descendant(
          of: find.byKey(const Key('order-approval-dialog')),
          matching: find.textContaining('低于最低售价'),
        ),
        findsOneWidget,
      );

      // 未填账号密码：拦截并提示
      await tester.tap(find.byKey(const Key('order-approval-confirm')));
      await tester.pump();
      expect(find.text('账号与密码均必填'), findsOneWidget);

      // 填写后授权提交 → 同键重放
      await tester.enterText(
        find.byKey(const Key('order-approval-account')),
        'zg1',
      );
      await tester.enterText(
        find.byKey(const Key('order-approval-password')),
        'pwd123',
      );
      await tester.tap(find.byKey(const Key('order-approval-confirm')));
      await tester.pumpAndSettle();

      expect(find.text('订单已提交'), findsOneWidget);
      expect(find.text('SO20261030099'), findsOneWidget);

      // 两次请求同一幂等键；授权字段仅第二次携带
      expect(adapter.requests[1].body['clientRequestId'], rid);
      expect(adapter.requests[1].body.containsKey('approverAccount'), isFalse);
      expect(adapter.requests[2].body['clientRequestId'], rid);
      expect(adapter.requests[2].body['approverAccount'], 'zg1');
      expect(adapter.requests[2].body['approverPassword'], 'pwd123');

      // 密码不入草稿：提交成功后草稿整体清空
      expect(OrderDraftStore.instance.current, isNull);
      // 草稿内容也绝不含授权字段
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(OrderDraftStore.key);
      expect(raw, isNull);
    });

    testWidgets('授权取消：不提交、停留确认页', (tester) async {
      final adapter = await pumpConfirm(
        tester,
        responses: [
          _badResponse({
            'code': 'NEED_APPROVAL',
            'message': '需要主管授权',
            'data': {'approvalType': 'LOW_PRICE', 'bizNo': 'SO20261030088'},
          }),
        ],
      );

      await tester.tap(find.text('提交订单'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-approval-cancel')));
      await tester.pumpAndSettle();

      expect(find.text('确认订单'), findsOneWidget);
      expect(adapter.requests, hasLength(2)); // detail + 一次 create
      expect(OrderSession.instance.active, isTrue);
    });

    testWidgets('库存不足失败：错误横幅可重试，不跳成功页', (tester) async {
      final rid = OrderSession.instance.clientRequestId!;
      final adapter = await pumpConfirm(
        tester,
        responses: [
          _badResponse({
            'code': 'INSUFFICIENT_STOCK',
            'message': '库存不足，最多 0 箱',
          }),
          createResultJson(),
        ],
      );

      await tester.tap(find.text('提交订单'));
      await tester.pumpAndSettle();

      // 错误横幅在列表底部（懒构建），先滚动到可见
      await tester.dragUntilVisible(
        find.byKey(const Key('order-confirm-error')),
        find.byKey(const Key('order-confirm-scroll')),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      expect(find.text('库存不足，最多 0 箱'), findsOneWidget);
      expect(find.byKey(const Key('order-confirm-error')), findsOneWidget);
      expect(find.text('订单已提交'), findsNothing);
      // 会话与草稿保留：幂等键不变，可安全重试
      expect(OrderSession.instance.active, isTrue);
      expect(OrderSession.instance.clientRequestId, rid);
      expect(OrderDraftStore.instance.current?.clientRequestId, rid);

      // 重试同键成功
      await tester.tap(find.byKey(const Key('order-confirm-retry')));
      await tester.pumpAndSettle();
      expect(find.text('订单已提交'), findsOneWidget);
      expect(adapter.requests[1].body['clientRequestId'], rid);
      expect(adapter.requests[2].body['clientRequestId'], rid);
    });

    testWidgets('幂等拒绝（内容不一致）：不伪报成功，保留草稿并引导核对', (tester) async {
      final adapter = await pumpConfirm(
        tester,
        responses: [
          _badResponse({
            'code': 'IDEMPOTENT_CONFLICT',
            'message': '相同 clientRequestId 的请求内容不一致',
          }),
        ],
      );

      await tester.tap(find.text('提交订单'));
      await tester.pumpAndSettle();

      expect(find.textContaining('不代表订单已提交成功'), findsOneWidget);
      expect(find.text('订单已提交'), findsNothing);
      expect(OrderSession.instance.active, isTrue);
      expect(OrderDraftStore.instance.current, isNotNull);
      expect(find.text('查看我的单据'), findsOneWidget);
      expect(adapter.requests, hasLength(2));
    });

    testWidgets('编辑模式：提交走 update 编辑原单而非 create，成功后回原单详情', (tester) async {
      // 详情页改单入口 startEdit 后进入选品/确认：会话处于编辑模式
      // （明细在选品页重新取价加购，此处直接模拟确认页状态）。
      OrderSession.instance.startEdit(
        OrderDetail.fromJson({
          'orderNo': 'SO20261030012',
          'customerCode': 'C1',
          'customerName': '张记便利店',
          'status': 'PENDING',
          'deliveryType': 'SELF_PICKUP',
          'remark': '改数量',
          'details': [
            {
              'goodsCode': 'G1',
              'goodsName': '农夫山泉 550ml*24',
              'unitName': '箱',
              'unitLevel': 1,
              'qty': '2',
              'price': '36.00',
              'amount': '72.00',
            },
          ],
        }),
        warehouse: '华东中心仓',
      );
      OrderSession.instance.add(_goods, _goods.mainUnit, 2);
      final rid = OrderSession.instance.clientRequestId!;
      expect(OrderSession.instance.editing, isTrue);
      expect(OrderSession.instance.editOrderKey, 'SO20261030012');

      final adapter = await pumpConfirm(
        tester,
        responses: [updateResultJson()],
      );

      // 编辑 UI：标题、原单横幅、提交按钮
      expect(find.text('确认修改'), findsOneWidget);
      expect(
        find.byKey(const Key('order-confirm-editing-banner')),
        findsOneWidget,
      );
      expect(find.textContaining('正在修改订单 SO20261030012'), findsOneWidget);
      expect(find.text('提交修改'), findsOneWidget);

      await tester.tap(find.text('提交修改'));
      await tester.pumpAndSettle();

      // 提交到 update 而不是 create：原单键 + 幂等键 + 明细
      final update = adapter.requests.last;
      expect(update.path, '/sales/app/order/update');
      expect(update.body['orderId'], 'SO20261030012');
      expect(update.body['clientRequestId'], rid);
      expect(update.body['customerCode'], 'C1');
      expect(update.body['deliveryType'], 'SELF_PICKUP');
      expect(update.body['remark'], '改数量');
      expect(update.body['details'], [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);
      expect(
        adapter.requests.where((r) => r.path == '/sales/app/order/create'),
        isEmpty,
      );

      // 成功后回到原单详情（占位路由）；会话与编辑态清空，改单草稿不落盘
      expect(find.text('订单详情 SO20261030012'), findsOneWidget);
      expect(OrderSession.instance.active, isFalse);
      expect(OrderSession.instance.editing, isFalse);
      expect(OrderSession.instance.editOrderKey, isNull);
      expect(OrderDraftStore.instance.current, isNull);
    });
  });

  group('成功页', () {
    testWidgets('渲染服务端数据，查看订单可进入真实详情', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderSuccessPage(
            result: OrderCreateResult.fromJson(createResultJson()),
          ),
        ),
      );
      expect(find.text('订单已提交'), findsOneWidget);
      expect(find.text('SO20261030099'), findsOneWidget);
      expect(find.text('张记便利店'), findsOneWidget);
      expect(find.text('物流配送'), findsOneWidget);
      expect(find.text('华东中心仓'), findsOneWidget);
      expect(find.text('¥1,465.00'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.widgetWithText(AppButton, '查看订单'))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('服务端金额脱敏显示 —', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderSuccessPage(
            result: OrderCreateResult.fromJson({
              ...createResultJson(),
              'amount': null,
            }),
          ),
        ),
      );
      expect(find.text('¥—'), findsOneWidget);
    });
  });

  group('路由集成', () {
    late HttpClientAdapter originalAdapter;

    setUp(() => originalAdapter = ApiService.instance.dio.httpClientAdapter);
    tearDown(() async {
      await OrderSession.instance.complete();
      ApiService.instance.dio.httpClientAdapter = originalAdapter;
    });

    String buildToken({String appType = 'SALES_APP'}) {
      String enc(Object o) =>
          base64UrlEncode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
      final header = enc({'alg': 'HS256'});
      final payload = enc({
        'userId': 'u1',
        'username': 'yg1024',
        'appType': appType,
        'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      });
      return '$header.$payload.sig';
    }

    Future<void> seedLoggedIn() async {
      final session = SalesSession(
        user: const SalesUser(
          userId: 'u1',
          username: 'yg1024',
          displayName: '张建国',
          employeeId: 'emp7',
          employeeCode: 'YG1024',
          roleCodes: ['SALESMAN'],
          primaryRoleCode: 'SALESMAN',
          roleName: '业务员',
          warehouseId: 'wh1',
          warehouseCode: 'WH001',
          warehouseName: '华东中心仓',
          regionName: '城东片区',
          mustChangePwd: false,
        ),
        warehouses: const [
          WarehouseOption(
            warehouseId: 'wh1',
            warehouseCode: 'WH001',
            warehouseName: '华东中心仓',
            isPrimary: true,
          ),
        ],
        superAdmin: false,
      );
      SharedPreferences.setMockInitialValues({
        AppConfig.tokenKey: buildToken(),
        AppConfig.sessionKey: session.encode(),
      });
      await AuthService.instance.restore();
    }

    testWidgets('开单 Tab 全流程：选客户 → 选品加购 → 确认 → 提交成功', (tester) async {
      await seedLoggedIn();
      // 请求顺序：工作台(dashboard,最近订单,今日计划,未读数)
      // → 开单Tab(全部客户,最近开单) → 选品(filters,goods) → 确认(detail) → 提交(create)
      final adapter = _RecordingAdapter([
        <String, dynamic>{}, // dashboard 允许全缺省
        <String, dynamic>{}, // 最近订单
        <String, dynamic>{}, // 今日计划
        <String, dynamic>{}, // 未读数
        pageResponse([customerRow('C1')], total: 1),
        pageResponse([customerRow('C1')], total: 1),
        filtersJson(),
        goodsPageJson(records: [goodsRow('G1', singleUnit: true)]),
        detailJson(),
        createResultJson(),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await tester.pumpWidget(const SalesApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // 进入开单 Tab：最近开单 + 全部客户
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('sales-tabbar')),
          matching: find.text('开单'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('最近开单'), findsOneWidget);
      expect(find.text('华东中心仓'), findsOneWidget);
      // 最近开单 + 全部客户 各一行
      expect(find.text('张记便利店'), findsNWidgets(2));

      // 选客户 → 选品页（最近开单与全部客户同键，取第一个）
      await tester.tap(find.byKey(const Key('order-customer-C1')).first);
      await tester.pumpAndSettle();
      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(find.text('库存 62 箱'), findsOneWidget);
      final rid = OrderSession.instance.clientRequestId!;
      expect(rid, isNotEmpty);

      // 加购 2 箱 → 去结算
      await tester.tap(find.byKey(const Key('goods-plus-G1@1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('goods-plus-G1@1')));
      await tester.pump();
      expect(find.text('已选 1 种 · 共 2 件'), findsOneWidget);
      await tester.tap(find.text('去结算'));
      await tester.pumpAndSettle();

      // 确认单：真实信用/账期 + 金额预览
      expect(find.text('确认订单'), findsOneWidget);
      expect(find.text('¥36 × 2 箱'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('order-confirm-total'))).data,
        '¥72.00',
      );

      // 提交 → 成功页
      await tester.tap(find.text('提交订单'));
      await tester.pumpAndSettle();
      expect(find.text('订单已提交'), findsOneWidget);
      expect(find.text('SO20261030099'), findsOneWidget);

      // 服务端收到幂等键与真实载荷
      final create = adapter.requests.last;
      expect(create.path, '/sales/app/order/create');
      expect(create.body['clientRequestId'], rid);
      expect(create.body['customerCode'], 'C1');
      expect(create.body['deliveryType'], 'DELIVERY');
      expect(create.body['details'], [
        {'goodsCode': 'G1', 'unitLevel': 1, 'qty': 2},
      ]);
      expect(OrderSession.instance.active, isFalse);
      expect(OrderDraftStore.instance.current, isNull);

      // 全局 appRouter 单例的 location 会跨测试保留（同一 isolate 内），
      // 树还在时先回 /home，否则下一个测试再 pump SalesApp 会落在
      // /order/goods（无 TabBar 壳），导致找不到「客户」tab。
      appRouter.go('/home');
      await tester.pumpAndSettle();
    });

    testWidgets('客户 360 开单入口 → 选品页（会话已建）', (tester) async {
      await seedLoggedIn();
      final adapter = _RecordingAdapter([
        <String, dynamic>{}, // dashboard
        <String, dynamic>{}, // 最近订单
        <String, dynamic>{}, // 今日计划
        <String, dynamic>{}, // 未读数
        pageResponse([customerRow('C1')], total: 1), // 客户列表
        detailJson(), // 客户 360
        filtersJson(), // 选品
        goodsPageJson(records: [goodsRow('G1')]),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;

      await tester.pumpWidget(const SalesApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('sales-tabbar')),
          matching: find.text('客户'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('customer-row-C1')));
      await tester.pumpAndSettle();

      // 开单快捷入口已启用：点击进入选品页
      await tester.ensureVisible(find.byKey(const Key('customer-quick-order')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('customer-quick-order')));
      await tester.pumpAndSettle();

      expect(find.text('农夫山泉 550ml*24'), findsOneWidget);
      expect(OrderSession.instance.active, isTrue);
      expect(OrderSession.instance.customerCode, 'C1');
      expect(OrderSession.instance.customerName, '张记便利店');
      expect(adapter.requests.last.path, '/sales/app/goods/page');
    });

    testWidgets('开单 Tab 草稿横幅：继续/放弃', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await OrderDraftStore.instance.loadFromDisk();
      OrderSession.instance.start(customerCode: 'C1', customerName: '张记便利店');
      OrderSession.instance.add(_goods, _goods.mainUnit, 2);
      expect(OrderDraftStore.instance.current, isNotNull);

      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1')], total: 1),
        pageResponse([customerRow('C1')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderPage(service: CustomerService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();

      // 草稿横幅：提示继续开单（保留幂等键）
      expect(find.byKey(const Key('order-draft-banner')), findsOneWidget);
      expect(find.textContaining('有未提交的开单草稿 · 张记便利店'), findsOneWidget);

      // 放弃：清会话与草稿，横幅消失
      await tester.tap(find.byKey(const Key('order-draft-discard')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-draft-banner')), findsNothing);
      expect(OrderDraftStore.instance.current, isNull);
      expect(OrderSession.instance.active, isFalse);
    });

    testWidgets('开单客户扫码入口用真实客户编码查询', (tester) async {
      final adapter = _RecordingAdapter([
        pageResponse([customerRow('C1')], total: 1),
        pageResponse([customerRow('C1')], total: 1),
        pageResponse([customerRow('C1')], total: 1),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: OrderPage(service: CustomerService(ApiService.instance)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-scan')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('barcode-scan-input')), 'C1');
      await tester.tap(find.byKey(const Key('barcode-scan-submit')));
      await tester.pumpAndSettle();
      expect(adapter.requests.last.path, '/sales/app/customer/page');
      final filters = adapter.requests.last.body['filters'] as Map;
      expect(filters['keyword'], 'C1');
      expect(find.text('扫描客户码'), findsNothing);
      expect(find.byKey(const Key('order-customer-C1')), findsOneWidget);
    });
  });
}

// ---------- 响应构造 ----------

Map<String, dynamic> filtersJson() => {
  'categories': ['饮料'],
  'brands': ['农夫山泉', '可口可乐'],
};

Map<String, dynamic> goodsRow(
  String code, {
  String name = '农夫山泉 550ml*24',
  bool masked = false,
  String? availableQty,
  String? baseAvailableQty,
  String? bottleAvailableQty,
  bool singleUnit = false,
}) => {
  'goodsId': code,
  'goodsCode': code,
  'goodsName': name,
  'spec': '550ml*24',
  'categoryName': '饮料',
  'brandName': '农夫山泉',
  'baseUnit': '瓶',
  'barcode': '69001',
  'taxRate': '13',
  'baseAvailableQty': masked ? null : (baseAvailableQty ?? '1488'),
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
      'availableQty': masked ? null : (availableQty ?? '62'),
    },
    if (!masked && !singleUnit) ...[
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
        'availableQty': bottleAvailableQty ?? '1488',
      },
    ],
  ],
};

Map<String, dynamic> goodsPageJson({
  required List<Map<String, dynamic>> records,
  int pageNo = 1,
  int total = 1,
}) => {'records': records, 'pageNo': pageNo, 'pageSize': 20, 'total': total};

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

Map<String, dynamic> detailJson() => {
  'customerId': 'C1',
  'customerCode': 'C1',
  'customerName': '张记便利店',
  'customerLevel': 'A',
  'addressDetail': '城东老街 12 号',
  'shippingAddress': '城东老街 12 号',
  'settlementType': 'TERM',
  'termType': 'MONTHLY',
  'termDays': 30,
  'creditControlled': true,
  'availableCredit': '11400',
};

Map<String, dynamic> customerRow(String code, {String name = '张记便利店'}) => {
  'customerId': code,
  'customerCode': code,
  'customerName': name,
  'channelType': '流通',
  'contactName': '张老板',
  'mobile': '13800112233',
  'territory': '城东',
  'salesman': '张三',
  'salesmanCode': 'S001',
  'customerLevel': 'A',
  'lastOrderDate': '2026-10-30',
  'monthOrderAmount': '100.00',
  'todayOrdered': true,
  'arBalance': '40.00',
  'overdueAmount': '40.00',
  'distanceKm': '0.4',
  'hasLocation': false,
};

Map<String, dynamic> pageResponse(
  List<Map<String, dynamic>> records, {
  int pageNo = 1,
  required int total,
}) => {
  'records': records,
  'pageNo': pageNo,
  'pageSize': 20,
  'total': total,
  'summary': {
    'all': total,
    'orderedToday': 1,
    'notOrderedToday': total > 0 ? total - 1 : 0,
    'unlocated': total,
  },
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
