/// 业务员端客户列表模型。金额允许为 null，表示字段权限未授予，不能当作 0。
library;

class CustomerListItem {
  final String customerId;
  final String customerCode;
  final String customerName;
  final String? channelType;
  final String? contactName;
  final String? mobile;
  final String? territory;
  final String? routeLine;
  final String? salesman;
  final String? salesmanCode;
  final String? customerLevel;
  final double? creditLimit;
  final double? longitude;
  final double? latitude;
  final String? addressDetail;
  final String? shippingAddress;
  final String? lastOrderDate;
  final double? monthOrderAmount;
  final bool todayOrdered;
  final double? arBalance;
  final double? overdueAmount;
  final double? distanceKm;
  final bool visitedToday;
  final bool plannedToday;
  final bool hasLocation;

  const CustomerListItem({
    required this.customerId,
    required this.customerCode,
    required this.customerName,
    this.channelType,
    this.contactName,
    this.mobile,
    this.territory,
    this.routeLine,
    this.salesman,
    this.salesmanCode,
    this.customerLevel,
    this.creditLimit,
    this.longitude,
    this.latitude,
    this.addressDetail,
    this.shippingAddress,
    this.lastOrderDate,
    this.monthOrderAmount,
    required this.todayOrdered,
    this.arBalance,
    this.overdueAmount,
    this.distanceKm,
    this.visitedToday = false,
    this.plannedToday = false,
    required this.hasLocation,
  });

  factory CustomerListItem.fromJson(Map<String, dynamic> j) => CustomerListItem(
    customerId: _text(j['customerId']),
    customerCode: _text(j['customerCode']),
    customerName: _text(j['customerName']),
    channelType: _nullableText(j['channelType']),
    contactName: _nullableText(j['contactName']),
    mobile: _nullableText(j['mobile']),
    territory: _nullableText(j['territory']),
    routeLine: _nullableText(j['routeLine']),
    salesman: _nullableText(j['salesman']),
    salesmanCode: _nullableText(j['salesmanCode']),
    customerLevel: _nullableText(j['customerLevel']),
    creditLimit: _number(j['creditLimit']),
    longitude: _number(j['longitude']),
    latitude: _number(j['latitude']),
    addressDetail: _nullableText(j['addressDetail']),
    shippingAddress: _nullableText(j['shippingAddress']),
    lastOrderDate: _nullableText(j['lastOrderDate']),
    monthOrderAmount: _number(j['monthOrderAmount']),
    todayOrdered: j['todayOrdered'] == true || j['todayOrdered'] == 1,
    arBalance: _number(j['arBalance']),
    overdueAmount: _number(j['overdueAmount']),
    distanceKm: _number(j['distanceKm']),
    visitedToday: j['visitedToday'] == true || j['visitedToday'] == 1,
    plannedToday: j['plannedToday'] == true || j['plannedToday'] == 1,
    hasLocation: j['hasLocation'] == true || j['hasLocation'] == 1,
  );

  static String _text(Object? value) => value?.toString() ?? '';

  static String? _nullableText(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }
}

class CustomerListSummary {
  final int all;
  final int orderedToday;
  final int notOrderedToday;
  final int visitedToday;
  final int notVisitedToday;
  final int unlocated;

  const CustomerListSummary({
    this.all = 0,
    this.orderedToday = 0,
    this.notOrderedToday = 0,
    this.visitedToday = 0,
    this.notVisitedToday = 0,
    this.unlocated = 0,
  });

  factory CustomerListSummary.fromJson(Map<String, dynamic> j) =>
      CustomerListSummary(
        all: _int(j['all']),
        orderedToday: _int(j['orderedToday']),
        notOrderedToday: _int(j['notOrderedToday']),
        visitedToday: _int(j['visitedToday']),
        notVisitedToday: _int(j['notVisitedToday']),
        unlocated: _int(j['unlocated']),
      );

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class CustomerFilterOptions {
  final List<String> territories;
  final List<String> channelTypes;
  final List<String> customerLevels;
  final List<String> salesmen;

  const CustomerFilterOptions({
    this.territories = const [],
    this.channelTypes = const [],
    this.customerLevels = const [],
    this.salesmen = const [],
  });

  factory CustomerFilterOptions.fromJson(Map<String, dynamic> j) =>
      CustomerFilterOptions(
        territories: _strings(j['territories']),
        channelTypes: _strings(j['channelTypes']),
        customerLevels: _strings(j['customerLevels']),
        salesmen: _strings(j['salesmen']),
      );

  static List<String> _strings(Object? raw) => raw is List
      ? raw
            .map((v) => v.toString().trim())
            .where((v) => v.isNotEmpty)
            .toList(growable: false)
      : const [];
}

class CustomerPageData {
  final List<CustomerListItem> records;
  final int pageNo;
  final int pageSize;
  final int total;
  final CustomerListSummary summary;

  const CustomerPageData({
    required this.records,
    required this.pageNo,
    required this.pageSize,
    required this.total,
    required this.summary,
  });

  factory CustomerPageData.fromJson(Map<String, dynamic> j) {
    final rawRecords = j['records'];
    final rawSummary = j['summary'];
    return CustomerPageData(
      records: rawRecords is List
          ? rawRecords
                .whereType<Map>()
                .map(
                  (row) =>
                      CustomerListItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
      pageNo: CustomerListSummary._int(j['pageNo']),
      pageSize: CustomerListSummary._int(j['pageSize']),
      total: CustomerListSummary._int(j['total']),
      summary: rawSummary is Map
          ? CustomerListSummary.fromJson(Map<String, dynamic>.from(rawSummary))
          : const CustomerListSummary(),
    );
  }
}
