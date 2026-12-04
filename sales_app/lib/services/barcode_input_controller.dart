import 'package:flutter/material.dart';

/// 条码输入能力（USB/蓝牙 HID 扫码枪 + 手工输入）。
///
/// 本方案不声称相机扫码：扫码枪本质是键盘输入设备，字符落到焦点输入框后
/// 回车触发查询。控制器只在「扫码态（armed）」下累计键入，普通输入框
/// 打字不会误触；每次查询成功后自动清空输入框与缓冲，重复回车不会
/// 重复触发。

/// 纯 Dart 条码缓冲：不依赖 Flutter Widget，可独立单元测试。
class BarcodeScanBuffer {
  BarcodeScanBuffer({
    required this.onBarcode,
    this.maxBarcodeLength = 64,
    this.onCleared,
  });

  /// 缓冲非空且 [submit] 时回调一次真实条码。
  final void Function(String barcode) onBarcode;

  /// 单条条码最大长度，超长视为垃圾输入并清空。
  final int maxBarcodeLength;

  void Function()? onCleared;

  String _buffer = '';

  bool get hasInput => _buffer.isNotEmpty;

  String get current => _buffer;

  /// 追加键入字符（HID 逐键回调）。超出最大长度视为误触，清空缓冲。
  void append(String text) {
    if (text.isEmpty) return;
    if (_buffer.length + text.length > maxBarcodeLength) {
      clear();
      return;
    }
    _buffer += text;
  }

  /// 与输入框整串同步（删除/中间编辑/粘贴时由控制器调用）。
  void sync(String text) {
    if (text.length > maxBarcodeLength) {
      clear();
      return;
    }
    _buffer = text;
  }

  /// 回车/确认：缓冲非空才回调一次并清空；空缓冲重复回车是空操作。
  bool submit() {
    if (_buffer.isEmpty) return false;
    final code = _buffer;
    clear();
    onBarcode(code);
    return true;
  }

  /// 清空缓冲并通知外部（控制器据此清空输入框）。
  void clear() {
    _buffer = '';
    onCleared?.call();
  }
}

/// 扫码输入控制器（ChangeNotifier）：接管焦点、输入框与缓冲。
///
/// 接法（页面）：
/// - 挂载 [BarcodeInputField]，扫码页打开或点「扫码」时调 [arm]；
/// - 条码枪在扫码框持焦时键入字符 + 回车，自动触发 [buffer.onBarcode]；
/// - 手工输入：同框键入后点「查询」按钮调 [submit]。
class BarcodeInputController extends ChangeNotifier {
  BarcodeInputController({BarcodeScanBuffer? buffer})
    : buffer = buffer ?? BarcodeScanBuffer(onBarcode: (_) {}) {
    this.buffer.onCleared = _onBufferCleared;
    focusNode.addListener(_onFocusChanged);
  }

  final BarcodeScanBuffer buffer;
  final FocusNode focusNode = FocusNode();
  final TextEditingController textController = TextEditingController();

  bool _armed = false;

  /// 当前是否处于扫码态；非扫码态下所有键入都不会进入缓冲。
  bool get armed => _armed;

  bool get hasInput => buffer.hasInput;

  /// 进入扫码态（或重新开始一次扫码）：清空输入框与缓冲并抢焦点。
  ///
  /// 已在扫码态时再次调用同样清空残留输入，便于「再扫一次」按钮复用。
  void arm() {
    final wasArmed = _armed;
    _armed = true;
    buffer.clear();
    textController.clear();
    focusNode.requestFocus();
    if (!wasArmed) notifyListeners();
  }

  /// 退出扫码态：停止接收 HID 输入，但保留已显示条码供显式查询。
  /// 点击「查询」按钮可能先让输入框失焦，此处若清空会吞掉本次提交。
  void disarm() {
    if (!_armed) return;
    _armed = false;
    notifyListeners();
  }

  /// TextField.onChanged 接线：仅扫码态下与缓冲同步。
  void onTextChanged(String newText) {
    if (!_armed) return;
    if (newText.length > buffer.maxBarcodeLength) {
      buffer.clear(); // 超长：清空缓冲并联动清空输入框
      return;
    }
    buffer.sync(newText);
  }

  /// 回车（条码枪键入末尾）或手工「查询」按钮：缓冲非空才回调一次。
  ///
  /// 显式提交不受按钮抢焦影响；成功后清空输入并恢复扫码态，便于连续扫描
  /// 或查询失败后继续编辑。空缓冲的重复回车不会重复触发查询。
  bool submit() {
    final fired = buffer.submit();
    if (!fired) return false;
    _armed = true;
    focusNode.requestFocus();
    notifyListeners();
    return true;
  }

  void _onFocusChanged() {
    // 失焦只停止 HID 累计；已输入内容保留给随后的手工「查询」提交。
    if (_armed && !focusNode.hasFocus) disarm();
  }

  void _onBufferCleared() {
    // 程序性清空不会触发 onChanged，需手动同步输入框
    textController.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    focusNode.removeListener(_onFocusChanged);
    buffer.onCleared = null; // 销毁期间不再联动输入框/通知监听者
    buffer.clear();
    textController.dispose();
    focusNode.dispose();
    super.dispose();
  }
}

/// 扫码输入框：与 [BarcodeInputController] 完成焦点/文本/回车接线。
class BarcodeInputField extends StatelessWidget {
  const BarcodeInputField({
    super.key,
    required this.controller,
    this.hintText = '扫条码或手工输入后回车 / 点查询',
    this.enabled = true,
  });

  final BarcodeInputController controller;
  final String hintText;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller.textController,
      focusNode: controller.focusNode,
      maxLines: 1,
      textInputAction: TextInputAction.done,
      keyboardType: TextInputType.text,
      enabled: enabled,
      onChanged: controller.onTextChanged,
      // 覆盖默认行为（单行回车默认会失焦），由 submit 保持持焦
      onEditingComplete: controller.submit,
      decoration: InputDecoration(hintText: hintText),
    );
  }
}
