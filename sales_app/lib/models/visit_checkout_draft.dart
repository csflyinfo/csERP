/// 离店完成草稿：结果、单据关联与照片。恢复后仍需用户主动提交，
/// 服务端校验结果枚举、单据真实性与同客户/本人归属，不自动重放。
library;

import 'visit_record.dart';

class VisitCheckoutDraft {
  final String clientRequestId;
  final String recordId;
  final String customerCode;
  final String customerName;
  final List<String> results;
  final String orderNo;
  final String receiptNo;
  final String applyNo;
  final String communication;
  final List<VisitPhoto> photos;
  final double? longitude;
  final double? latitude;
  final double? accuracy;
  final String referenceTime;

  const VisitCheckoutDraft({
    required this.clientRequestId,
    required this.recordId,
    required this.customerCode,
    required this.customerName,
    required this.results,
    required this.orderNo,
    required this.receiptNo,
    required this.applyNo,
    required this.communication,
    required this.photos,
    this.longitude,
    this.latitude,
    this.accuracy,
    this.referenceTime = '',
  });

  factory VisitCheckoutDraft.fromJson(Map<String, dynamic> j) {
    final rawResults = j['results'];
    final rawPhotos = j['photos'];
    return VisitCheckoutDraft(
      clientRequestId: j['clientRequestId']?.toString() ?? '',
      recordId: j['recordId']?.toString() ?? '',
      customerCode: j['customerCode']?.toString() ?? '',
      customerName: j['customerName']?.toString() ?? '',
      results: rawResults is List
          ? rawResults
                .map((e) => e?.toString().toUpperCase() ?? '')
                .where((s) => s.isNotEmpty)
                .toList()
          : const [],
      orderNo: j['orderNo']?.toString() ?? '',
      receiptNo: j['receiptNo']?.toString() ?? '',
      applyNo: j['applyNo']?.toString() ?? '',
      communication: j['communication']?.toString() ?? '',
      photos: rawPhotos is List
          ? rawPhotos
                .whereType<Map>()
                .map(
                  (row) => VisitPhoto.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList(growable: false)
          : const [],
      longitude: _number(j['longitude']),
      latitude: _number(j['latitude']),
      accuracy: _number(j['accuracy']),
      referenceTime: j['referenceTime']?.toString() ?? '',
    );
  }

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'recordId': recordId,
    'customerCode': customerCode,
    'customerName': customerName,
    'results': results,
    'orderNo': orderNo,
    'receiptNo': receiptNo,
    'applyNo': applyNo,
    'communication': communication,
    'photos': photos.map((p) => p.toJson()).toList(growable: false),
    'longitude': longitude,
    'latitude': latitude,
    'accuracy': accuracy,
    'referenceTime': referenceTime,
  };
}
