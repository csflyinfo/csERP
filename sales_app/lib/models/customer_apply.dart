/// 拓店申请模型（原型 dlg-custnew / 屏 36 审核结果）。
///
/// 全部字段来自真实服务端 `/sales/app/customer-apply/*`：
/// 提交结果、本人申请分页、详情（含审核结果与驳回原因）。金额字段不存在，
/// 不猜测任何单号或编码。
library;

class CustomerApplySubmitResult {
  final String applyId;
  final String applyNo;
  final String status;
  final String customerName;
  final String createdAt;

  const CustomerApplySubmitResult({
    required this.applyId,
    required this.applyNo,
    required this.status,
    required this.customerName,
    required this.createdAt,
  });

  factory CustomerApplySubmitResult.fromJson(Map<String, dynamic> j) =>
      CustomerApplySubmitResult(
        applyId: _text(j['applyId']),
        applyNo: _text(j['applyNo']),
        status: _text(j['status']),
        customerName: _text(j['customerName']),
        createdAt: _text(j['createdAt']),
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

class CustomerApplyListItem {
  final String applyId;
  final String applyNo;
  final String customerName;
  final String contactName;
  final String mobile;
  final String detailAddress;
  final String channelType;
  final String estimatedLevel;
  final String status;
  final String rejectReason;
  final String createdCustomerCode;
  final String createdAt;

  const CustomerApplyListItem({
    required this.applyId,
    required this.applyNo,
    required this.customerName,
    required this.contactName,
    required this.mobile,
    required this.detailAddress,
    required this.channelType,
    required this.estimatedLevel,
    required this.status,
    required this.rejectReason,
    required this.createdCustomerCode,
    required this.createdAt,
  });

  factory CustomerApplyListItem.fromJson(Map<String, dynamic> j) =>
      CustomerApplyListItem(
        applyId: _text(j['applyId']),
        applyNo: _text(j['applyNo']),
        customerName: _text(j['customerName']),
        contactName: _text(j['contactName']),
        mobile: _text(j['mobile']),
        detailAddress: _text(j['detailAddress']),
        channelType: _text(j['channelType']),
        estimatedLevel: _text(j['estimatedLevel']),
        status: _text(j['status']),
        rejectReason: _text(j['rejectReason']),
        createdCustomerCode: _text(j['createdCustomerCode']),
        createdAt: _text(j['createdAt']),
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

class CustomerApplyDetail {
  final String applyId;
  final String applyNo;
  final String customerName;
  final String contactName;
  final String mobile;
  final String province;
  final String city;
  final String district;
  final String detailAddress;
  final String channelType;
  final String estimatedLevel;
  final double? longitude;
  final double? latitude;
  final String storePhotoUrl;
  final String storePhotoObjectKey;
  final String applicantSalesmanCode;
  final String applicantSalesmanName;
  final String status;
  final String rejectReason;
  final String auditPriceGroupCode;
  final double? auditCreditLimit;
  final String createdCustomerCode;
  final String auditedBy;
  final String auditedAt;
  final String createdAt;

  const CustomerApplyDetail({
    required this.applyId,
    required this.applyNo,
    required this.customerName,
    required this.contactName,
    required this.mobile,
    required this.province,
    required this.city,
    required this.district,
    required this.detailAddress,
    required this.channelType,
    required this.estimatedLevel,
    required this.longitude,
    required this.latitude,
    required this.storePhotoUrl,
    required this.storePhotoObjectKey,
    required this.applicantSalesmanCode,
    required this.applicantSalesmanName,
    required this.status,
    required this.rejectReason,
    required this.auditPriceGroupCode,
    required this.auditCreditLimit,
    required this.createdCustomerCode,
    required this.auditedBy,
    required this.auditedAt,
    required this.createdAt,
  });

  factory CustomerApplyDetail.fromJson(Map<String, dynamic> j) =>
      CustomerApplyDetail(
        applyId: _text(j['applyId']),
        applyNo: _text(j['applyNo']),
        customerName: _text(j['customerName']),
        contactName: _text(j['contactName']),
        mobile: _text(j['mobile']),
        province: _text(j['province']),
        city: _text(j['city']),
        district: _text(j['district']),
        detailAddress: _text(j['detailAddress']),
        channelType: _text(j['channelType']),
        estimatedLevel: _text(j['estimatedLevel']),
        longitude: _number(j['longitude']),
        latitude: _number(j['latitude']),
        storePhotoUrl: _text(j['storePhotoUrl']),
        storePhotoObjectKey: _text(j['storePhotoObjectKey']),
        applicantSalesmanCode: _text(j['applicantSalesmanCode']),
        applicantSalesmanName: _text(j['applicantSalesmanName']),
        status: _text(j['status']),
        rejectReason: _text(j['rejectReason']),
        auditPriceGroupCode: _text(j['auditPriceGroupCode']),
        auditCreditLimit: _number(j['auditCreditLimit']),
        createdCustomerCode: _text(j['createdCustomerCode']),
        auditedBy: _text(j['auditedBy']),
        auditedAt: _text(j['auditedAt']),
        createdAt: _text(j['createdAt']),
      );

  static String _text(Object? value) => value?.toString() ?? '';

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }
}

class CustomerApplyPageData {
  final List<CustomerApplyListItem> records;
  final int pageNo;
  final int pageSize;
  final int total;

  const CustomerApplyPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
  });

  factory CustomerApplyPageData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    return CustomerApplyPageData(
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => CustomerApplyListItem.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : const [],
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
      total: _int(j['total']),
    );
  }

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}
