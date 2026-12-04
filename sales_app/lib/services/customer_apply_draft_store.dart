import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/customer_apply_draft.dart';

/// 拓店申请草稿；恢复后仍需在线提交，服务端创建成功后才清除同键草稿。
class CustomerApplyDraftStore {
  static const String storageKey = 'sales_app_customer_apply_draft_v1';

  Future<CustomerApplyDraft?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return CustomerApplyDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<void> save(CustomerApplyDraft draft) async {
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
