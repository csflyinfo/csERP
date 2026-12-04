import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/return_draft.dart';

/// 按品退货草稿持久化（幂等键 + 退货购物车）。
///
/// 存储 key 与开单草稿（sales_app.order_draft.v1）独立，销售/退货
/// 会话与草稿互不覆盖。接口按存储无关设计，后续可无痛替换 sqflite。
class ReturnDraftStore {
  ReturnDraftStore._();

  static final ReturnDraftStore instance = ReturnDraftStore._();

  static const String key = 'sales_app.return_draft.v1';

  ReturnDraft? _memory;

  /// 内存态（同步读，供页面首帧判断是否有草稿）。
  ReturnDraft? get current => _memory;

  Future<void> loadFromDisk() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    _memory = raw == null ? null : ReturnDraft.fromJson(_decode(raw));
  }

  Future<void> save(ReturnDraft draft) async {
    _memory = draft;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(draft.toJson()));
  }

  /// 只清理本次已完成提交的幂等键，避免迟到响应误删用户新建的草稿。
  Future<void> clear(String clientRequestId) async {
    final current = _memory;
    if (current != null && current.clientRequestId == clientRequestId) {
      _memory = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    }
  }

  Future<void> clearAll() async {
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
