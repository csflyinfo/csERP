/// 服务端 LocalDateTime 文本的移动端展示格式。
library;

String _two(int value) => value.toString().padLeft(2, '0');

String _date(DateTime value, {bool includeYear = false}) =>
    '${includeYear ? '${value.year}-' : ''}'
    '${_two(value.month)}-${_two(value.day)}';

String _time(DateTime value) => '${_two(value.hour)}:${_two(value.minute)}';

/// 我的单据：今天/昨天 + 时间；更早显示月日，跨年补全年份。
String formatOrderSubmittedAt(
  String? raw, {
  DateTime? now,
  bool includeSubmitSuffix = true,
}) {
  final suffix = includeSubmitSuffix ? ' 提交' : '';
  if (raw == null || raw.isEmpty) {
    return includeSubmitSuffix ? '提交时间 —' : '时间 —';
  }
  final value = DateTime.tryParse(raw);
  if (value == null) return '$raw$suffix';
  final current = now ?? DateTime.now();
  final day = DateTime(value.year, value.month, value.day);
  final today = DateTime(current.year, current.month, current.day);
  final difference = today.difference(day).inDays;
  final prefix = switch (difference) {
    0 => '今天',
    1 => '昨天',
    _ => _date(value, includeYear: value.year != current.year),
  };
  return '$prefix ${_time(value)}$suffix';
}

/// 列表状态日期使用服务端业务时间；缺时间时只展示状态，不拿创建日期冒充。
String formatStatusDate(String? raw, String label, {DateTime? now}) {
  if (raw == null || raw.isEmpty) return label;
  final value = DateTime.tryParse(raw);
  if (value == null) return label;
  final current = now ?? DateTime.now();
  return '${_date(value, includeYear: value.year != current.year)} $label';
}

/// 详情页保留服务端秒级时间，去除 ISO 分隔符和微秒噪声。
String formatDetailDateTime(String? raw) {
  if (raw == null || raw.isEmpty) return '';
  final value = DateTime.tryParse(raw);
  if (value == null) return raw.replaceAll('T', ' ');
  return '${value.year}-${_two(value.month)}-${_two(value.day)} '
      '${_time(value)}:${_two(value.second)}';
}

/// 时间线保持服务端时间，不在客户端推算业务发生时间。
String formatTimelineTime(String? raw, {DateTime? now}) {
  if (raw == null || raw.isEmpty) return '';
  final value = DateTime.tryParse(raw);
  if (value == null) return raw;
  final current = now ?? DateTime.now();
  return '${_date(value, includeYear: value.year != current.year)} ${_time(value)}';
}
