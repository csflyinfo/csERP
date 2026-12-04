import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/order.dart';

/// 开单草稿持久化（幂等键 + 待提交购物车）。
///
/// 本工程无 sqflite 依赖（tms_driver_app 有，但 sales_app 约束不新增
/// 外部依赖），因此用工程既有 shared_preferences 落盘 JSON，语义等价
/// SQLite 草稿表：冷启动后恢复 clientRequestId，保证弱网重试不双单。
/// 接口按存储无关设计，主线程后续可无痛替换为 sqflite 实现。
class OrderDraftStore {
  OrderDraftStore._();

  static final OrderDraftStore instance = OrderDraftStore._();

  static const String key = 'sales_app.order_draft.v1';

  OrderDraft? _memory;

  /// 内存态（同步读，供页面首帧判断是否有草稿）。
  OrderDraft? get current => _memory;

  Future<void> loadFromDisk() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    _memory = raw == null ? null : OrderDraft.fromJson(_decode(raw));
  }

  Future<void> save(OrderDraft draft) async {
    _memory = draft;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(draft.toJson()));
  }

  Future<void> clear() async {
    _memory = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }

  static Map<String, dynamic> _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
    } catch (_) {
      return const {};
    }
  }
}
