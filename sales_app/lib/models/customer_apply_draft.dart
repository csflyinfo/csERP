/// 拓店申请草稿：表单内容 + 稳定幂等键。
///
/// 提交必须在线且以服务端校验为准；草稿只恢复表单、不自动重放，
/// 服务端创建成功（返回真实 applyNo）后才清除同键草稿。
library;

class CustomerApplyDraft {
  final String clientRequestId;
  final String customerName;
  final String contactName;
  final String mobile;
  final String detailAddress;
  final String channelType;
  final String estimatedLevel;
  final double? longitude;
  final double? latitude;
  final String storePhotoUrl;
  final String storePhotoObjectKey;

  const CustomerApplyDraft({
    required this.clientRequestId,
    required this.customerName,
    required this.contactName,
    required this.mobile,
    required this.detailAddress,
    required this.channelType,
    required this.estimatedLevel,
    required this.longitude,
    required this.latitude,
    required this.storePhotoUrl,
    required this.storePhotoObjectKey,
  });

  factory CustomerApplyDraft.fromJson(Map<String, dynamic> j) =>
      CustomerApplyDraft(
        clientRequestId: _text(j['clientRequestId']),
        customerName: _text(j['customerName']),
        contactName: _text(j['contactName']),
        mobile: _text(j['mobile']),
        detailAddress: _text(j['detailAddress']),
        channelType: _text(j['channelType']),
        estimatedLevel: _text(j['estimatedLevel']),
        longitude: _number(j['longitude']),
        latitude: _number(j['latitude']),
        storePhotoUrl: _text(j['storePhotoUrl']),
        storePhotoObjectKey: _text(j['storePhotoObjectKey']),
      );

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'customerName': customerName,
    'contactName': contactName,
    'mobile': mobile,
    'detailAddress': detailAddress,
    'channelType': channelType,
    'estimatedLevel': estimatedLevel,
    'longitude': longitude,
    'latitude': latitude,
    'storePhotoUrl': storePhotoUrl,
    'storePhotoObjectKey': storePhotoObjectKey,
  };

  static String _text(Object? value) => value?.toString() ?? '';

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String && value.isNotEmpty) return double.tryParse(value);
    return null;
  }
}
