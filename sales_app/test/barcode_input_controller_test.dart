import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/services/barcode_input_controller.dart';
import 'package:sales_app/widgets/barcode_scan_sheet.dart';

void main() {
  group('BarcodeScanBuffer 纯 Dart 缓冲', () {
    test('append + submit：回调一次真实条码并清空缓冲', () {
      final codes = <String>[];
      final cleared = <int>[];
      final buffer = BarcodeScanBuffer(
        onBarcode: codes.add,
        onCleared: () => cleared.add(1),
      );
      buffer.append('690123');
      buffer.append('4567890');
      expect(buffer.hasInput, isTrue);
      expect(buffer.submit(), isTrue);
      expect(codes, ['6901234567890']);
      expect(buffer.hasInput, isFalse);
      expect(cleared.length, 1); // submit 清空只回调一次 onCleared
    });

    test('重复回车：空缓冲 submit 是空操作，不重复回调', () {
      final codes = <String>[];
      final buffer = BarcodeScanBuffer(onBarcode: codes.add);
      buffer.append('ABC123');
      expect(buffer.submit(), isTrue);
      expect(buffer.submit(), isFalse); // 回车后缓冲已空
      expect(buffer.submit(), isFalse);
      expect(codes, ['ABC123']);
    });

    test('清空时序：clear 清空缓冲并回调 onCleared；空缓冲 clear 也回调', () {
      final codes = <String>[];
      var clearedCount = 0;
      final buffer = BarcodeScanBuffer(
        onBarcode: codes.add,
        onCleared: () => clearedCount++,
      );
      buffer.append('ABC');
      buffer.clear();
      expect(buffer.hasInput, isFalse);
      buffer.clear();
      expect(clearedCount, 2);
      expect(codes, isEmpty);
    });

    test('超长输入：视为垃圾输入清空，不回调', () {
      final codes = <String>[];
      var clearedCount = 0;
      final buffer = BarcodeScanBuffer(
        onBarcode: codes.add,
        maxBarcodeLength: 5,
        onCleared: () => clearedCount++,
      );
      buffer.append('123');
      buffer.append('456789'); // 超长
      expect(buffer.hasInput, isFalse);
      expect(clearedCount, 1);
      buffer.append('1');
      buffer.submit();
      expect(codes, ['1']);
    });

    test('sync：整串同步覆盖旧缓冲（删除/中间编辑场景）', () {
      final codes = <String>[];
      final buffer = BarcodeScanBuffer(onBarcode: codes.add);
      buffer.append('ABC');
      buffer.sync('ABX'); // 中间编辑
      expect(buffer.current, 'ABX');
      buffer.sync('');
      expect(buffer.hasInput, isFalse);
    });

    test('onCleared 可重绑（控制器构造后接线）', () {
      final buffer = BarcodeScanBuffer(onBarcode: (_) {});
      var called = false;
      buffer.onCleared = () => called = true;
      buffer.append('X');
      buffer.clear();
      expect(called, isTrue);
    });
  });

  group('BarcodeInputController 控制器', () {
    late BarcodeInputController controller;
    late List<String> codes;

    setUp(() {
      codes = [];
      controller = BarcodeInputController(
        buffer: BarcodeScanBuffer(onBarcode: codes.add),
      );
    });

    /// 先卸载组件树再销毁控制器：避免在已销毁的 FocusManager 上操作焦点。
    Future<void> teardown(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    }

    testWidgets('arm 后 HID 键入 + 回车：回调一次并清空输入框', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: controller)),
        ),
      );
      controller.arm();
      await tester.pump();

      await tester.enterText(find.byType(TextField), '6901234567890');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(codes, ['6901234567890']);
      expect(controller.buffer.hasInput, isFalse);
      expect(controller.textController.text, isEmpty);
      await teardown(tester);
    });

    testWidgets('回车后再次回车：不重复触发', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: controller)),
        ),
      );
      controller.arm();
      await tester.pump();

      await tester.enterText(find.byType(TextField), '6901234567890');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(codes, ['6901234567890']);
      await teardown(tester);
    });

    testWidgets('手工输入 + submit：回调并清空；空缓冲 submit 不回调', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: controller)),
        ),
      );
      controller.arm();
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'MANUAL001');
      expect(controller.submit(), isTrue);
      await tester.pump();

      expect(codes, ['MANUAL001']);
      expect(controller.textController.text, isEmpty);

      expect(controller.submit(), isFalse);
      await tester.pump();
      expect(codes, ['MANUAL001']);
      await teardown(tester);
    });

    testWidgets('未 arm：键入不进入缓冲，普通输入不误触', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: controller)),
        ),
      );
      await tester.pump();
      expect(controller.armed, isFalse);

      await tester.enterText(find.byType(TextField), '12345');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(controller.buffer.hasInput, isFalse);
      expect(codes, isEmpty);
      await teardown(tester);
    });

    testWidgets('arm 时清空时序：先清空缓冲与输入框再抢焦点', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: controller)),
        ),
      );
      controller.arm();
      await tester.pump();

      // 输入残留后再次 arm，残留被清掉
      await tester.enterText(find.byType(TextField), 'STALE');
      controller.arm();
      await tester.pump();
      expect(controller.textController.text, isEmpty);
      expect(controller.buffer.hasInput, isFalse);

      // arm 后焦点在扫码框，键入继续累计
      await tester.enterText(find.byType(TextField), 'FRESH');
      expect(controller.buffer.current, 'FRESH');
      await teardown(tester);
    });

    testWidgets('设备按钮抢焦后显式 submit：保留并提交失焦前的条码', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: controller)),
        ),
      );
      controller.arm();
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'DEVICE001');

      controller.focusNode.unfocus();
      await tester.pump();
      expect(controller.armed, isFalse);
      expect(controller.submit(), isTrue);

      expect(codes, ['DEVICE001']);
      await teardown(tester);
    });

    testWidgets('失焦自动 disarm：扫码框失焦即退出扫码态', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                BarcodeInputField(controller: controller),
                const TextField(),
              ],
            ),
          ),
        ),
      );
      controller.arm();
      await tester.pump();
      expect(controller.armed, isTrue);

      // 点到另一个输入框 → 扫码框失焦 → 自动 disarm 并清空
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      expect(controller.armed, isFalse);
      expect(controller.buffer.hasInput, isFalse);

      // disarm 后键入不再累计
      await tester.enterText(find.byType(TextField).last, 'IGNORED');
      await tester.pump();
      expect(controller.buffer.hasInput, isFalse);
      await teardown(tester);
    });

    testWidgets('超长输入：清空缓冲并联动清空输入框', (tester) async {
      final longController = BarcodeInputController(
        buffer: BarcodeScanBuffer(onBarcode: codes.add, maxBarcodeLength: 8),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BarcodeInputField(controller: longController)),
        ),
      );
      longController.arm();
      await tester.pump();

      await tester.enterText(find.byType(TextField), '01234567890123');
      await tester.pump();
      expect(longController.buffer.hasInput, isFalse);
      expect(longController.textController.text, isEmpty);
      expect(codes, isEmpty);

      await tester.pumpWidget(const SizedBox());
      longController.dispose();
    });
  });

  group('BarcodeScanSheet 弹层', () {
    testWidgets('手工输入后点击查询：按钮抢焦不清空条码并返回原值', (tester) async {
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  result = await BarcodeScanSheet.show(
                    context,
                    title: '扫描商品条码',
                    hintText: '扫描或输入商品/单位条码后回车',
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('barcode-scan-input')),
        'NO-SUCH-BARCODE',
      );
      await tester.tap(find.byKey(const Key('barcode-scan-submit')));
      await tester.pumpAndSettle();

      expect(result, 'NO-SUCH-BARCODE');
      expect(find.byType(BarcodeScanSheet), findsNothing);
    });
  });
}
