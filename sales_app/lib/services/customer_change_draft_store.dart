import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/customer_change_draft.dart';

/// 客户档案变更草稿；恢复后仍需主动提交，服务端返回 applyId 后才清除。
class CustomerChangeDraftStore {
  static const String storageKey = 'sales_app_customer_change_draft_v1';

  Future<CustomerChangeDraft?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return CustomerChangeDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<void> save(CustomerChangeDraft draft) async {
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
