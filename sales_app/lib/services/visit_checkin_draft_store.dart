import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/visit_checkin_draft.dart';

/// 签到草稿（按客户一行）；恢复后仍需用户主动签到，不自动重放。
class VisitCheckinDraftStore {
  static const String storageKey = 'sales_app_visit_checkin_draft_v1';

  Future<VisitCheckinDraft?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return VisitCheckinDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<void> save(VisitCheckinDraft draft) async {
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
