import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/mine/mine_page.dart';

/// 个人中心（原型 29）真实入口路由验证：所有业务入口 push 到主线程将要注册的
/// 路由（这里用桩路由证明路径与点击绑定正确），切换仓库用 go。
void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(390, 844);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  });

  testWidgets('个人中心全部入口进入真实路由', (tester) async {
    final router = GoRouter(
      initialLocation: '/mine',
      routes: [
        GoRoute(
          path: '/mine',
          builder: (_, __) => MinePage(statsLoader: () async => [12, 8, 4]),
        ),
        _stub('/orders', '我的单据页'),
        _stub('/receipts', '收款记录页'),
        _stub('/handovers', '交账记录页'),
        _stub('/customer-change/list', '客户档案变更页'),
        _stub('/return/records', '退货记录页'),
        _stub('/visit/records', '拜访记录页'),
        _stub('/profile', '个人资料页'),
        _stub('/accounts', '我的收款账户页'),
        _stub('/message-settings', '消息设置页'),
        _stub('/help', '帮助与反馈页'),
        _stub('/about', '关于页'),
        _stub('/warehouse', '切换仓库页'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: SalesTheme.light, routerConfig: router),
    );
    await tester.pump();

    expect(
      tester.widget<Text>(find.byKey(const Key('mine-stat-value-本月单据'))).data,
      '12',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('mine-stat-value-收款单'))).data,
      '8',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('mine-stat-value-交账单'))).data,
      '4',
    );
    await tester.tap(find.byKey(const Key('mine-stat-本月单据')));
    await tester.pumpAndSettle();
    expect(find.text('我的单据页'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();

    // 退出登录按钮仍在
    await _scrollToEntry(tester, '退出登录');
    expect(find.text('退出登录'), findsOneWidget);

    // 我的业务 + 账户与设置 + 帮助/关于：逐个 push 到桩路由并回退
    final entries = <String, String>{
      '我的单据': '我的单据页',
      '收款记录': '收款记录页',
      '交账记录': '交账记录页',
      '客户档案变更': '客户档案变更页',
      '退货记录': '退货记录页',
      '拜访记录': '拜访记录页',
      '个人资料': '个人资料页',
      '我的收款账户': '我的收款账户页',
      '消息设置': '消息设置页',
      '帮助与反馈': '帮助与反馈页',
      '关于': '关于页',
    };
    for (final entry in entries.entries) {
      await _scrollToEntry(tester, entry.key);
      await tester.tap(find.text(entry.key).last);
      // go_router push 异步生效，需等转场完成再断言
      await tester.pumpAndSettle();
      expect(
        find.text(entry.value),
        findsOneWidget,
        reason: '入口「${entry.key}」应到达 ${entry.value}',
      );
      router.pop();
      await tester.pumpAndSettle();
    }

    // 切换仓库是 go（整栈替换）
    await _scrollToEntry(tester, '切换仓库');
    await tester.tap(find.text('切换仓库').last);
    await tester.pumpAndSettle();
    expect(find.text('切换仓库页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统计失败不伪造 0，点击重试恢复真实数量', (tester) async {
    var failed = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: SalesTheme.light,
        home: MinePage(
          statsLoader: () async {
            if (failed) throw StateError('offline');
            return [3, 2, 1];
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('mine-stats-retry')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('mine-stat-value-本月单据'))).data,
      '—',
    );

    failed = false;
    await tester.tap(find.byKey(const Key('mine-stats-retry')));
    await tester.pump();
    expect(find.byKey(const Key('mine-stats-retry')), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(const Key('mine-stat-value-本月单据'))).data,
      '3',
    );
  });
}

GoRoute _stub(String path, String marker) => GoRoute(
  path: path,
  builder: (_, __) => Scaffold(
    body: Center(child: Text(marker, key: Key('stub-$path'))),
  ),
);

Future<void> _scrollToEntry(WidgetTester tester, String label) async {
  final scrollable = find.byType(Scrollable).first;
  tester.state<ScrollableState>(scrollable).position.jumpTo(0);
  await tester.pump();
  for (var i = 0; i < 20 && find.text(label).evaluate().isEmpty; i++) {
    await tester.drag(scrollable, const Offset(0, -240));
    await tester.pump();
  }
  final target = find.text(label).last;
  expect(target, findsOneWidget, reason: '应能滚动构建并找到「$label」');
  await tester.ensureVisible(target);
  await tester.pump();
}
