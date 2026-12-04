/// 业务员端登录相关模型：与后端 `POST /sales/app/login` 响应契约对齐。
///
/// 契约参考 WMS PDA 两步选仓（backend WmsPdaAuthService），端类型换成
/// SALES_APP：
///   - 首次请求不带 warehouseId：单仓账号直接签发 token；
///     多仓账号返回 `needWarehouse=true + warehouses`，不签发令牌；
///   - 二次请求带 warehouseId：校验所选仓在本人绑定列表内后签发。
/// 响应整体包在 ApiResponse 的 data 里，以下 fromJson 接收 data 本体。
library;

import 'dart:convert';

/// 可选登录仓库（两步登录第二步）。
class WarehouseOption {
  final String warehouseId;
  final String warehouseCode;
  final String warehouseName;

  /// 主仓标记：后端按 sys_user_warehouse.is_primary 排序下发，字段可缺省。
  final bool? isPrimary;

  const WarehouseOption({
    required this.warehouseId,
    required this.warehouseCode,
    required this.warehouseName,
    this.isPrimary,
  });

  String get label => warehouseName.isNotEmpty
      ? (warehouseCode.isNotEmpty
            ? '$warehouseName（$warehouseCode）'
            : warehouseName)
      : (warehouseCode.isNotEmpty ? warehouseCode : warehouseId);

  factory WarehouseOption.fromJson(Map<String, dynamic> j) => WarehouseOption(
    warehouseId: j['warehouseId']?.toString() ?? '',
    warehouseCode: j['warehouseCode']?.toString() ?? '',
    warehouseName: j['warehouseName']?.toString() ?? '',
    isPrimary: j['isPrimary'] == null ? null : j['isPrimary'] == true,
  );

  Map<String, dynamic> toJson() => {
    'warehouseId': warehouseId,
    'warehouseCode': warehouseCode,
    'warehouseName': warehouseName,
    if (isPrimary != null) 'isPrimary': isPrimary,
  };
}

/// 当前登录业务员。字段与 POST /sales/app/login 响应的 user 对齐。
///
/// 业务员身份 = 登录账号绑定的员工编号（employeeId → employeeCode），
/// 全程使用编号，不再依赖姓名匹配（业务员APP产品方案-V1.3 §5.1）。
class SalesUser {
  final String userId;
  final String username;
  final String displayName;
  final String employeeId;
  final String employeeCode;
  final List<String> roleCodes;
  final String primaryRoleCode;
  final String roleName;
  final String warehouseId;
  final String warehouseCode;
  final String warehouseName;

  /// 片区/区域名称（登录选仓页头部「张建国 · YG1024 · 城东片区」用），可缺省。
  final String? regionName;
  final bool mustChangePwd;

  const SalesUser({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.employeeId,
    required this.employeeCode,
    required this.roleCodes,
    required this.primaryRoleCode,
    required this.roleName,
    required this.warehouseId,
    required this.warehouseCode,
    required this.warehouseName,
    this.regionName,
    required this.mustChangePwd,
  });

  /// 兼容旧页面：单一主角色编码。
  String get roleCode => primaryRoleCode;

  /// 选仓页头部展示文本「姓名 · 工号[ · 片区]」。
  String get profileLine {
    final parts = [
      displayName.isNotEmpty ? displayName : username,
      if (employeeCode.isNotEmpty) employeeCode,
      if (regionName != null && regionName!.isNotEmpty) regionName!,
    ].where((s) => s.isNotEmpty).toList();
    return parts.join(' · ');
  }

