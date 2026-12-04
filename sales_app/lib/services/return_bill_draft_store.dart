import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/return_bill_draft.dart';

/// 按单退货（BY_BILL）草稿持久化：单槽（最新一张未提交的退货单）。
///
/// 存储 key 与开单草稿、按品退货草稿相互独立。提交成功才
/// [ReturnBillDraftStore.clear]（按幂等键比对），失败保留原键可安全重试。
class ReturnBillDraftStore {
  ReturnBillDraftStore._();

  static final ReturnBillDraftStore instance = ReturnBillDraftStore._();

  static const String key = 'sales_app.return_bill_draft.v1';

  ReturnBillDraft? _memory;

  ReturnBillDraft? get current => _memory;

  Future<void> loadFromDisk() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    _memory = raw == null ? null : ReturnBillDraft.fromJson(_decode(raw));
  }

  Future<void> save(ReturnBillDraft draft) async {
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

  static Map<String, dynamic> _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
    } catch (_) {
      return const {};
    }
  }
}
