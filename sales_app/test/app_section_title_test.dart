import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/widgets/app_section_title.dart';

void main() {
  testWidgets('默认分区标题保留原型左右各 2px 间距', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppSectionTitle('状态时间线'))),
    );

    final padding = tester.widget<Padding>(
      find.ancestor(of: find.text('状态时间线'), matching: find.byType(Padding)).first,
    );
    expect(
      padding.padding.resolve(TextDirection.ltr),
      const EdgeInsets.only(left: 2, right: 2, top: 20, bottom: 8),
    );
  });

  testWidgets('显式间距不被默认样式覆盖', (tester) async {
    const margin = EdgeInsets.only(left: 16, top: 12, bottom: 6);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AppSectionTitle('订单信息', margin: margin)),
      ),
    );

    final padding = tester.widget<Padding>(
      find.ancestor(of: find.text('订单信息'), matching: find.byType(Padding)).first,
    );
    expect(padding.padding.resolve(TextDirection.ltr), margin);
  });
}
