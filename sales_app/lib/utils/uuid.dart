import 'dart:math';

/// RFC 4122 v4 随机 UUID。
///
/// 工程未引入 uuid 依赖（约束：不新增外部依赖），用 dart:math 实现。
/// 仅用于开单幂等键 clientRequestId，不需要密码学随机强度。
String uuidV4() {
  final r = Random();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0F) | 0x40; // version 4
  b[8] = (b[8] & 0x3F) | 0x80; // variant 10xx
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}'
      '-${h.substring(16, 20)}-${h.substring(20)}';
}
