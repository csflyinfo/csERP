import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/receipt_draft.dart';

/// 单条收款草稿的本地持久化。财务交易不会自动重放，只有用户再次确认才提交。
class ReceiptDraftStore {
  static const String storageKey = 'sales_app_receipt_draft_v1';

  Future<ReceiptDraft?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ReceiptDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      // 损坏的本地草稿没有真实业务事实，清除后由用户从实时应收重新选择。
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<void> save(ReceiptDraft draft) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode(draft.toJson()));
  }

  /// 只清理本次已完成的幂等键，避免迟到响应误删用户后来新建的草稿。
  Future<void> clear(String clientRequestId) async {
    final current = await load();
    if (current?.clientRequestId == clientRequestId) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    }
  }
}
