import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/visit_checkout_draft.dart';

/// 离店完成草稿；恢复后仍需用户主动提交，服务端返回 leaveTime 后才清除。
class VisitCheckoutDraftStore {
  static const String storageKey = 'sales_app_visit_checkout_draft_v1';

  Future<VisitCheckoutDraft?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return VisitCheckoutDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<void> save(VisitCheckoutDraft draft) async {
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
