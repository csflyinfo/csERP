/// 金额/数量展示格式化（与原型 fmt() 一致：千分位 + 两位小数）。
library;

/// `1,465.00` —— 千分位、固定两位小数。
String formatMoney(num value) {
  return _thousands(value, 2);
}

/// `¥1,465.00`。
String formatMoneySymbol(num value) {
  return '¥${_thousands(value, 2)}';
}

/// `1,465` —— 千分位、去掉末尾 .00（原型整数金额不带小数）。
String formatMoneyCompact(num value) {
  final s = _thousands(value, 2);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// `¥1,465`。
String formatMoneyCompactSymbol(num value) {
  return '¥${formatMoneyCompact(value)}';
}

/// 数量：整数不带小数位，小数保留 2 位。
String formatQty(num value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  return _thousands(value, 2);
}

// ---------- 整数分金额（退货等切片要求金额用整数分计算，不用 double 累加） ----------

/// `1,465.00` —— 由整数分格式化。
String formatMoneyCents(int cents) => _thousands(cents / 100, 2);

/// `¥1,465.00` —— 由整数分格式化。
String formatMoneyCentsSymbol(int cents) => '¥${_thousands(cents / 100, 2)}';

/// `1,465` —— 整数分格式化的紧凑版（去末尾 .00）。
String formatMoneyCentsCompact(int cents) {
  final s = _thousands(cents / 100, 2);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// `¥1,465` —— 整数分格式化的紧凑带符号版。
String formatMoneyCentsCompactSymbol(int cents) {
  return '¥${formatMoneyCentsCompact(cents)}';
}

/// 元（double，来自服务端价格快照）→ 整数分。
/// 价格必须是有穷非负；非法输入返回 null，绝不静默伪 0。
int? centsOf(double? price) {
  if (price == null || !price.isFinite || price < 0) return null;
  return (price * 100).round();
}

/// 价格文本（整数分）→ 「36.00」两位小数元文本，随请求体提交。
String priceTextOfCents(int cents) {
  final abs = cents.abs();
  return '${cents < 0 ? '-' : ''}${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

String _thousands(num value, int decimals) {
  final negative = value < 0;
  final raw = value.abs().toStringAsFixed(decimals);
  final parts = raw.split('.');
  final intPart = parts[0];
  final buf = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
    buf.write(intPart[i]);
  }
  final out = decimals > 0 ? '$buf.${parts[1]}' : buf.toString();
  return negative ? '-$out' : out;
}
