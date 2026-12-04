/// 拜访签到/离店/记录模型（原型屏 26/27/33）。
///
/// 有效拜访规则由服务端裁决（签到 + 离店 + 至少一项结果），本地不计算；
/// 单据关联必须显式填单号（refs），服务端校验同客户/本人真实性，
/// 不允许按时间碰巧猜成单。
library;

/// 拜访现场照片：上传接口返回的真实 url 与对象路径。
class VisitPhoto {
  final String url;
  final String objectKey;

  const VisitPhoto({required this.url, required this.objectKey});

  factory VisitPhoto.fromJson(Map<String, dynamic> j) =>
      VisitPhoto(url: _text(j['url']), objectKey: _text(j['objectKey']));

  Map<String, dynamic> toJson() => {'url': url, 'objectKey': objectKey};

  static String _text(Object? value) => value?.toString() ?? '';
}

class VisitCheckinResult {
  final String recordId;
  final String customerCode;
  final String customerName;
  final String checkinTime;
  final String status;
  final bool repeated;

  const VisitCheckinResult({
    required this.recordId,
    required this.customerCode,
    required this.customerName,
    required this.checkinTime,
    required this.status,
    required this.repeated,
  });

  factory VisitCheckinResult.fromJson(Map<String, dynamic> j) =>
      VisitCheckinResult(
        recordId: _text(j['recordId']),
        customerCode: _text(j['customerCode']),
        customerName: _text(j['customerName']),
        checkinTime: _text(j['checkinTime']),
        status: _text(j['status']),
        repeated: j['repeated'] == true || j['repeated'] == 1,
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

class VisitCheckoutResult {
  final String recordId;
  final String status;
  final String checkinTime;
  final String leaveTime;
  final String results;
  final bool validVisit;

  const VisitCheckoutResult({
    required this.recordId,
    required this.status,
    required this.checkinTime,
    required this.leaveTime,
    required this.results,
    required this.validVisit,
  });

  factory VisitCheckoutResult.fromJson(Map<String, dynamic> j) =>
      VisitCheckoutResult(
        recordId: _text(j['recordId']),
        status: _text(j['status']),
        checkinTime: _text(j['checkinTime']),
        leaveTime: _text(j['leaveTime']),
        results: _text(j['results']),
        validVisit: j['validVisit'] == true || j['validVisit'] == 1,
      );

  static String _text(Object? value) => value?.toString() ?? '';
}

/// 拜访记录行。后端输出驼峰键；保留蛇形回退以兼容旧服务响应。
class VisitRecordItem {
  final String recordId;
  final String customerCode;
  final String customerName;
  final String checkinTime;
  final String leaveTime;
  final String status;
  final String resultsRaw;
  final String communication;
  final String planSource;
  final bool validVisit;
  final int photoCount;

  const VisitRecordItem({
    required this.recordId,
    required this.customerCode,
    required this.customerName,
    required this.checkinTime,
    required this.leaveTime,
    required this.status,
    required this.resultsRaw,
    required this.communication,
    required this.planSource,
    required this.validVisit,
    required this.photoCount,
  });

  factory VisitRecordItem.fromJson(Map<String, dynamic> j) => VisitRecordItem(
    recordId: _text(j['recordId'] ?? j['record_id']),
    customerCode: _text(j['customerCode'] ?? j['customer_code']),
    customerName: _text(j['customerName'] ?? j['customer_name']),
    checkinTime: _text(j['checkinTime'] ?? j['checkin_time']),
    leaveTime: _text(j['leaveTime'] ?? j['leave_time']),
    status: _text(j['status']),
    resultsRaw: _text(j['results']),
    communication: _text(j['communication']),
    planSource: _text(j['planSource']),
    validVisit: j['validVisit'] == true || j['validVisit'] == 1,
    photoCount: _int(j['photoCount']),
  );

  bool get completed => status == 'COMPLETED';

  /// 结果中文标签（服务端枚举，本地只做展示映射）。
  List<String> get resultLabels => visitResultLabels(resultsRaw);

  static String _text(Object? value) => value?.toString() ?? '';

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class VisitRecordsStats {
  final int validCount;
  final int checkinOnlyCount;
  final int plannedCount;
  final int completedCount;
  final int? completionRate;

  const VisitRecordsStats({
    required this.validCount,
    required this.checkinOnlyCount,
    required this.plannedCount,
    required this.completedCount,
    required this.completionRate,
  });

  factory VisitRecordsStats.fromJson(Map<String, dynamic> j) =>
      VisitRecordsStats(
        validCount: _int(j['validCount']),
        checkinOnlyCount: _int(j['checkinOnlyCount']),
        plannedCount: _int(j['plannedCount']),
        completedCount: _int(j['completedCount']),
        completionRate: _optionalInt(j['completionRate']),
      );

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static int? _optionalInt(Object? value) {
    if (value == null) return null;
    if (value is num) return value.toInt();
    final parsed = int.tryParse(value.toString());
    return parsed;
  }
}

class VisitRecordsData {
  final String period;
  final String from;
  final List<VisitRecordItem> records;
  final VisitRecordsStats stats;

  const VisitRecordsData({
    required this.period,
    required this.from,
    required this.records,
    required this.stats,
  });

  factory VisitRecordsData.fromJson(Map<String, dynamic> j) {
    final raw = j['records'];
    final rawStats = j['stats'];
    return VisitRecordsData(
      period: _text(j['period']),
      from: _text(j['from']),
      records: raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (row) =>
                      VisitRecordItem.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
      stats: rawStats is Map
          ? VisitRecordsStats.fromJson(Map<String, dynamic>.from(rawStats))
          : const VisitRecordsStats(
              validCount: 0,
              checkinOnlyCount: 0,
              plannedCount: 0,
              completedCount: 0,
              completionRate: null,
            ),
    );
  }

  static String _text(Object? value) => value?.toString() ?? '';
}

/// 拜访记录详情（只读，`/sales/app/visit/detail`）：本人隔离由服务端校验，
/// 返回真实记录字段 + 单据引用快照 + 现场照片 + 签到/离店真实位置。
class VisitRecordDetail {
  final String recordId;
  final String customerCode;
  final String customerName;
  final String checkinTime;
  final String leaveTime;
  final String status;
  final String resultsRaw;
  final String communication;
  final bool validVisit;
  final String planSource;
  final String refOrderNo;
  final String refReceiptNo;
  final String refApplyNo;
  final VisitRecordLocation? checkinLocation;
  final VisitRecordLocation? leaveLocation;
  final List<VisitRecordPhoto> photos;

  const VisitRecordDetail({
    required this.recordId,
    required this.customerCode,
    required this.customerName,
    required this.checkinTime,
    required this.leaveTime,
    required this.status,
    required this.resultsRaw,
    required this.communication,
    required this.validVisit,
    required this.planSource,
    required this.refOrderNo,
    required this.refReceiptNo,
    required this.refApplyNo,
    this.checkinLocation,
    this.leaveLocation,
    this.photos = const [],
  });

  factory VisitRecordDetail.fromJson(Map<String, dynamic> j) {
    final refsRaw = j['refs'];
    final refs = refsRaw is Map
        ? Map<String, dynamic>.from(refsRaw)
        : const <String, dynamic>{};
    final rawPhotos = j['photos'];
    return VisitRecordDetail(
      recordId: _text(j['recordId']),
      customerCode: _text(j['customerCode']),
      customerName: _text(j['customerName']),
      checkinTime: _text(j['checkinTime']),
      leaveTime: _text(j['leaveTime']),
      status: _text(j['status']),
      resultsRaw: _text(j['results']),
      communication: _text(j['communication']),
      validVisit: j['validVisit'] == true || j['validVisit'] == 1,
      planSource: _text(j['planSource']),
      refOrderNo: _text(refs['orderNo']),
      refReceiptNo: _text(refs['receiptNo']),
      refApplyNo: _text(refs['applyNo']),
      checkinLocation: VisitRecordLocation.fromJson(j['checkinLocation']),
      leaveLocation: VisitRecordLocation.fromJson(j['leaveLocation']),
      photos: rawPhotos is List
          ? rawPhotos
                .whereType<Map>()
                .map(
                  (row) =>
                      VisitRecordPhoto.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
    );
  }

  bool get completed => status == 'COMPLETED';
  bool get checkinOnly => status == 'VISITING';

  /// 结果中文标签（服务端枚举，本地只做展示映射）。
  List<String> get resultLabels => visitResultLabels(resultsRaw);

  /// 是否有任一单据关联。
  bool get hasRefs =>
      refOrderNo.isNotEmpty || refReceiptNo.isNotEmpty || refApplyNo.isNotEmpty;

  static String _text(Object? value) => value?.toString() ?? '';
}

/// 拜访现场照片（详情只读展示）。
class VisitRecordPhoto {
  final String url;
  final String objectKey;
  final String type;

  const VisitRecordPhoto({
    required this.url,
    required this.objectKey,
    this.type = '',
  });

  factory VisitRecordPhoto.fromJson(Map<String, dynamic> j) => VisitRecordPhoto(
    url: _text(j['url']),
    objectKey: _text(j['objectKey']),
    type: _text(j['type']),
  );

  static String _text(Object? value) => value?.toString() ?? '';
}

/// 签到/离店真实位置（坐标可能为空：签到定位可选）。
class VisitRecordLocation {
  final double? longitude;
  final double? latitude;
  final double? accuracy;
  final String referenceTime;

  const VisitRecordLocation({
    this.longitude,
    this.latitude,
    this.accuracy,
    this.referenceTime = '',
  });

  factory VisitRecordLocation.fromJson(Object? raw) {
    if (raw is! Map) return const VisitRecordLocation();
    final j = Map<String, dynamic>.from(raw);
    return VisitRecordLocation(
      longitude: _double(j['longitude']),
      latitude: _double(j['latitude']),
      accuracy: _double(j['accuracy']),
      referenceTime: _text(j['referenceTime']),
    );
  }

  bool get hasCoords => longitude != null && latitude != null;

  static String _text(Object? value) => value?.toString() ?? '';

  static double? _double(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }
}

/// 服务端结果枚举 → 中文标签（本地只做展示映射，不判定口径）。
List<String> visitResultLabels(String resultsRaw) {
  final labels = <String>[];
  for (final raw in resultsRaw.split(',')) {
    switch (raw.trim().toUpperCase()) {
      case 'ORDER':
        labels.add('开了订单');
      case 'RECEIPT':
        labels.add('收了款');
      case 'RETURN':
        labels.add('提交退货');
      case 'COMMUNICATION':
        labels.add('仅沟通');
    }
  }
  return labels;
}