  factory SalesUser.fromJson(Map<String, dynamic> j) {
    final roles = (j['roles'] as List?) ?? const [];
    String roleName = '';
    for (final r in roles) {
      if (r is Map) {
        final n = r['roleName']?.toString() ?? r['role_name']?.toString() ?? '';
        if (n.isNotEmpty) {
          roleName = n;
          break;
        }
      }
    }
    if (roleName.isEmpty) {
      roleName = j['roleName']?.toString() ?? '';
    }
    final employeeId = j['employeeId']?.toString() ?? '';
    return SalesUser(
      userId: j['userId']?.toString() ?? '',
      username: j['username']?.toString() ?? '',
      displayName: j['displayName']?.toString() ?? '',
      employeeId: employeeId,
      // 后端可能直接下发 employeeCode，也可能只下发 employeeId
      employeeCode: j['employeeCode']?.toString() ?? employeeId,
      roleCodes: ((j['roleCodes'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      primaryRoleCode:
          j['primaryRoleCode']?.toString() ?? j['roleCode']?.toString() ?? '',
      roleName: roleName,
      warehouseId: j['warehouseId']?.toString() ?? '',
      warehouseCode: j['warehouseCode']?.toString() ?? '',
      warehouseName: j['warehouseName']?.toString() ?? '',
      regionName: j['regionName']?.toString() ?? j['areaName']?.toString(),
      mustChangePwd: j['mustChangePwd'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'username': username,
    'displayName': displayName,
    'employeeId': employeeId,
    'employeeCode': employeeCode,
    'roleCodes': roleCodes,
    'primaryRoleCode': primaryRoleCode,
    'roleName': roleName,
    'warehouseId': warehouseId,
    'warehouseCode': warehouseCode,
    'warehouseName': warehouseName,
    if (regionName != null) 'regionName': regionName,
    'mustChangePwd': mustChangePwd,
  };
}

/// 登录结果：多仓账号首步返回 needWarehouse + 仓库列表；
/// 单仓账号或第二步选仓成功返回完整会话（token + user + 仓库列表）。
class LoginOutcome {
  final bool needWarehouse;
  final List<WarehouseOption> warehouses;
  final SalesUser? user;
  final String? token;

  const LoginOutcome.need(this.warehouses)
    : needWarehouse = true,
      user = null,
      token = null;

  const LoginOutcome.done({
    required this.user,
    required this.token,
    required this.warehouses,
  }) : needWarehouse = false;

  bool get isDone => !needWarehouse;

  /// 从登录响应 data 解析。needWarehouse=true 时返回「需选仓」结果。
  factory LoginOutcome.fromResponse(Map<String, dynamic> data) {
    final warehouses = ((data['warehouses'] as List?) ?? const [])
        .map(
          (e) => WarehouseOption.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList();
    if (data['needWarehouse'] == true) {
      return LoginOutcome.need(warehouses);
    }
    final token = data['token']?.toString() ?? '';
    if (token.isEmpty) {
      throw const FormatException('登录响应缺少 token');
    }
    final user = SalesUser.fromJson(
      Map<String, dynamic>.from((data['user'] as Map?) ?? const {}),
    );
    return LoginOutcome.done(user: user, token: token, warehouses: warehouses);
  }
}

/// 会话快照的本地持久化格式（sales_app_session）。
///
/// 与 WMS PDA 的 session 结构对齐但独立建模：user + 全部可用仓库
/// （「我的→切换仓库」页复用该列表）+ superAdmin。
class SalesSession {
  final SalesUser user;
  final List<WarehouseOption> warehouses;
  final bool superAdmin;

  const SalesSession({
    required this.user,
    required this.warehouses,
    required this.superAdmin,
  });

  Map<String, dynamic> toJson() => {
    'user': user.toJson(),
    'warehouses': warehouses.map((w) => w.toJson()).toList(),
    'superAdmin': superAdmin,
  };

  factory SalesSession.fromJson(Map<String, dynamic> j) => SalesSession(
    user: SalesUser.fromJson(
      Map<String, dynamic>.from((j['user'] as Map?) ?? const {}),
    ),
    warehouses: ((j['warehouses'] as List?) ?? const [])
        .map(
          (e) => WarehouseOption.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList(),
    superAdmin: j['superAdmin'] == true,
  );

  String encode() => jsonEncode(toJson());

  static SalesSession? tryDecode(String raw) {
    try {
      return SalesSession.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }
}
