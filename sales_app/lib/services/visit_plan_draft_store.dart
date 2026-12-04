import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/visit_plan_draft.dart';

/// 拜访计划编辑草稿：按日期一份（storageKey 带日期后缀）。
/// 恢复后仍需用户主动保存，save 成功后才清除同日期草稿。
class VisitPlanDraftStore {
  static const String keyPrefix = 'sales_app_visit_plan_draft_v1_';

  static String _key(String date) => '$keyPrefix$date';

  Future<VisitPlanDraft?> load(String date) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(date));
    if (raw == null || raw.isEmpty) return null;
    try {
      return VisitPlanDraft.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      await prefs.remove(_key(date));
      return null;
    }
  }

  Future<void> save(VisitPlanDraft draft) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(draft.date), jsonEncode(draft.toJson()));
  }

  Future<void> clear(String date) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key(date));
  }
}
