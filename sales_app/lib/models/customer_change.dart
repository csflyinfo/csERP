/// 客户档案变更申请模型（原型屏 7/8，方案 §5.3）。
///
/// 服务端只接收五类白名单字段（多地址/联系人/电话/定位/门店照片），
/// 本模型保留「未提交 = 不修改」与「明确清空 = 空串/空数组」的语义差异；
/// before/after 与字段级 diff 全部来自服务端快照，不本地推算。
library;

/// 一条收货地址（before 快照 / 提交载荷共用同一键集合）。
class CustomerChangeAddress {
  final String addressId;
  final String addressName;
  final String contactName;
  final String contactMobile;
  final String province;
  final String city;
  final String district;
  final String detailAddress;
  final double? longitude;
  final double? latitude;
  final bool isDefault;
  final int sortOrder;
  final String remark;

  const CustomerChangeAddress({
    required this.addressId,
    required this.addressName,
    required this.contactName,
    required this.contactMobile,
    required this.province,
    required this.city,
    required this.district,
    required this.detailAddress,
    required this.longitude,
    required this.latitude,
    required this.isDefault,
    required this.sortOrder,
    required this.remark,
  });

  factory CustomerChangeAddress.fromJson(Map<String, dynamic> j) =>
      CustomerChangeAddress(
        addressId: _text(j['addressId']),
        addressName: _text(j['addressName']),
        contactName: _text(j['contactName']),
        contactMobile: _text(j['contactMobile']),
        province: _text(j['province']),
        city: _text(j['city']),
        district: _text(j['district']),
        detailAddress: _text(j['detailAddress']),
        longitude: _number(j['longitude']),
        latitude: _number(j['latitude']),
        isDefault: j['isDefault'] == true || j['isDefault'] == 1,
        sortOrder: _int(j['sortOrder']),
        remark: _text(j['remark']),
      );

  Map<String, dynamic> toJson() => {
    'addressId': addressId,
    'addressName': addressName,
    'contactName': contactName,
    'contactMobile': contactMobile,
    'province': province,
    'city': city,
    'district': district,
    'detailAddress': detailAddress,
    'longitude': longitude,
    'latitude': latitude,
    'isDefault': isDefault,
    'sortOrder': sortOrder,
    'remark': remark,
  };

  CustomerChangeAddress copyWith({
    String? addressName,
    String? contactName,
    String? contactMobile,
    String? detailAddress,
    bool? isDefault,
    String? remark,
  }) => CustomerChangeAddress(
    addressId: addressId,
    addressName: addressName ?? this.addressName,
    contactName: contactName ?? this.contactName,
    contactMobile: contactMobile ?? this.contactMobile,
    province: province,
    city: city,
    district: district,
    detailAddress: detailAddress ?? this.detailAddress,
    longitude: longitude,
    latitude: latitude,
    isDefault: isDefault ?? this.isDefault,
    sortOrder: sortOrder,
    remark: remark ?? this.remark,
  );

  static String _text(Object? value) => value?.toString() ?? '';

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class CustomerChangeSubmitResult {
  final String applyId;
  final String customerCode;
  final String status;
  final String baseHash;

  const CustomerChangeSubmitResult({
    required this.applyId,
    required this.customerCode,
    required this.status,
    required this.baseHash,
  });

  factory CustomerChangeSubmitResult.fromJson(Map<String, dynamic> j) =>
      CustomerChangeSubmitResult(
        applyId: _text(j['applyId']),
        customerCode: _text(j['customerCode']),
        status: _text(j['status']),
        baseHash: _text(j['baseHash']),
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

/// 进度列表行：后端返回字段级摘要（如「联系人变更、收货地址变更」）。
class CustomerChangeListItem {
  final String applyId;
  final String customerCode;
  final String customerName;
  final String status;
  final String reason;
  final String auditReason;
  final String summary;
  final String auditedBy;
  final String auditedAt;
  final String cancelledAt;
  final String createdAt;

  const CustomerChangeListItem({
    required this.applyId,
    required this.customerCode,
    required this.customerName,
    required this.status,
    required this.reason,
    required this.auditReason,
    required this.summary,
    required this.auditedBy,
    required this.auditedAt,
    required this.cancelledAt,
    required this.createdAt,
  });

  factory CustomerChangeListItem.fromJson(Map<String, dynamic> j) =>
      CustomerChangeListItem(
        applyId: _text(j['applyId']),
        customerCode: _text(j['customerCode']),
        customerName: _text(j['customerName']),
        status: _text(j['status']),
        reason: _text(j['reason']),
        auditReason: _text(j['auditReason']),
        summary: _text(j['summary']),
        auditedBy: _text(j['auditedBy']),
        auditedAt: _text(j['auditedAt']),
        cancelledAt: _text(j['cancelledAt']),
        createdAt: _text(j['createdAt']),
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

class CustomerChangeDiffItem {
  final String field;
  final String before;
  final String after;

  const CustomerChangeDiffItem({
    required this.field,
    required this.before,
    required this.after,
  });

  factory CustomerChangeDiffItem.fromJson(Map<String, dynamic> j) =>
      CustomerChangeDiffItem(
        field: _text(j['field']),
        before: _text(j['before']),
        after: _text(j['after']),
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

class CustomerChangeDetail {
  final String applyId;
  final String customerCode;
  final String customerName;
  final String status;
  final String reason;
  final String auditReason;
  final String baseHash;
  final String auditedBy;
  final String auditedAt;
  final String cancelledAt;
  final String createdAt;
  final List<CustomerChangeDiffItem> diff;

  const CustomerChangeDetail({
    required this.applyId,
    required this.customerCode,
    required this.customerName,
    required this.status,
    required this.reason,
    required this.auditReason,
    required this.baseHash,
    required this.auditedBy,
    required this.auditedAt,
    required this.cancelledAt,
    required this.createdAt,
    required this.diff,
  });

  factory CustomerChangeDetail.fromJson(Map<String, dynamic> j) {
    final rawDiff = j['diff'];
    return CustomerChangeDetail(
      applyId: _text(j['applyId']),
      customerCode: _text(j['customerCode']),
      customerName: _text(j['customerName']),
      status: _text(j['status']),
      reason: _text(j['reason']),
      auditReason: _text(j['auditReason']),
      baseHash: _text(j['baseHash']),
      auditedBy: _text(j['auditedBy']),
      auditedAt: _text(j['auditedAt']),
      cancelledAt: _text(j['cancelledAt']),
      createdAt: _text(j['createdAt']),
      diff: rawDiff is List
          ? rawDiff
                .whereType<Map>()
                .map(
                  (row) => CustomerChangeDiffItem.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : const [],
    );
  }

  static String _text(Object? value) => value?.toString() ?? '';
}

class CustomerChangePageData {
  final List<CustomerChangeListItem> records;
  final int pageNo;
  final int pageSize;
  final int total;

  const CustomerChangePageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
  });

  factory CustomerChangePageData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    return CustomerChangePageData(
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) => CustomerChangeListItem.fromJson(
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
