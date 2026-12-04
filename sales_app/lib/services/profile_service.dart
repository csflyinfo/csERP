import '../models/profile.dart';
import 'api_service.dart';

/// 业务员端「我的」真实接口（原型 30 个人资料 / 31 我的收款账户）。
///
/// 契约（SalesAppProfileController）：
///   POST /sales/app/profile/detail            个人资料（只读真实字段）
///   POST /sales/app/profile/change-password   修改密码（本人操作）
///   POST /sales/app/profile/accounts          只读收款账户（本人绑定、账户启用）
class ProfileService {
  final ApiService _api;

  ProfileService(this._api);
  static final ProfileService instance = ProfileService(ApiService.instance);

  /// 当前员工档案 + 当前仓与角色。
  Future<SalesProfile> detail() async {
    final data = await _api.post('/sales/app/profile/detail', body: {});
    if (data is! Map) throw const FormatException('个人资料响应格式不正确');
    return SalesProfile.fromJson(Map<String, dynamic>.from(data));
  }

  /// 修改本人密码（旧/新必填，服务端做旧密码校验、强度与近 3 次历史校验）。
  /// 密码只在本次请求体内传输，绝不本地持久化。
  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    final data = await _api.post(
      '/sales/app/profile/change-password',
      body: {'oldPassword': oldPassword, 'newPassword': newPassword},
    );
    if (data is! Map) {
      throw const FormatException('修改密码响应格式不正确');
    }
  }

  /// 本人只读收款账户（按 sales_app_sort_order 升序）。
  Future<List<FundAccount>> accounts() async {
    final data = await _api.post('/sales/app/profile/accounts', body: {});
    if (data is! List) throw const FormatException('收款账户响应格式不正确');
    return data
        .whereType<Map>()
        .map((e) => FundAccount.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }
}
