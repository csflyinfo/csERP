/// 客户档案变更草稿：稳定幂等键 + 本次要提交的变更字段。
///
/// 可空字段语义与后端白名单一致：null = 未提交（不修改），
/// 空串/空数组 = 明确清空。恢复草稿后仍需用户主动提交，不自动重放。
library;

import 'customer_change.dart';

class CustomerChangeDraft {
  final String clientRequestId;
  final String customerCode;
  final String? contactName;
  final String? mobile;
  final bool locationTouched;
  final double? longitude;
  final double? latitude;
  final String? storePhotoUrl;
  final String? storePhotoObjectKey;
  final List<CustomerChangeAddress>? addresses;
  final String? reason;

  const CustomerChangeDraft({
    required this.clientRequestId,
    required this.customerCode,
    required this.contactName,
    required this.mobile,
    this.locationTouched = false,
    required this.longitude,
    required this.latitude,
    required this.storePhotoUrl,
    required this.storePhotoObjectKey,
    required this.addresses,
    required this.reason,
  });

  factory CustomerChangeDraft.fromJson(Map<String, dynamic> j) {
    final rawAddresses = j['addresses'];
    return CustomerChangeDraft(
      clientRequestId: _text(j['clientRequestId']),
      customerCode: _text(j['customerCode']),
      contactName: _nullableText(j['contactName']),
      mobile: _nullableText(j['mobile']),
      // 旧草稿没有该标志时，只有确实保存了坐标才视为定位变更；
      // 不能把“未修改定位”的两个 null 恢复成“清空原档案定位”。
      locationTouched: j.containsKey('locationTouched')
          ? j['locationTouched'] == true
          : _number(j['longitude']) != null || _number(j['latitude']) != null,
      longitude: _number(j['longitude']),
      latitude: _number(j['latitude']),
      storePhotoUrl: _nullableText(j['storePhotoUrl']),
      storePhotoObjectKey: _nullableText(j['storePhotoObjectKey']),
      addresses: rawAddresses is List
          ? rawAddresses
                .whereType<Map>()
                .map(
                  (row) => CustomerChangeAddress.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                )
                .toList(growable: false)
          : null,
      reason: _nullableText(j['reason']),
    );
  }

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'customerCode': customerCode,
    'contactName': contactName,
    'mobile': mobile,
    'locationTouched': locationTouched,
    'longitude': longitude,
    'latitude': latitude,
    'storePhotoUrl': storePhotoUrl,
    'storePhotoObjectKey': storePhotoObjectKey,
    'addresses': addresses?.map((a) => a.toJson()).toList(growable: false),
    'reason': reason,
  };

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
