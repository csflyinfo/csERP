import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/handover_draft.dart';

/// 单条交账草稿；恢复后仍需重新查询待交账收款单并由用户主动确认。
class HandoverDraftStore {
  static const String storageKey = 'sales_app_handover_draft_v1';

  Future<HandoverDraft?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return HandoverDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<void> save(HandoverDraft draft) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode(draft.toJson()));
  }

  Future<void> clear(String clientRequestId) async {
    final current = await load();
    if (current?.clientRequestId == clientRequestId) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    }
  }
}
