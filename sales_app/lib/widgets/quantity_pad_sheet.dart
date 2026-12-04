import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';
import '../utils/money.dart';

/// 原型 dlg-numpad：商品行和规格弹层共用的数量数字键盘。
///
/// 返回 null 表示取消，返回 0 表示清空该单位数量。库存上限只作现场提示，
/// 正式提交仍由服务端重新校验。
class QuantityPadSheet extends StatefulWidget {
  final double? maxValue;
  final String unitName;

  const QuantityPadSheet({super.key, this.maxValue, this.unitName = ''});

  static Future<double?> show(
    BuildContext context, {
    double? maxValue,
    String unitName = '',
  }) {
    return showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => QuantityPadSheet(maxValue: maxValue, unitName: unitName),
    );
  }

  @override
  State<QuantityPadSheet> createState() => _QuantityPadSheetState();
}

class _QuantityPadSheetState extends State<QuantityPadSheet> {
  String _input = '';
  String? _error;

  void _append(String value) {
    setState(() {
      _error = null;
      if (value == '.') {
        if (_input.contains('.')) return;
        _input = _input.isEmpty ? '0.' : '$_input.';
        return;
      }
      if (_input.length >= 9) return;
      final dot = _input.indexOf('.');
      if (dot >= 0 && _input.length - dot - 1 >= 3) return;
      _input = _input == '0' ? value : '$_input$value';
    });
  }

  void _delete() {
    if (_input.isEmpty) return;
    setState(() {
      _input = _input.substring(0, _input.length - 1);
      _error = null;
    });
  }

  void _clear() => setState(() {
    _input = '';
    _error = null;
  });

  void _confirm() {
    final value = double.tryParse(_input.isEmpty ? '0' : _input);
    if (value == null || !value.isFinite || value < 0) {
      setState(() => _error = '请输入有效数量');
      return;
    }
    final max = widget.maxValue;
    if (max != null && value > max) {
      setState(
        () => _error = '库存不足，最多 ${formatQty(max)} ${widget.unitName}'.trim(),
      );
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Text('输入数量', style: SalesText.lg),
                const Spacer(),
                IconButton(
                  key: const Key('quantity-pad-close'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            Container(
              key: const Key('quantity-pad-display'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: SalesColors.bg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: SalesColors.line),
              ),
              child: Text(
                _input.isEmpty ? '0' : _input,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.w700,
                  color: SalesColors.ink,
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    key: const Key('quantity-pad-error'),
                    style: SalesText.t3.copyWith(color: SalesColors.red),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            for (final row in const [
              ['1', '2', '3'],
              ['4', '5', '6'],
              ['7', '8', '9'],
              ['.', '0', '删除'],
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    for (var i = 0; i < row.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: _key(row[i])),
                    ],
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(flex: 2, child: _key('清空')),
                const SizedBox(width: 8),
                Expanded(child: _key('确定', primary: true)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _key(String label, {bool primary = false}) {
    final keyName = switch (label) {
      '.' => 'dot',
      '删除' => 'delete',
      '清空' => 'clear',
      '确定' => 'confirm',
      _ => label,
    };
    return SizedBox(
      height: 44,
      child: Material(
        color: primary ? SalesColors.brand : SalesColors.bg,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          key: Key('quantity-pad-key-$keyName'),
          onTap: switch (label) {
            '删除' => _delete,
            '清空' => _clear,
            '确定' => _confirm,
            _ => () => _append(label),
          },
          borderRadius: BorderRadius.circular(9),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: label.length > 1 ? 14 : 18,
                fontWeight: FontWeight.w600,
                color: primary ? Colors.white : SalesColors.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
