/// 签到草稿：定位与客户上下文。恢复后仍需用户主动点签到，不自动重放。
///
/// 签到本身不上传照片（照片在离店结果页一次提交），定位坐标、
/// 精度、采集时间全部来自 VisitLocationGateway，服务端可选校验。
library;

class VisitCheckinDraft {
  final String clientRequestId;
  final String customerCode;
  final String customerName;
  final double? longitude;
  final double? latitude;
  final double? accuracy;
  final String referenceTime;

  const VisitCheckinDraft({
    required this.clientRequestId,
    required this.customerCode,
    required this.customerName,
    required this.longitude,
    required this.latitude,
    required this.accuracy,
    required this.referenceTime,
  });

  factory VisitCheckinDraft.fromJson(Map<String, dynamic> j) =>
      VisitCheckinDraft(
        clientRequestId: j['clientRequestId']?.toString() ?? '',
        customerCode: j['customerCode']?.toString() ?? '',
        customerName: j['customerName']?.toString() ?? '',
        longitude: _number(j['longitude']),
        latitude: _number(j['latitude']),
        accuracy: _number(j['accuracy']),
        referenceTime: j['referenceTime']?.toString() ?? '',
      );

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'customerCode': customerCode,
    'customerName': customerName,
    'longitude': longitude,
    'latitude': latitude,
    'accuracy': accuracy,
    'referenceTime': referenceTime,
  };

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }
}
