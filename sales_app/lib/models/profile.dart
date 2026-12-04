/// 业务员端「我的」数据模型（原型 30 个人资料 / 31 我的收款账户）。
///
/// 契约：`/sales/app/profile/*`（SalesAppProfileController / SalesAppProfileService）。
/// 个人资料只读真实字段；收款账户只读当前业务员正常绑定且账户启用的配置，
/// 不返回余额、不建自助绑定；账号展示掩码由 Flutter 端处理。
library;

import '../utils/money.dart';

class SalesProfile {
  final String employeeId;
  final String employeeCode;
  final String employeeName;
  final String mobile;
  final String department;
  final String position;

  /// 直属主管：档案可靠存在时才有（唯一正常档案姓名），缺失/重名后端给 null。
  final String? supervisorName;
  final String? supervisorCode;

  final String? warehouseId;
  final String? warehouseName;
  final List<String> roleCodes;
  final String primaryRoleCode;

  const SalesProfile({
    this.employeeId = '',
    this.employeeCode = '',
    this.employeeName = '',
    this.mobile = '',
    this.department = '',
    this.position = '',
    this.supervisorName,
    this.supervisorCode,
    this.warehouseId,
    this.warehouseName,
    this.roleCodes = const [],
    this.primaryRoleCode = '',
  });

  factory SalesProfile.fromJson(Map<String, dynamic> j) {
    final supervisor = j['supervisor'];
    final supervisorMap = supervisor is Map
        ? Map<String, dynamic>.from(supervisor)
        : const <String, dynamic>{};
    final roles = j['roleCodes'];
    return SalesProfile(
      employeeId: j['employeeId']?.toString() ?? '',
      employeeCode: j['employeeCode']?.toString() ?? '',
      employeeName: j['employeeName']?.toString() ?? '',
      mobile: j['mobile']?.toString() ?? '',
      department: j['department']?.toString() ?? '',
      position: j['position']?.toString() ?? '',
      supervisorName: supervisorMap['name']?.toString(),
      supervisorCode: supervisorMap['code']?.toString(),
      warehouseId: j['warehouseId']?.toString(),
      warehouseName: j['warehouseName']?.toString(),
      roleCodes: roles is List
          ? roles
                .map((e) => e?.toString() ?? '')
                .where((s) => s.isNotEmpty)
                .toList()
          : const [],
      primaryRoleCode: j['primaryRoleCode']?.toString() ?? '',
    );
  }

  bool get hasSupervisor =>
      supervisorName != null && supervisorName!.isNotEmpty;
}

/// 只读收款账户（屏 31；复用 profile/accounts 真实数据）。
class FundAccount {
  final String fundAccountId;
  final String fundAccountCode;
  final String fundAccountName;

  /// 支付方式编码（CASH/WECHAT/ALIPAY/BANK 等，与收款登记一致）。
  final String paymentMethod;

  /// 展示分组名（微信收款 / 支付宝收款 / 银行卡转账）。
  final String paymentMethodText;

  /// 收款二维码对象地址（可为空）。
  final String qrUrl;
  final String accountName;
  final String accountNo;
  final String instruction;
  final bool proofRequired;
  final String bankName;
  final double? perSingleLimit;

  const FundAccount({
    this.fundAccountId = '',
    this.fundAccountCode = '',
    this.fundAccountName = '',
    this.paymentMethod = '',
    this.paymentMethodText = '',
    this.qrUrl = '',
    this.accountName = '',
    this.accountNo = '',
    this.instruction = '',
    this.proofRequired = false,
    this.bankName = '',
    this.perSingleLimit,
  });

  factory FundAccount.fromJson(Map<String, dynamic> j) => FundAccount(
    fundAccountId: j['fundAccountId']?.toString() ?? '',
    fundAccountCode: j['fundAccountCode']?.toString() ?? '',
    fundAccountName: j['fundAccountName']?.toString() ?? '',
    paymentMethod: j['paymentMethod']?.toString() ?? '',
    paymentMethodText: j['paymentMethodText']?.toString() ?? '',
    qrUrl: j['qrUrl']?.toString() ?? '',
    accountName: j['accountName']?.toString() ?? '',
    accountNo: j['accountNo']?.toString() ?? '',
    instruction: j['instruction']?.toString() ?? '',
    proofRequired: _bool(j['proofRequired']),
    bankName: j['bankName']?.toString() ?? '',
    perSingleLimit: _num(j['perSingleLimit']),
  );

  static bool _bool(Object? v) {
    if (v is bool) return v;
    final text = v?.toString().toLowerCase();
    return text == '1' || text == 'true';
  }

  static double? _num(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String && v.isNotEmpty) return double.tryParse(v);
    return null;
  }

  /// 账号展示掩码：保留前 4 后 4，中间打星（原型「3301 **** **** 8821」）。
  /// 复制时使用完整 [accountNo]，掩码只用于展示。
  String get maskedAccountNo {
    final no = accountNo.trim();
    if (no.length <= 8) return no.isEmpty ? '—' : no;
    return '${no.substring(0, 4)} **** **** ${no.substring(no.length - 4)}';
  }

  /// 单笔限额展示（后端 per_single_limit 单位：元，千分位，如「单笔 ≤ ¥50,000」）。
  String get limitText {
    final v = perSingleLimit;
    if (v == null) return '';
    return '单笔 ≤ ¥${formatMoneyCompact(v)}';
  }
}
