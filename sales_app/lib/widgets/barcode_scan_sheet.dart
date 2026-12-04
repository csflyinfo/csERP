import 'package:flutter/material.dart';
import '../services/barcode_input_controller.dart';
import '../theme/sales_theme.dart';
import 'app_button.dart';

/// USB/蓝牙 HID 扫码枪与手工编码共用的输入弹层。
///
/// 这里只采集真实编码，查询、归属和业务校验仍由调用方通过服务端完成；
/// 不调用相机，也不把弹层打开当成扫码成功。
class BarcodeScanSheet extends StatefulWidget {
  final String title;
  final String hintText;

  const BarcodeScanSheet({
    super.key,
    required this.title,
    required this.hintText,
  });

  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String hintText,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => BarcodeScanSheet(title: title, hintText: hintText),
    );
  }

  @override
  State<BarcodeScanSheet> createState() => _BarcodeScanSheetState();
}

class _BarcodeScanSheetState extends State<BarcodeScanSheet> {
  late final BarcodeInputController _barcode = BarcodeInputController(
    buffer: BarcodeScanBuffer(onBarcode: _submit),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _barcode.arm();
    });
  }

  @override
  void dispose() {
    _barcode.dispose();
    super.dispose();
  }

  void _submit(String rawCode) {
    final code = rawCode.trim();
    if (code.isEmpty || !mounted) return;
    Navigator.of(context).pop(code);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          20,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: SalesText.lg),
            const SizedBox(height: 6),
            const Text('支持 USB/蓝牙扫码枪或手工输入；当前版本不调用相机。', style: SalesText.t3),
            const SizedBox(height: 14),
            BarcodeInputField(
              key: const Key('barcode-scan-input'),
              controller: _barcode,
              hintText: widget.hintText,
            ),
            const SizedBox(height: 16),
            AppButton(
              '查询',
              key: const Key('barcode-scan-submit'),
              block: true,
              onPressed: _barcode.submit,
            ),
          ],
        ),
      ),
    );
  }
}
